import gleam/option.{None, Some}
import metamon/internal/test_map.{Deciding, TestCase}

const map_text: String =
  "test\t0\tm_test\tslow_test\t900000\tpass\tclosed\t7000000
test\t1\tm_test\tfast_test\t1000\tpass\tclosed\t9000
test\t2\tm_test\tbroken_test\t5000\tfail\tclosed\t0
line\tm\t3\t0,1
line\tm\t5\t
line\tm\t8\t1,2
"

fn slow() {
  TestCase(
    module: "m_test",
    function: "slow_test",
    microseconds: 900_000,
    reductions: 7_000_000,
  )
}

fn fast() {
  TestCase(
    module: "m_test",
    function: "fast_test",
    microseconds: 1000,
    reductions: 9000,
  )
}

pub fn the_tests_of_a_line_run_fastest_first_test() {
  let map = test_map.parse(map_text)
  assert test_map.covering(map, "m", 3) == [fast(), slow()]
}

pub fn a_test_that_failed_alone_is_left_out_test() {
  let map = test_map.parse(map_text)
  assert test_map.covering(map, "m", 8) == [fast()]
}

pub fn a_line_no_test_reaches_runs_the_whole_suite_test() {
  let map = test_map.parse(map_text)
  assert test_map.covering(map, "m", 5) == []
  assert test_map.covering(map, "m", 2) == []
  assert test_map.covering(map, "other", 3) == []
}

pub fn a_line_that_is_not_executable_takes_the_line_before_it_test() {
  let map = test_map.parse(map_text)
  assert test_map.covering(map, "m", 4) == [fast(), slow()]
  assert test_map.covering(map, "m", 7) == []
  assert test_map.covering(map, "m", 40) == [fast()]
}

pub fn the_shares_of_a_line_are_added_up_test() {
  let map =
    test_map.parse(
      "test\t0\tm_test\tslow_test\t900000\tpass\tclosed\t7000000
line\tm\t3\t0
test\t1\tm_test\tfast_test\t1000\tpass\tclosed\t9000
line\tm\t3\t1
",
    )
  assert test_map.covering(map, "m", 3) == [fast(), slow()]
}

pub fn malformed_lines_are_left_out_test() {
  let map =
    test_map.parse(
      "test\tx\tm_test\tslow_test\t900000\tpass\tclosed\t7000000
test\t1\tm_test\tfast_test\t1000\tpass\tclosed\t9000
line\tm\tthree\t1
line\tm\t3\t1,x
garbage
",
    )
  assert test_map.covering(map, "m", 3) == [fast()]
}

/// The fields after the name are the milliseconds a test may wait, those it
/// may work and the reductions it took alone.
pub fn each_test_gets_four_times_its_time_and_two_seconds_at_least_test() {
  assert test_map.run_arguments([fast(), slow()])
    == [
      "m_test:fast_test:2000:10000:9000",
      "m_test:slow_test:3600:50000:7000000",
    ]
}

pub fn a_run_may_take_as_long_as_its_tests_may_work_test() {
  assert test_map.run_timeout([fast(), slow()]) == 90
}

pub fn no_test_gets_more_than_the_50_seconds_of_gleam_test_test() {
  let long =
    TestCase(
      module: "m",
      function: "f_test",
      microseconds: 13_000_000,
      reductions: 1,
    )
  assert test_map.run_arguments([long]) == ["m:f_test:50000:50000:1"]
}

pub fn a_line_without_the_reductions_of_a_test_is_left_out_test() {
  let map =
    test_map.parse(
      "test\t0\tm_test\tslow_test\t900000\tpass\tclosed
test\t1\tm_test\tfast_test\t1000\tpass\tclosed\t9000
line\tm\t3\t0,1
",
    )
  assert test_map.covering(map, "m", 3) == [fast()]
}

/// `alpha` and `beta` enter the function on lines 10 to 12 of `m`, `gamma`
/// draws a seed and enters another one, and `delta` enters neither.
const effects_text: String =
  "test\t0\ta\talpha_test\t1000\tpass\tclosed\t500
test\t1\ta\tbeta_test\t2000\tpass\tclosed\t500
test\t2\tb\tgamma_test\t3000\tpass\topen\t500
test\t3\tb\tdelta_test\t4000\tpass\tclosed\t500
line\tm\t10\t0,1
line\tm\t12\t1
line\tm\t20\t2
line\tm\t30\t
"

fn case_of(module: String, name: String, microseconds: Int) {
  TestCase(module:, function: name <> "_test", microseconds:, reductions: 500)
}

fn alpha() {
  case_of("a", "alpha", 1000)
}

fn beta() {
  case_of("a", "beta", 2000)
}

fn gamma() {
  case_of("b", "gamma", 3000)
}

pub fn a_survivor_runs_the_tests_of_its_function_and_the_open_ones_test() {
  let map = test_map.parse(effects_text)
  assert test_map.deciding(map, "m", #(9, 13), [])
    == Some(Deciding(first: [alpha(), beta(), gamma()], again: [gamma()]))
}

pub fn a_closed_test_that_passed_is_not_run_again_test() {
  let map = test_map.parse(effects_text)
  assert test_map.deciding(map, "m", #(9, 13), [beta()])
    == Some(Deciding(first: [alpha(), gamma()], again: [gamma()]))
}

pub fn an_open_test_that_passed_runs_again_test() {
  let map = test_map.parse(effects_text)
  assert test_map.deciding(map, "m", #(19, 21), [gamma()])
    == Some(Deciding(first: [gamma()], again: [gamma()]))
}

pub fn a_function_no_test_enters_runs_only_the_open_tests_test() {
  let map = test_map.parse(effects_text)
  assert test_map.deciding(map, "m", #(30, 30), [])
    == Some(Deciding(first: [gamma()], again: [gamma()]))
}

pub fn a_function_without_a_counted_line_is_not_decided_test() {
  let map = test_map.parse(effects_text)
  assert test_map.deciding(map, "m", #(13, 19), []) == None
  assert test_map.deciding(map, "other", #(9, 13), []) == None
}

pub fn a_function_that_ran_before_the_tests_is_not_decided_test() {
  let map = test_map.parse(effects_text <> "start\tm\t12\n")
  assert test_map.deciding(map, "m", #(9, 13), []) == None
  assert test_map.deciding(map, "m", #(12, 12), []) == None
  assert test_map.deciding(map, "m", #(19, 21), []) != None
}

pub fn a_map_without_deciding_still_covers_test() {
  let map = test_map.without_deciding(test_map.parse(effects_text))
  assert test_map.deciding(map, "m", #(9, 13), []) == None
  assert test_map.covering(map, "m", 12) == [beta()]
}

pub fn a_map_with_a_test_missing_decides_nothing_test() {
  let decides = fn(extra) {
    test_map.deciding(test_map.parse(effects_text <> extra), "m", #(9, 13), [])
    != None
  }
  assert decides("")
  assert !decides("test\t4\tb\tbad_test\t1\tfail\tclosed\t500\n")
  assert !decides("generator\tb\n")
  assert !decides("garbage\n")
  assert !decides("line\tm\tx\t1\n")
}

pub fn a_test_that_reads_a_variable_is_open_when_another_sets_one_test() {
  let reader = "test\t0\ta\talpha_test\t1000\tpass\tgetenv\t500\nline\tm\t1\t\n"
  let writer = "test\t1\ta\tbeta_test\t2000\tpass\tsetenv\t500\n"
  assert test_map.open_tests(test_map.parse(reader)) == []
  assert test_map.open_tests(test_map.parse(reader <> writer))
    == [alpha(), beta()]
}

pub fn a_test_is_endless_after_a_hundred_times_its_time_test() {
  assert test_map.endless_run(fast())
    == #("m_test:fast_test:10000:10000:9000", 40)
  let quarter =
    TestCase(
      module: "m",
      function: "f_test",
      microseconds: 250_000,
      reductions: 3,
    )
  assert test_map.endless_run(quarter) == #("m:f_test:25000:25000:3", 55)
  assert test_map.endless_run(slow())
    == #("m_test:slow_test:50000:50000:7000000", 80)
}
