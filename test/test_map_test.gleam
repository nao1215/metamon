import metamon/internal/test_map.{TestCase}

const map_text: String =
  "test\t0\tm_test\tslow_test\t900000\tpass
test\t1\tm_test\tfast_test\t1000\tpass
test\t2\tm_test\tbroken_test\t5000\tfail
line\tm\t3\t0,1
line\tm\t5\t
line\tm\t8\t1,2
"

fn slow() {
  TestCase(module: "m_test", function: "slow_test", microseconds: 900_000)
}

fn fast() {
  TestCase(module: "m_test", function: "fast_test", microseconds: 1000)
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
      "test\t0\tm_test\tslow_test\t900000\tpass
line\tm\t3\t0
test\t1\tm_test\tfast_test\t1000\tpass
line\tm\t3\t1
",
    )
  assert test_map.covering(map, "m", 3) == [fast(), slow()]
}

pub fn malformed_lines_are_left_out_test() {
  let map =
    test_map.parse(
      "test\tx\tm_test\tslow_test\t900000\tpass
test\t1\tm_test\tfast_test\t1000\tpass
line\tm\tthree\t1
line\tm\t3\t1,x
garbage
",
    )
  assert test_map.covering(map, "m", 3) == [fast()]
}

pub fn each_test_gets_four_times_its_time_and_two_seconds_at_least_test() {
  assert test_map.test_limit(fast()) == 2000
  assert test_map.test_limit(slow()) == 3600
  assert test_map.run_arguments([fast(), slow()])
    == ["m_test:fast_test:2000", "m_test:slow_test:3600"]
  assert test_map.run_timeout([fast(), slow()]) == 35
}
