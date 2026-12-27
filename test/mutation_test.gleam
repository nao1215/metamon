//// Tests for `metamon/mutation`: finding and applying mutants, the command
//// line, the results file, the gate and the table in doc/testing.md.

import glance
import gleam/bit_array
import gleam/bool
import gleam/dict
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import metamon
import metamon/generator
import metamon/internal/local_paths
import metamon/internal/mutant
import metamon/internal/mutation.{
  ByCovering, ByDeciding, ByEndless, BySuite, CompileError, Killed, Lived, Part,
  Results, Row, TimedOut, Whole,
}
import metamon/internal/test_map
import simplifile

fn mutators(source: String) -> List(String) {
  let assert Ok(found) = mutant.find(file: "src/m.gleam", source:)
  list.map(found, fn(found) { found.mutator })
}

fn applied(source: String) -> List(String) {
  let assert Ok(found) = mutant.find(file: "src/m.gleam", source:)
  list.map(found, fn(found) {
    let assert Ok(text) = mutant.apply(source:, mutant: found)
    text
  })
}

// Finding mutants -----------------------------------------------------------

pub fn every_operator_has_its_replacement_test() {
  let cases = [
    #("a && b", "&& -> ||"),
    #("a || b", "|| -> &&"),
    #("a == b", "== -> !="),
    #("a != b", "!= -> =="),
    #("a < b", "< -> <="),
    #("a <= b", "<= -> <"),
    #("a > b", "> -> >="),
    #("a >= b", ">= -> >"),
    #("a <. b", "<. -> <=."),
    #("a <=. b", "<=. -> <."),
    #("a >. b", ">. -> >=."),
    #("a >=. b", ">=. -> >."),
    #("a + b", "+ -> -"),
    #("a - b", "- -> +"),
    #("a * b", "* -> /"),
    #("a / b", "/ -> *"),
    #("a % b", "% -> *"),
    #("a +. b", "+. -> -."),
    #("a -. b", "-. -> +."),
    #("a *. b", "*. -> /."),
    #("a /. b", "/. -> *."),
  ]
  list.each(cases, fn(pair) {
    let source = "pub fn f(a, b) { " <> pair.0 <> " }\n"
    assert mutators(source) == [pair.1]
  })
}

pub fn booleans_and_negation_are_mutated_test() {
  assert mutators("fn f(a) { #(True, False, !a) }")
    == ["True -> False", "False -> True", "drop !"]
  assert applied("fn f(a) { !a }") == ["fn f(a) { a }"]
}

pub fn pipes_concatenation_and_literals_are_left_alone_test() {
  assert mutators(
      "fn f(a) { a |> g <> \"a + b == c\" <> <<1:size(8)>> |> h(1 - 2) }",
    )
    == ["- -> +"]
}

pub fn patterns_and_guards_are_handled_test() {
  let source =
    "fn f(a) {
  case a {
    [x, ..] if x > 0 -> True
    _ -> a == []
  }
}"
  assert mutators(source) == ["> -> >=", "True -> False", "== -> !="]
}

pub fn an_operator_in_a_comment_between_operands_is_skipped_test() {
  let source =
    "fn f(a, b) {
  a
  // a + b
  + b
}"
  assert applied(source)
    == [
      "fn f(a, b) {
  a
  // a + b
  - b
}",
    ]
}

pub fn nested_expressions_are_all_found_test() {
  let source =
    "fn f(a, b) {
  let g = fn(x) { x * 2 }
  use y <- list.map({ [a + 1, ..b] })
  #(g(y - 1), Rec(..r, n: y / 2), a.0 % 3)
}"
  assert mutators(source) == ["* -> /", "+ -> -", "- -> +", "/ -> *", "% -> *"]
}

pub fn line_text_and_column_identify_the_change_test() {
  let assert Ok([first, second]) =
    mutant.find(file: "src/m.gleam", source: "fn f(a) {\n    a + a + a\n}\n")
  assert first.line == 2
  assert first.text == "a + a + a"
  assert #(first.column, second.column) == #(2, 6)
  assert first.function == "f"
}

pub fn a_mutant_knows_the_lines_of_its_function_test() {
  let assert Ok([first, second]) =
    mutant.find(
      file: "src/m.gleam",
      source: "/// Doc.\npub fn f(a) {\n  a + 1\n}\n\nfn g(a) { a - 1 }\n",
    )
  assert first.function_lines == #(2, 4)
  assert second.function_lines == #(6, 6)
}

pub fn a_module_glance_cannot_parse_is_an_error_test() {
  let assert Error(_) = mutant.find(file: "src/m.gleam", source: "fn f( {")
}

/// Every mutant of every module in this repository applies, changes only the
/// text it names, and leaves a module glance can still parse. Erlang only:
/// the tool runs there, and on JavaScript glance reports positions after a
/// non-ASCII character that are not byte offsets.
pub fn mutants_of_real_modules_apply_and_parse_test() {
  use <- on_erlang
  let assert Ok(files) = simplifile.get_files("src")
  files
  |> list.filter(string.ends_with(_, ".gleam"))
  |> list.each(fn(file) {
    let assert Ok(source) = simplifile.read(file)
    let assert Ok(found) = mutant.find(file:, source:)
    list.each(found, fn(found) {
      let assert Ok(mutated) = mutant.apply(source:, mutant: found)
      assert string.byte_size(mutated)
        == string.byte_size(source)
        - found.length
        + string.byte_size(found.replacement)
      let original = case string.split_once(found.mutator, " -> ") {
        Ok(#(original, _)) -> original
        Error(Nil) -> string.drop_start(found.mutator, 5)
      }
      let assert Ok(changed) =
        bit_array.slice(
          bit_array.from_string(source),
          found.offset,
          found.length,
        )
      assert bit_array.to_string(changed) == Ok(original)
      assert string.starts_with(
        string.drop_start(found.text, found.column),
        original,
      )
      let assert Ok(_) = glance.module(mutated)
    })
  })
}

/// The line, text and column of a mutant, found the slow way: from the text
/// before the mutant and the whole source, once per mutant.
fn slow_place(source: String, offset: Int) -> #(Int, String, Int) {
  let assert Ok(before) =
    bit_array.slice(bit_array.from_string(source), 0, offset)
    |> result_to_string
  let lines = string.split(before, "\n")
  let number = list.length(lines)
  let assert Ok(start) = list.last(lines)
  let assert Ok(text) =
    string.split(source, "\n") |> list.drop(number - 1) |> list.first
  #(number, string.trim(text), string.byte_size(string.trim_start(start)))
}

/// `find` reads the lines of a module once for all of its mutants. Each
/// mutant still gets the line, text and column that the text before it
/// gives, and each function the lines of its first and last byte.
pub fn mutants_get_the_lines_the_slow_way_gives_test() {
  use <- on_erlang
  let assert Ok(files) = simplifile.get_files("src")
  let sources =
    list.filter(files, string.ends_with(_, ".gleam"))
    |> list.map(fn(file) {
      let assert Ok(source) = simplifile.read(file)
      source
    })
  let odd =
    "pub fn f(a, b) {\r\n  // é ü\n\tlet _ = \"ü\" a +\n\n b * 2 }\nfn g(a) { !a }"
  list.each([odd, ..sources], fn(source) {
    let assert Ok(found) = mutant.find(file: "src/m.gleam", source:)
    let assert Ok(parsed) = glance.module(source)
    list.each(found, fn(found) {
      assert #(found.line, found.text, found.column)
        == slow_place(source, found.offset)
      let assert Ok(function) =
        list.find(parsed.functions, fn(definition) {
          definition.definition.location.start <= found.offset
          && found.offset < definition.definition.location.end
        })
      let location = function.definition.location
      assert found.function_lines
        == #(
          slow_place(source, location.start).0,
          slow_place(source, location.end).0,
        )
    })
  })
}

/// Lines added above a function move its mutants down but keep the text,
/// column, mutator and function, which is what the gate matches on.
pub fn moving_code_keeps_the_match_key_test() {
  let source =
    "pub fn f(a, b) {\n  case a > b && !b {\n    True -> a - b\n    False -> a * 2\n  }\n}\n"
  let assert Ok(before) = mutant.find(file: "src/m.gleam", source:)
  metamon.forall(generator.int(generator.range(0, 30)), fn(lines) {
    let moved = string.repeat("// moved\n", lines) <> source
    let assert Ok(after) = mutant.find(file: "src/m.gleam", source: moved)
    assert list.map(after, fn(found) {
        #(found.line - lines, found.text, found.column, found.mutator)
      })
      == list.map(before, fn(found) {
        #(found.line, found.text, found.column, found.mutator)
      })
  })
}

// Command line --------------------------------------------------------------

pub fn arguments_are_parsed_test() {
  assert mutation.parse_arguments(["run"])
    == Ok(mutation.Run(workers: 4, exclude: [], files: [], shard: Whole))
  assert mutation.parse_arguments([
      "run", "--workers", "2", "--exclude", "src/a.gleam", "src/b.gleam",
      "--exclude", "src/c.gleam", "--shard", "2/3",
    ])
    == Ok(mutation.Run(
      workers: 2,
      exclude: ["src/a.gleam", "src/c.gleam"],
      files: ["src/b.gleam"],
      shard: Part(index: 2, count: 3),
    ))
  assert mutation.parse_arguments(["list", "src/a.gleam"])
    == Ok(mutation.ListMutants(
      exclude: [],
      files: ["src/a.gleam"],
      shard: Whole,
    ))
  assert mutation.parse_arguments(["merge", "a.json", "b.json"])
    == Ok(mutation.Merge(paths: ["a.json", "b.json"]))
  assert mutation.parse_arguments(["gate"]) == Ok(mutation.Gate)
  assert mutation.parse_arguments(["baseline"]) == Ok(mutation.Baseline)
  assert mutation.parse_arguments(["doc-check"]) == Ok(mutation.DocCheck)
  assert mutation.parse_arguments(["coverage"])
    == Ok(mutation.Coverage(e2e: []))
  assert mutation.parse_arguments([
      "coverage", "--e2e", "just e2e", "--e2e", "atago run spec",
    ])
    == Ok(mutation.Coverage(e2e: ["just e2e", "atago run spec"]))
}

pub fn bad_arguments_print_the_usage_test() {
  list.each(
    [
      [],
      ["walk"],
      ["gate", "extra"],
      ["run", "--workers"],
      ["run", "--workers", "0"],
      ["run", "--workers", "x"],
      ["run", "--exclude"],
      ["run", "--verbose"],
      ["run", "--shard"],
      ["run", "--shard", "0/2"],
      ["run", "--shard", "3/2"],
      ["run", "--shard", "1"],
      ["run", "--shard", "a/b"],
      ["merge"],
      ["coverage", "src/a.gleam"],
      ["coverage", "--e2e"],
      ["coverage", "--e2e", "--e2e", "just e2e"],
      ["coverage", "--e2e", "just e2e", "extra"],
    ],
    fn(arguments) {
      assert mutation.parse_arguments(arguments) == Error(Nil)
    },
  )
}

pub fn a_failure_without_passed_tests_did_not_compile_test() {
  assert mutation.classify_failure("error: Unknown variable\n") == CompileError
  assert mutation.classify_failure("1 passed, 1 failures\nerror: boom")
    == Killed
  assert mutation.classify_failure("panic: assertion failed") == Killed
}

// Results -------------------------------------------------------------------

fn row_generator() -> generator.Generator(mutation.Row) {
  let text =
    generator.string(
      of: generator.Unicode,
      length: generator.range(from: 0, to: 12),
    )
  generator.map6(
    generator.element_of(["src/a.gleam", "src/b/c.gleam"]),
    generator.int(generator.range(1, 500)),
    generator.int(generator.range(0, 80)),
    text,
    generator.element_of(["+ -> -", "drop !", "True -> False"]),
    generator.tuple2(
      generator.one_of([text, generator.return("},{\"a\":\"\\n\"}")]),
      generator.element_of([Killed, Lived, TimedOut, CompileError]),
    ),
    fn(file, line, column, function, mutator, rest) {
      Row(
        file:,
        line:,
        column:,
        function:,
        mutator:,
        text: rest.0,
        status: rest.1,
      )
    },
  )
}

pub fn results_survive_a_round_trip_through_json_test() {
  let results =
    generator.map2(
      generator.list_of(row_generator(), length: generator.range(0, 8)),
      generator.list_of(
        generator.element_of(["src/x.gleam", "src/y.gleam"]),
        length: generator.range(0, 2),
      ),
      fn(rows, excluded) {
        Results(
          files: ["src/a.gleam", "src/b/c.gleam"],
          excluded:,
          shard: case list.length(rows) % 3 {
            0 -> Whole
            remainder -> Part(index: remainder, count: 2)
          },
          rows:,
        )
      },
    )
  metamon.forall_round_trip(
    generator: results,
    name: "mutation results JSON",
    encode: mutation.results_to_json,
    decode: mutation.results_from_json,
  )
}

pub fn results_without_excluded_files_still_load_test() {
  let assert Ok(results) =
    mutation.results_from_json("{\"files\":[\"src/a.gleam\"],\"mutants\":[]}")
  assert results
    == Results(files: ["src/a.gleam"], excluded: [], shard: Whole, rows: [])
  assert mutation.results_from_json("{\"files\":[]}") == Error(Nil)
  assert mutation.results_from_json(
      "{\"files\":[],\"mutants\":[{\"file\":\"a\",\"line\":1,\"column\":0,\"function\":\"f\",\"mutator\":\"m\",\"text\":\"t\",\"status\":\"ALIVE\"}]}",
    )
    == Error(Nil)
}

/// The line of the table that sums up a run with these results.
fn total_line(
  killed killed: Int,
  lived lived: Int,
  timed_out timed_out: Int,
  compile_error compile_error: Int,
) -> String {
  let rows =
    list.flatten([
      list.repeat(row(1, 0, Killed), killed),
      list.repeat(row(1, 0, Lived), lived),
      list.repeat(row(1, 0, TimedOut), timed_out),
      list.repeat(row(1, 0, CompileError), compile_error),
    ])
  let assert Ok(line) =
    string.split(rendered_table(rows), "\n")
    |> list.find(string.starts_with(_, "| all |"))
  line
}

/// A score that rounds up to 100.0% would hide the mutants that live, and
/// one that rounds down to 0.0% the ones that were killed.
pub fn the_score_is_whole_only_when_nothing_is_left_test() {
  assert total_line(killed: 1999, lived: 1, timed_out: 0, compile_error: 0)
    == "| all | 1999 | 1 | 0 | 99.9% |"
  assert total_line(killed: 1, lived: 1999, timed_out: 0, compile_error: 0)
    == "| all | 1 | 1999 | 0 | 0.1% |"
  assert total_line(killed: 2000, lived: 0, timed_out: 0, compile_error: 0)
    == "| all | 2000 | 0 | 0 | 100.0% |"
  assert total_line(killed: 0, lived: 2000, timed_out: 0, compile_error: 0)
    == "| all | 0 | 2000 | 0 | 0.0% |"
}

pub fn line_coverage_is_whole_only_when_every_line_is_reached_test() {
  let reached =
    list.repeat("", 1999)
    |> list.index_map(fn(_, index) {
      "a\t" <> int.to_string(index + 1) <> "\t1\n"
    })
    |> string.concat
  let #(_, line) =
    mutation.coverage_report(reached <> "a\t2000\t0\n", dict.new())
  assert line == "line coverage 99.9%: 1999 of 2000 lines reached"
}

pub fn the_score_counts_timeouts_as_killed_test() {
  assert total_line(killed: 0, lived: 0, timed_out: 0, compile_error: 3)
    == "| all | 0 | 0 | 0 | 100.0% |"
  assert total_line(killed: 2, lived: 1, timed_out: 0, compile_error: 9)
    == "| all | 2 | 1 | 0 | 66.7% |"
  assert total_line(killed: 1, lived: 1, timed_out: 1, compile_error: 0)
    == "| all | 1 | 1 | 1 | 66.7% |"
  assert total_line(killed: 0, lived: 7, timed_out: 0, compile_error: 0)
    == "| all | 0 | 7 | 0 | 0.0% |"
  assert total_line(killed: 807, lived: 125, timed_out: 3, compile_error: 0)
    == "| all | 807 | 125 | 3 | 86.6% |"
}

pub fn summarise_counts_every_status_test() {
  metamon.forall(
    generator.list_of(row_generator(), length: generator.range(0, 20)),
    fn(rows) {
      let summary = mutation.summarise(rows)
      assert summary.killed
        + summary.lived
        + summary.timed_out
        + summary.compile_error
        == list.length(rows)
      assert summary.lived == list.count(rows, fn(row) { row.status == Lived })
    },
  )
}

// Gate and baseline ---------------------------------------------------------

fn row(line: Int, column: Int, status: mutation.Status) -> mutation.Row {
  Row(
    file: "src/a.gleam",
    line:,
    column:,
    function: "f",
    mutator: "+ -> -",
    text: "a + b",
    status:,
  )
}

pub fn a_known_survivor_on_another_line_is_not_new_test() {
  assert mutation.new_survivors(in: [row(42, 2, Lived)], against: [
      row(10, 2, Lived),
    ])
    == []
}

pub fn a_survivor_the_baseline_does_not_list_is_new_test() {
  assert mutation.new_survivors(in: [row(10, 6, Lived)], against: [
      row(10, 2, Lived),
    ])
    == [row(10, 6, Lived)]
  assert mutation.new_survivors(in: [row(10, 2, Lived)], against: [
      row(10, 2, Killed),
    ])
    == [row(10, 2, Lived)]
  assert mutation.new_survivors(in: [row(10, 2, Killed)], against: [
      row(10, 2, Lived),
    ])
    == []
}

/// The baseline never reports itself.
pub fn a_run_matching_the_baseline_passes_the_gate_test() {
  metamon.forall(
    generator.list_of(row_generator(), length: generator.range(0, 20)),
    fn(rows) {
      assert mutation.new_survivors(in: rows, against: rows) == []
    },
  )
}

pub fn rows_sort_by_file_line_column_and_mutator_test() {
  let other_mutator = Row(..row(1, 2, Lived), mutator: "* -> /")
  let other_file = Row(..row(9, 9, Lived), file: "src/B.gleam")
  let rows = [
    row(3, 1, Lived),
    row(1, 5, Lived),
    row(1, 2, Killed),
    other_mutator,
    other_file,
  ]
  let assert Ok(merged) = mutation.merge_results([part(1, 1, rows)])
  assert merged.rows
    == [
      other_file,
      other_mutator,
      row(1, 2, Killed),
      row(1, 5, Lived),
      row(3, 1, Lived),
    ]
}

pub fn the_table_lists_each_module_and_the_total_test() {
  let rows = [
    row(1, 0, Killed),
    row(2, 0, Lived),
    Row(..row(1, 0, TimedOut), file: "src/b/c.gleam"),
  ]
  assert rendered_table(rows)
    == "| Module | Killed | Lived | Timed out | Score |
|---|---:|---:|---:|---:|
| `a` | 1 | 1 | 0 | 50.0% |
| `b/c` | 0 | 0 | 1 | 100.0% |
| all | 1 | 1 | 1 | 66.7% |"
}

/// Only the `src/` at the start of a path is not part of the name of a
/// module.
pub fn the_table_keeps_src_inside_the_name_of_a_module_test() {
  let rows = [
    Row(..row(1, 0, Killed), file: "src/app/src/util.gleam"),
  ]
  assert rendered_table(rows)
    == "| Module | Killed | Lived | Timed out | Score |
|---|---:|---:|---:|---:|
| `app/src/util` | 1 | 0 | 0 | 100.0% |
| all | 1 | 0 | 0 | 100.0% |"
}

/// The table `rows` give, between the markers of a document.
fn rendered_table(rows: List(mutation.Row)) -> String {
  let assert Ok(rendered) =
    mutation.render_document(
      "<!-- mutation:start --><!-- mutation:end -->",
      rows,
    )
  rendered
  |> string.replace("<!-- mutation:start -->\n", "")
  |> string.replace("\n<!-- mutation:end -->", "")
}

pub fn the_document_changes_only_between_the_markers_test() {
  let text =
    "# Testing\n\nBefore.\n<!-- mutation:start -->\nold table\n<!-- mutation:end -->\nAfter.\n"
  let rows = [row(1, 0, Killed)]
  let assert Ok(rendered) = mutation.render_document(text, rows)
  assert rendered
    == "# Testing\n\nBefore.\n<!-- mutation:start -->\n"
    <> rendered_table(rows)
    <> "\n<!-- mutation:end -->\nAfter.\n"
  assert mutation.render_document(rendered, rows) == Ok(rendered)
  assert mutation.render_document("# Testing\n", rows) == Error(Nil)
  assert mutation.render_document("<!-- mutation:start -->\n", rows)
    == Error(Nil)
}

@external(erlang, "mutation_test_ffi", "on_erlang")
fn on_erlang(run: fn() -> Nil) -> Nil {
  let _ = run
  Nil
}

// Sharing the mutants among the workers --------------------------------------

pub fn every_item_runs_once_and_the_values_keep_their_order_test() {
  assert mutation.parallel_queue(["a", "b"], [1, 2, 3, 4, 5], fn(_, item) {
      Ok(item * 2)
    })
    == Ok([2, 4, 6, 8, 10])
  assert mutation.parallel_queue(["a", "b"], [], fn(_, item: Int) { Ok(item) })
    == Ok([])
  assert mutation.parallel_queue([], [1], fn(_: String, item) { Ok(item) })
    == Ok([])
}

pub fn the_first_error_comes_back_test() {
  assert mutation.parallel_queue(["a", "b"], [1, 2, 3, 4], fn(_, item) {
      case item {
        1 | 3 -> Ok(item)
        _ -> Error(item)
      }
    })
    == Error(2)
}

/// A worker that is busy with one item leaves the others to the free one.
/// With every second item given to it beforehand it would run three.
pub fn a_free_worker_takes_the_items_of_a_busy_one_test() {
  use <- on_erlang
  let assert Ok(workers) =
    mutation.parallel_queue(["busy", "free"], [1, 2, 3, 4, 5, 6], fn(worker, _) {
      case worker {
        "busy" -> sleep(300)
        _ -> Nil
      }
      Ok(worker)
    })
  assert list.count(workers, fn(worker) { worker == "busy" }) <= 1
  assert list.length(workers) == 6
}

pub fn no_item_starts_after_an_error_test() {
  use <- on_erlang
  assert mutation.parallel_queue(["only"], [1, 2, 3], fn(_, item) {
      case bump("no_item_starts_after_an_error") {
        2 -> Error(item)
        _ -> Ok(item)
      }
    })
    == Error(2)
  // The third item would have made this the fourth call.
  assert bump("no_item_starts_after_an_error") == 3
}

/// A worker that ends without a result must not leave the run waiting.
pub fn a_worker_that_ends_without_a_result_is_an_error_test() {
  use <- on_erlang
  assert queue_worker_ends() == "raised"
}

@external(erlang, "mutation_test_ffi", "queue_worker_ends")
fn queue_worker_ends() -> String {
  ""
}

// The resident runtime --------------------------------------------------------

/// Lines that are already there must not let an answer in after the time
/// of the run is over.
pub fn no_answer_counts_after_the_deadline_test() {
  use <- on_erlang
  assert late_reply() == "timeout"
}

@external(erlang, "mutation_test_ffi", "late_reply")
fn late_reply() -> String {
  ""
}

pub fn a_runtime_that_cannot_start_leaves_the_run_to_a_fresh_one_test() {
  use <- on_erlang
  assert resident_start_fails()
}

@external(erlang, "mutation_test_ffi", "resident_start_fails")
fn resident_start_fails() -> Bool {
  True
}

/// The runtime has no `on_load` attribute to go by.
pub fn a_module_with_c_code_is_told_from_one_without_test() {
  use <- on_erlang
  assert native_modules() == #(True, False)
}

@external(erlang, "mutation_test_ffi", "native_modules")
fn native_modules() -> #(Bool, Bool) {
  #(True, False)
}

fn split(
  tests: List(test_map.TestCase),
  kept: fn(List(test_map.TestCase), Int) -> Result(#(Int, String), Nil),
  clock: List(Int),
) -> #(Result(#(Int, String), Nil), mutation.Place, List(#(List(String), Int))) {
  let name = fn(tests: List(test_map.TestCase)) {
    list.map(tests, fn(test_case) { test_case.function })
  }
  let #(ran, place) =
    mutation.split_run(
      tests,
      open: fn(test_case) { string.starts_with(test_case.function, "open") },
      seconds: 60,
      kept:,
      fresh: fn(tests, seconds) {
        let _ = bump_by("split_fresh", name(tests), seconds)
        Ok(#(10, "fresh"))
      },
      now: fn() {
        let assert Ok(now) =
          list.drop(clock, bump("split_clock" <> string.inspect(clock)) - 1)
          |> list.first
        now
      },
    )
  #(ran, place, taken("split_fresh"))
}

/// The tests before the first open one took 35 of the 60 seconds, so the
/// others get the 25 that are left, as when one runtime runs them all.
pub fn the_fresh_part_of_a_run_gets_the_time_that_is_left_test() {
  use <- on_erlang
  let tests = [test_case("closed_a"), test_case("closed_b"), test_case("open")]
  let kept = fn(tests, seconds) {
    assert list.length(tests) == 2 && seconds == 60
    Ok(#(0, ""))
  }
  assert split(tests, kept, [1000, 36_000])
    == #(Ok(#(10, "fresh")), mutation.KeptThenFresh(2), [#(["open"], 25)])
  // A part of a second counts as a whole one, so the others still run.
  assert split(tests, kept, [2000, 37_999])
    == #(Ok(#(10, "fresh")), mutation.KeptThenFresh(2), [#(["open"], 25)])
  assert split(tests, kept, [3000, 62_500])
    == #(Ok(#(10, "fresh")), mutation.KeptThenFresh(2), [#(["open"], 1)])
}

/// With no time left the run is over, as the timeout command would end it.
pub fn a_run_with_no_time_left_is_a_timeout_test() {
  use <- on_erlang
  let tests = [test_case("closed"), test_case("open")]
  assert split(tests, fn(_, _) { Ok(#(0, "")) }, [3000, 63_000])
    == #(Ok(#(124, "")), mutation.KeptThenFresh(1), [])
  assert split(tests, fn(_, _) { Ok(#(0, "")) }, [3000, 70_000])
    == #(Ok(#(124, "")), mutation.KeptThenFresh(1), [])
}

pub fn the_kept_runtime_answers_for_a_test_that_stops_the_run_test() {
  use <- on_erlang
  let tests = [test_case("closed"), test_case("open")]
  assert split(tests, fn(_, _) { Ok(#(10, "closed")) }, [4000, 4001])
    == #(Ok(#(10, "closed")), mutation.Kept, [])
  // Tests that are not open and all pass need no fresh runtime.
  assert split([test_case("closed")], fn(_, _) { Ok(#(0, "")) }, [5000, 5001])
    == #(Ok(#(0, "")), mutation.Kept, [])
}

/// When the kept runtime cannot answer, or the first test is open, a fresh
/// one runs every test with all the time.
pub fn a_fresh_runtime_runs_what_the_kept_one_cannot_test() {
  use <- on_erlang
  let tests = [test_case("closed"), test_case("open")]
  assert split(tests, fn(_, _) { Error(Nil) }, [6000, 30_000])
    == #(Ok(#(10, "fresh")), mutation.FreshOnly, [#(["closed", "open"], 60)])
  let tests = [test_case("open"), test_case("closed")]
  // The kept runtime is not asked: its answer would stop the run.
  assert split(tests, fn(_, _) { Ok(#(11, "kept")) }, [7000])
    == #(Ok(#(10, "fresh")), mutation.FreshOnly, [#(["open", "closed"], 60)])
}

/// `run` only needs the rows, so it keeps no run of tests.
pub fn a_run_keeps_its_runs_of_tests_only_when_asked_test() {
  let tests = [test_case("closed")]
  assert mutation.noted(mutation.Forgotten, tests, Ok(#(0, "")), mutation.Kept)
    == []
  assert mutation.noted(
      mutation.Noted,
      tests,
      stopped(10, "closed"),
      mutation.Kept,
    )
    == [
      mutation.TestRun(
        tests: test_map.run_arguments(tests),
        status: 10,
        stopped: "m:closed",
        place: mutation.Kept,
      ),
    ]
}

/// Keeps what a fake was called with under `name`.
@external(erlang, "mutation_test_ffi", "bump_by")
fn bump_by(name: String, tests: List(String), seconds: Int) -> Nil {
  let _ = #(name, tests, seconds)
  Nil
}

/// What `bump_by` kept under `name`, in order, which it forgets.
@external(erlang, "mutation_test_ffi", "taken")
fn taken(name: String) -> List(#(List(String), Int)) {
  let _ = name
  []
}

@external(erlang, "mutation_test_ffi", "sleep")
fn sleep(milliseconds: Int) -> Nil {
  let _ = milliseconds
  Nil
}

/// Adds one to a counter that all processes share and returns it.
@external(erlang, "mutation_test_ffi", "bump")
fn bump(name: String) -> Int {
  let _ = name
  0
}

// Running commands ----------------------------------------------------------

pub fn long_output_keeps_its_start_and_end_test() {
  use <- on_erlang
  let full =
    int.range(from: 1, to: 200_001, with: [], run: fn(lines, number) {
      [int.to_string(number) <> "\n", ..lines]
    })
    |> list.reverse
    |> string.concat
  let size = string.byte_size(full)
  let assert Ok(head) =
    bit_array.from_string(full)
    |> bit_array.slice(at: 0, take: 65_536)
    |> result_to_string
  let assert Ok(tail) =
    bit_array.from_string(full)
    |> bit_array.slice(at: size - 65_536, take: 65_536)
    |> result_to_string
  let gap =
    "\n[" <> int.to_string(size - 131_072) <> " bytes of output left out]\n"
  assert run_command("seq", ["1", "200000"], in: ".", with: [])
    == Ok(#(0, head <> gap <> tail))
}

pub fn short_output_is_kept_whole_test() {
  use <- on_erlang
  assert run_command("seq", ["1", "3"], in: ".", with: [])
    == Ok(#(0, "1\n2\n3\n"))
}

pub fn the_environment_is_added_test() {
  use <- on_erlang
  assert run_command(
      "sh",
      ["-c", "printf '%s %s' \"$METAMON_PROBE\" \"$HOME\" && exit 3"],
      in: ".",
      with: [#("METAMON_PROBE", "+hmax 1")],
    )
    == Ok(#(3, "+hmax 1 " <> home()))
}

fn result_to_string(bits: Result(BitArray, Nil)) -> Result(String, Nil) {
  case bits {
    Ok(bits) -> bit_array.to_string(bits)
    Error(Nil) -> Error(Nil)
  }
}

@external(erlang, "metamon_ffi", "run_command")
fn run_command(
  executable: String,
  arguments: List(String),
  in directory: String,
  with environment: List(#(String, String)),
) -> Result(#(Int, String), Nil) {
  let _ = #(executable, arguments, directory, environment)
  Error(Nil)
}

@external(erlang, "mutation_test_ffi", "home")
fn home() -> String {
  ""
}

// Choosing and running ------------------------------------------------------

pub fn every_module_is_chosen_unless_excluded_test() {
  let all = ["src/b.gleam", "src/a.gleam", "src/a_ffi.erl", "src/c.gleam"]
  assert mutation.select_modules(all:, exclude: [], files: [], root: "")
    == ["src/a.gleam", "src/b.gleam", "src/c.gleam"]
  assert mutation.select_modules(
      all:,
      exclude: ["src/b.gleam"],
      files: [],
      root: "",
    )
    == ["src/a.gleam", "src/c.gleam"]
  assert mutation.select_modules(
      all:,
      exclude: ["src/b.gleam"],
      files: [
        "src/c.gleam",
        "src/b.gleam",
        "src/c.gleam",
      ],
      root: "",
    )
    == ["src/c.gleam"]
}

pub fn a_mutant_gets_four_times_the_clean_run_test() {
  assert mutation.mutant_timeout(0) == 60
  assert mutation.mutant_timeout(15_000) == 60
  assert mutation.mutant_timeout(16_000) == 64
  assert mutation.mutant_timeout(100_500) == 402
}

pub fn the_copy_leaves_out_build_output_and_git_test() {
  assert mutation.copied_entries([
      "gleam.toml", "build", "src", ".git", "test", "node_modules", "README.md",
    ])
    == ["gleam.toml", "src", "test", "README.md"]
}

pub fn a_survivor_is_retried_test() {
  let killed_on = fn(attempt) {
    fn(number) {
      case number == attempt {
        True -> Killed
        False -> Lived
      }
    }
  }
  assert mutation.retry_while_lived(2, killed_on(2)) == Killed
  assert mutation.retry_while_lived(1, killed_on(2)) == Lived
  assert mutation.retry_while_lived(0, killed_on(0)) == Killed
  assert mutation.retry_while_lived(2, fn(_) { TimedOut }) == TimedOut
}

pub fn a_baseline_needs_every_module_that_is_not_excluded_test() {
  let all = ["src/a.gleam", "src/b.gleam", "src/gen.gleam"]
  let results = fn(files, excluded) {
    Results(files:, excluded:, shard: Whole, rows: [])
  }
  assert mutation.is_full_run(
    results(["src/a.gleam", "src/b.gleam"], ["src/gen.gleam"]),
    all,
  )
  assert !mutation.is_full_run(results(["src/a.gleam"], ["src/gen.gleam"]), all)
  assert !mutation.is_full_run(results(["src/a.gleam", "src/b.gleam"], []), all)
  assert !mutation.is_full_run(
    Results(
      files: ["src/a.gleam", "src/b.gleam"],
      excluded: ["src/gen.gleam"],
      shard: Part(index: 1, count: 1),
      rows: [],
    ),
    all,
  )
}

// Shards --------------------------------------------------------------------

/// Every `count`-th mutant goes to the same part, so each mutant runs once
/// and the parts differ in size by at most one.
pub fn the_shards_split_the_mutants_without_overlap_test() {
  metamon.forall(
    generator.tuple2(
      generator.list_of(
        generator.int(generator.range(0, 1000)),
        length: generator.range(0, 40),
      ),
      generator.int(generator.range(1, 6)),
    ),
    fn(input) {
      let #(mutants, count) = input
      let parts =
        int.range(from: count, to: 0, with: [], run: fn(acc, index) {
          [mutation.select_shard(mutants, Part(index:, count:)), ..acc]
        })
      assert list.interleave(parts) == mutants
      assert list.map(parts, list.length)
        == list.index_map(parts, fn(_, index) {
          { list.length(mutants) - index + count - 1 } / count
        })
    },
  )
  assert mutation.select_shard([0, 1, 2, 3, 4, 5, 6], Part(index: 2, count: 3))
    == [1, 4]
  assert mutation.select_shard([1, 2, 3], Whole) == [1, 2, 3]
}

fn part(index: Int, count: Int, rows: List(mutation.Row)) -> mutation.Results {
  Results(
    files: ["src/a.gleam"],
    excluded: [],
    shard: Part(index:, count:),
    rows:,
  )
}

pub fn merged_shards_make_a_full_run_test() {
  let assert Ok(merged) =
    mutation.merge_results([
      part(2, 2, [row(3, 0, Lived)]),
      part(1, 2, [row(1, 0, Killed), row(2, 0, TimedOut)]),
    ])
  assert merged
    == Results(files: ["src/a.gleam"], excluded: [], shard: Whole, rows: [
      row(1, 0, Killed),
      row(2, 0, TimedOut),
      row(3, 0, Lived),
    ])
  assert mutation.is_full_run(merged, ["src/a.gleam"])
}

pub fn shards_that_do_not_fit_are_not_merged_test() {
  let whole =
    Results(files: ["src/a.gleam"], excluded: [], shard: Whole, rows: [])
  let other_modules =
    Results(..part(2, 2, []), files: ["src/a.gleam", "src/b.gleam"])
  assert mutation.merge_results([]) == Error(mutation.NoResults)
  assert mutation.merge_results([part(1, 2, [])])
    == Error(mutation.PartsMissingOrRepeated(count: 2))
  assert mutation.merge_results([part(1, 2, []), part(1, 2, [])])
    == Error(mutation.PartsMissingOrRepeated(count: 2))
  assert mutation.merge_results([part(1, 2, []), part(2, 3, [])])
    == Error(mutation.PartsMissingOrRepeated(count: 2))
  assert mutation.merge_results([part(1, 2, []), other_modules])
    == Error(mutation.DifferentRuns)
  assert mutation.merge_results([part(1, 1, []), whole])
    == Error(mutation.NotSharded)
}

pub fn the_document_check_compares_the_table_test() {
  let rows = [row(1, 0, Killed)]
  let assert Ok(current) =
    mutation.render_document(
      "<!-- mutation:start -->\n<!-- mutation:end -->\n",
      rows,
    )
  assert mutation.document_matches(current, rows)
  assert !mutation.document_matches(current, [row(1, 0, Lived)])
  assert mutation.document_matches("# Testing\n", rows)
}

// Line coverage -------------------------------------------------------------

pub fn test_modules_are_named_like_gleeunit_test() {
  assert mutation.test_module("test/a_test.gleam") == Ok("a_test")
  assert mutation.test_module("test/integration/b_test.gleam")
    == Ok("integration@b_test")
  assert mutation.test_module("test/support/c_ffi.erl") == Ok("c_ffi")
  assert mutation.test_module("test/c_ffi.mjs") == Error(Nil)
}

pub fn counts_become_one_lcov_record_per_module_test() {
  let counts = "b@c\t3\t0\na\t2\t5\nb@c\t1\t2\na\t1\t1\n"
  assert mutation.coverage_report(counts, dict.new())
    == #(
      "SF:src/a.gleam
DA:1,1
DA:2,5
LF:2
LH:2
end_of_record
SF:src/b/c.gleam
DA:1,2
DA:3,0
LF:2
LH:1
end_of_record
",
      "line coverage 75.0%: 3 of 4 lines reached",
    )
}

pub fn skipped_lines_and_malformed_counts_are_left_out_test() {
  let counts = "a\t1\t0\na\t2\t4\nb\t7\t0\nnot a count\na\tx\t1\n"
  assert mutation.coverage_report(
      counts,
      dict.from_list([#("a", [1]), #("b", [7])]),
    )
    == #(
      "SF:src/a.gleam\nDA:2,4\nLF:1\nLH:1\nend_of_record\n",
      "line coverage 100.0%: 1 of 1 lines reached",
    )
}

pub fn the_calls_of_a_line_in_several_runs_are_added_test() {
  // The tests reach line 1 of a and miss line 2. Two end-to-end runs reach
  // line 2; neither loaded module b, so b has only the counts of the tests.
  let tests = "a\t1\t1\na\t2\t0\nb\t4\t0\n"
  let first_run = "a\t2\t3\n"
  let second_run = "a\t1\t0\na\t2\t1\n"
  assert mutation.coverage_report(
      string.concat([tests, first_run, second_run]),
      dict.new(),
    )
    == #(
      string.concat([
        "SF:src/a.gleam\nDA:1,1\nDA:2,4\nLF:2\nLH:2\nend_of_record\n",
        "SF:src/b.gleam\nDA:4,0\nLF:1\nLH:0\nend_of_record\n",
      ]),
      "line coverage 66.7%: 2 of 3 lines reached",
    )
}

pub fn an_e2e_command_fails_unless_it_exits_with_zero_test() {
  assert mutation.e2e_failure("just e2e", Ok(0)) == Error(Nil)
  assert mutation.e2e_failure("just e2e", Ok(3))
    == Ok("the --e2e command exited with 3: just e2e")
  assert mutation.e2e_failure("just e2e", Error(Nil))
    == Ok("env is not on PATH, so --e2e cannot run: just e2e")
}

pub fn no_counts_make_an_empty_report_test() {
  assert mutation.coverage_report("", dict.new())
    == #("", "line coverage 100.0%: 0 of 0 lines reached")
}

pub fn only_erlang_externals_are_skipped_test() {
  let source =
    "import gleam/io

@external(erlang, \"m_ffi\", \"put\")
@external(javascript, \"./m_ffi.mjs\", \"put\")
pub fn put(key: String) -> Nil

@external(javascript, \"./m_ffi.mjs\", \"now\")
pub fn now() -> Int {
  0
}

/// Doc.
@external(erlang, \"m_ffi\", \"map\")
fn map(items: List(a)) -> List(a) {
  items
}
"
  assert mutation.external_lines(source) == Ok([5, 14])
}

pub fn coverage_needs_gleam_1_19_or_later_test() {
  assert mutation.check_gleam_version("gleam 1.19.0") == Ok(Nil)
  assert mutation.check_gleam_version("gleam 1.20.1") == Ok(Nil)
  assert mutation.check_gleam_version("gleam 2.0.0") == Ok(Nil)
  list.each(["gleam 1.18.1", "gleam 0.34.0", "nothing"], fn(version) {
    assert mutation.check_gleam_version(version)
      == Error(mutation.CoverageNeedsNewerGleam(version))
  })
}

pub fn the_package_name_comes_from_gleam_toml_test() {
  assert mutation.package_name("name = \"metamon\"\nversion = \"1.0.0\"\n")
    == Ok("metamon")
  assert mutation.package_name("# name = \"old\"\n  name=\"pkg\"\n")
    == Ok("pkg")
  assert mutation.package_name("version = \"1.0.0\"\n") == Error(Nil)
}

pub fn the_measuring_erl_counts_each_branch_test() {
  use <- on_erlang
  // The compiler that built this test run; older ones report Erlang lines.
  let assert Ok(#(0, version)) =
    run_command("gleam", ["--version"], in: ".", with: [])
  use <- bool.guard(
    mutation.check_gleam_version(string.trim(version)) != Ok(Nil),
    Nil,
  )
  let output = "build/coverage-test/counts.tsv"
  let assert Ok(Nil) = simplifile.create_directory_all("build/coverage-test")
  let assert Ok(packages) = simplifile.read_directory("build/dev/erlang")
  let paths =
    list.map(packages, fn(package) { "build/dev/erlang/" <> package <> "/ebin" })
  let assert Ok(#(0, _)) =
    run_command(
      "erl",
      list.flatten([
        ["-noshell", "-pa", ..paths],
        ["-eval", "metamon_ffi:measure_coverage().", "-extra", output],
        ["metamon", "coverage_fixture", "--", "coverage_fixture"],
      ]),
      in: ".",
      with: [],
    )
  let assert Ok(counts) = simplifile.read(output)
  // `sign` in test/coverage_fixture.gleam: the `case` on line 5 runs once,
  // the `True` branch on line 6 never and the `False` branch on line 7 once.
  assert string.contains(counts, "coverage_fixture\t5\t1\n")
  assert string.contains(counts, "coverage_fixture\t6\t0\n")
  assert string.contains(counts, "coverage_fixture\t7\t1\n")
}

// Running the tests that reach a mutant -------------------------------------

pub fn only_survivors_are_listed_after_the_marks_test() {
  let rows = [row(1, 0, Killed), row(2, 4, Lived), row(3, 0, TimedOut)]
  assert mutation.survivor_lines(rows) == ["LIVED src/a.gleam:2 + -> -"]
}

pub fn the_evidence_line_counts_each_kind_test() {
  assert mutation.evidence_line([
      ByCovering, ByDeciding, ByCovering, BySuite, ByCovering, BySuite,
    ])
    == "decided 3 by the tests that reach the mutant, 1 by every test that could notice it, 0 by a test that never ends and 2 by the whole suite"
}

pub fn a_copy_gets_the_absolute_path_of_a_local_dependency_test() {
  let text =
    "name = \"app\"
path = \"../core\"

[dependencies]
gleam_stdlib = \">= 0.44.0 and < 2.0.0\"
core = { path = \"../core\" }
tight = {path=\"../shared core\"}
single = { path = '../single' }
shared = { path = \"/srv/shared\" }
drive = { path = \"C:/libs/drive\" }
remote = { git = \"https://example.org/repo\", ref = \"main\", path = \"../core\" }

[dev-dependencies]
tools = { path = \"tools\" }
"
  assert local_paths.absolute(text, "/home/me/app") == "name = \"app\"
path = \"../core\"

[dependencies]
gleam_stdlib = \">= 0.44.0 and < 2.0.0\"
core = { path = \"/home/me/app/../core\" }
tight = {path=\"/home/me/app/../shared core\"}
single = { path = \"/home/me/app/../single\" }
shared = { path = \"/srv/shared\" }
drive = { path = \"C:/libs/drive\" }
remote = { git = \"https://example.org/repo\", ref = \"main\", path = \"../core\" }

[dev-dependencies]
tools = { path = \"/home/me/app/tools\" }
"
}

/// Only a dependency with a `path` and no `git` is a local one, and only a
/// package of the manifest with the source `local`.
pub fn a_copy_keeps_every_other_path_test() {
  let text =
    "dependencies = { filepath = \">= 1.0.0\" }

[tools.other]
core = { path = \"../core\" }
"
  assert local_paths.absolute(text, "/home/me/app") == text
  let git =
    "[dependencies]
core = { git = \"https://example.org/repo\", ref = \"main\", path = \"packages/core\" }
"
  assert local_paths.absolute(git, "/home/me/app") == git
  let manifest =
    "packages = [
  { name = \"core\", version = \"1.0.0\", build_tools = [\"gleam\"], requirements = [], source = \"local\", path = \"../core\" },
  { name = \"far\", version = \"1.0.0\", build_tools = [\"gleam\"], requirements = [], source = \"git\", repo = \"https://example.org/repo\", commit = \"abc\", path = \"packages/far\" },
]

[requirements]
core = { path = \"../core\" }
"
  assert local_paths.absolute(manifest, "/home/me/app") == "packages = [
  { name = \"core\", version = \"1.0.0\", build_tools = [\"gleam\"], requirements = [], source = \"local\", path = \"/home/me/app/../core\" },
  { name = \"far\", version = \"1.0.0\", build_tools = [\"gleam\"], requirements = [], source = \"git\", repo = \"https://example.org/repo\", commit = \"abc\", path = \"packages/far\" },
]

[requirements]
core = { path = \"/home/me/app/../core\" }
"
  // A key that only ends in `path` or in `git` is another key.
  let keys =
    "[dependencies]
core = { path = \"../core\" }
other = { filepath = \"../core\", digit = \"1\", path = \"../core\" }
"
  assert local_paths.absolute(keys, "/r") == "[dependencies]
core = { path = \"/r/../core\" }
other = { filepath = \"../core\", digit = \"1\", path = \"/r/../core\" }
"
  let comment = "[dependencies]\ncore = { path = \"../core\" } # not from git\n"
  assert local_paths.absolute(comment, "/r")
    == "[dependencies]\ncore = { path = \"/r/../core\" } # not from git\n"
  // A file that is not TOML stays as it is.
  assert local_paths.absolute("core = { path = ", "/home/me/app")
    == "core = { path = "
}

/// The root is written as a TOML string.
pub fn a_copy_escapes_the_root_of_the_project_test() {
  assert local_paths.absolute(
      "[dependencies]\ncore = { path = \"../core\" }\n",
      "/home/me/my \"app\"\\x",
    )
    == "[dependencies]\ncore = { path = \"/home/me/my \\\"app\\\"\\\\x/../core\" }\n"
}

pub fn an_error_says_what_went_wrong_test() {
  assert mutation.describe(mutation.FailedToReadFile(
      "a.json",
      simplifile.Enoent,
    ))
    == "cannot read a.json: No such file or directory"
  assert mutation.describe(mutation.FailedToWriteFile(
      "a.json",
      simplifile.Eacces,
    ))
    == "cannot write a.json: Permission denied"
  assert mutation.describe(mutation.FailedToCopyProject(
      "src",
      simplifile.Enospc,
    ))
    == "cannot copy src: No space left on device"
  assert mutation.describe(mutation.FailedToParseModule("src/a.gleam"))
    == "src/a.gleam: glance cannot parse this module"
  assert mutation.describe(mutation.NotAResultsFile("a.json"))
    == "a.json: not a mutation results file"
  assert mutation.describe(mutation.TimeoutCommandMissing)
    == "neither timeout nor gtimeout is on PATH (install GNU coreutils)"
  assert mutation.describe(mutation.ErlMissing)
    == "erl is not on PATH: coverage runs on the Erlang target"
  assert mutation.describe(mutation.NoPackageName)
    == "gleam.toml has no name line"
  assert mutation.describe(mutation.CoverageFailed(status: 3))
    == "measuring the coverage failed (erl exited with 3); build/coverage/lcov.info was left as it was"
  assert mutation.describe(mutation.E2ePrepareFailed(status: 2))
    == "compiling the modules for --e2e failed (erl exited with 2); build/coverage/lcov.info was left as it was"
  assert mutation.describe(mutation.UnmutatedTestsFailed(output: "1 failures"))
    == "the tests fail before any mutation:\n1 failures"
  assert string.starts_with(
    mutation.describe(mutation.CoverageNeedsNewerGleam(version: "gleam 1.18.0")),
    "coverage needs Gleam 1.19 or later",
  )
  assert string.ends_with(
    mutation.describe(mutation.CoverageNeedsNewerGleam(version: "gleam 1.18.0")),
    "gleam --version printed: gleam 1.18.0",
  )
}

pub fn a_merge_error_says_which_files_do_not_fit_test() {
  let describe = fn(reason) { mutation.describe(mutation.CannotMerge(reason)) }
  assert describe(mutation.NoResults)
    == "cannot merge the results: no results files"
  assert describe(mutation.DifferentRuns)
    == "cannot merge the results: the files were made from different modules or exclusions"
  assert describe(mutation.NotSharded)
    == "cannot merge the results: a results file is not from a sharded run"
  assert describe(mutation.PartsMissingOrRepeated(count: 3))
    == "cannot merge the results: every part from 1 to 3 must appear once"
}

/// A module given twice, in two spellings, is mutated once.
pub fn a_module_given_in_two_spellings_is_one_module_test() {
  assert mutation.select_modules(
      all: [],
      exclude: [],
      files: [
        "src/m.gleam", "./src/m.gleam", "src//m.gleam", "././src/n.gleam",
        ".//src/m.gleam", "src/./m.gleam", "src/a/./b/.//c.gleam",
        "src/../src/m.gleam", "src/a/x/../b/c.gleam",
      ],
      root: "",
    )
    == ["src/a/b/c.gleam", "src/m.gleam", "src/n.gleam"]
  // A path from the root of the file system stays one.
  assert mutation.select_modules(
      all: [],
      exclude: [],
      files: ["/src/m.gleam", "//src/./m.gleam"],
      root: "",
    )
    == ["/src/m.gleam"]
  // One inside the project is the module of the project, which the copies
  // of the project hold at the same path.
  assert mutation.select_modules(
      all: [],
      exclude: ["/home/me/app/src/n.gleam"],
      files: [
        "/home/me/app/src/m.gleam", "/home/me/app/src/n.gleam",
        "/home/me/app/../app/src/m.gleam", "/home/me/application/src/m.gleam",
        "../other/src/m.gleam",
      ],
      root: "/home/me/app",
    )
    == [
      "../other/src/m.gleam",
      "/home/me/application/src/m.gleam",
      "src/m.gleam",
    ]
  assert mutation.select_modules(
      all: ["src/m.gleam", "src/n.gleam"],
      exclude: ["./src/m.gleam"],
      files: [],
      root: "",
    )
    == ["src/n.gleam"]
}

pub fn a_project_with_the_added_erlang_module_is_noticed_test() {
  assert mutation.names_schema_module([
    "w0/src/a.gleam", "w0/src/native/metamon_schema_ffi.erl",
  ])
  assert mutation.names_schema_module(["metamon_schema_ffi.erl"])
  assert !mutation.names_schema_module([
    "w0/src/a.gleam", "w0/src/metamon_schema_ffi.gleam",
    "w0/src/other_metamon_schema_ffi.erl",
  ])
}

pub fn mutants_are_numbered_from_one_test() {
  assert mutation.numbered(["a", "b", "c"]) == [#(1, "a"), #(2, "b"), #(3, "c")]
  assert mutation.numbered([]) == []
}

pub fn the_built_line_counts_both_ways_test() {
  assert mutation.built_line(195, 209)
    == "compiled 195 of 209 mutants together, 14 left to compile one at a time"
  assert mutation.built_line(0, 3)
    == "compiled 0 of 3 mutants together, 3 left to compile one at a time"
}

pub fn the_map_line_gives_whole_seconds_test() {
  assert mutation.mapped_line(383, 1000, 3999)
    == "mapped 383 tests to the lines they reach in 2s"
}

pub fn a_path_in_a_copy_is_made_relative_to_it_test() {
  assert mutation.relative_to(
      "build/mutation/work/w0/src/a.gleam",
      "build/mutation/work/w0",
    )
    == "src/a.gleam"
}

pub fn a_share_of_the_map_gets_ten_times_the_suite_test() {
  assert mutation.map_timeout(60) == 600
}

pub fn the_map_status_says_whether_a_test_failed_alone_test() {
  assert mutation.map_status(0) == Ok(False)
  assert mutation.map_status(10) == Ok(True)
  assert mutation.map_status(1) == Error(Nil)
  assert mutation.map_status(2) == Error(Nil)
}

pub fn the_failed_test_is_read_from_the_last_line_test() {
  let fast =
    test_map.TestCase(
      module: "m_test",
      function: "fast_test",
      microseconds: 1,
      reductions: 30,
    )
  let slow =
    test_map.TestCase(
      module: "m_test",
      function: "slow_test",
      microseconds: 1_000_000,
      reductions: 900,
    )
  let tests = [fast, slow]
  assert mutation.failed_test("m_test:slow_test:4000:50000:900\n\n", tests)
    == Some(slow)
  assert mutation.failed_test("noise\nm_test:fast_test:2000:10000:30\n", tests)
    == Some(fast)
  assert mutation.failed_test("m_test:fast_test:2000:10000:30\nnoise\n", tests)
    == None
  // The line of a run that only tells whether the test ever ends.
  assert mutation.failed_test("m_test:fast_test:10000:10000:30\n", tests)
    == None
  assert mutation.failed_test("", tests) == None
}

pub fn only_a_plain_main_leaves_nothing_but_the_tests_test() {
  assert mutation.plain_main(
    "import gleeunit\npub fn main() -> Nil {\n  gleeunit.main()\n}\n",
  )
  assert !mutation.plain_main(
    "pub fn main() {\n  set_up()\n  gleeunit.main()\n}\n",
  )
  assert !mutation.plain_main("pub fn main() {\n  other.main()\n}\n")
  assert !mutation.plain_main("pub fn run() {\n  gleeunit.main()\n}\n")
  assert !mutation.plain_main("pub fn")
}

pub fn tests_that_take_half_the_timeout_need_the_whole_suite_test() {
  assert mutation.fits_the_suite(30_000, 60)
  assert !mutation.fits_the_suite(30_001, 60)
}

pub fn the_map_names_the_effect_of_each_test_test() {
  use <- on_erlang
  let output = "build/coverage-test/map.tsv"
  let assert Ok(Nil) = simplifile.create_directory_all("build/coverage-test")
  let assert Ok(packages) = simplifile.read_directory("build/dev/erlang")
  let paths =
    list.map(packages, fn(package) { "build/dev/erlang/" <> package <> "/ebin" })
  let assert Ok(#(0, _)) =
    run_command(
      "erl",
      list.flatten([
        ["-noshell", "-pa", ..paths],
        ["-eval", "metamon_tests:map().", "-extra", output, "metamon", "0", "1"],
        ["coverage_fixture", "--", "effects_fixture", "coverage_fixture"],
      ]),
      in: ".",
      with: [],
    )
  let assert Ok(text) = simplifile.read(output)
  let map = test_map.parse(text)
  assert map.complete
  let open =
    list.map(test_map.open_tests(map), fn(test_case) { test_case.function })
  assert list.sort(open, string.compare)
    == ["draws_a_seed_test", "reads_a_file_test", "reads_another_term_test"]
}

// Deciding a mutant ----------------------------------------------------------

fn test_case(name: String) {
  test_map.TestCase(module: "m", function: name, microseconds: 1, reductions: 1)
}

/// The answer of a run that stopped at the test `name`.
fn stopped(status: Int, name: String) {
  let assert [argument] = test_map.run_arguments([test_case(name)])
  Ok(#(status, "noise\n" <> argument <> "\n"))
}

/// The answer of the run that only tells whether the test `name` ever ends.
fn stopped_long(status: Int, name: String) {
  let #(argument, _) = test_map.endless_run(test_case(name))
  Ok(#(status, "noise\n" <> argument <> "\n"))
}

/// Decides a mutant that `closed` and `opened` reach, with `other` entering
/// its function too. `run` and `run_long` answer for the names of the tests
/// they get, the suite may take a minute, and a mutant the
/// whole suite decides has timed out, which no other answer here gives.
fn decided(run, run_long, elapsed: Int) {
  let names = fn(tests: List(test_map.TestCase)) {
    list.map(tests, fn(test_case) { test_case.function })
  }
  let opened = test_case("opened")
  mutation.decide(
    [test_case("closed"), opened],
    Some(
      test_map.Deciding(first: [test_case("other"), opened], again: [opened]),
    ),
    timeout: 60,
    started: 5000,
    actions: actions(
      fn(tests) { run(names(tests)) },
      fn(test_case: test_map.TestCase) { run_long(test_case.function) },
      elapsed,
    ),
  )
}

/// Actions on a copy that builds, `elapsed` milliseconds after the start at 5000.
fn actions(run, run_long, elapsed: Int) {
  mutation.Actions(
    build: fn() { Ok(Nil) },
    run:,
    run_long:,
    whole: fn() { TimedOut },
    now: fn() { 5000 + elapsed },
  )
}

fn passes(_) {
  Ok(#(0, ""))
}

pub fn a_mutant_every_test_passes_with_lives_test() {
  assert decided(passes, passes, 0) == #(Lived, ByDeciding)
}

pub fn a_failing_closed_test_kills_at_once_test() {
  let run = fn(names) {
    case names {
      ["closed", "opened"] -> stopped(10, "closed")
      _ -> passes(names)
    }
  }
  assert decided(run, passes, 0) == #(Killed, ByCovering)
}

pub fn a_failing_open_test_has_to_fail_again_alone_test() {
  let run = fn(alone) {
    fn(names) {
      case names {
        ["closed", "opened"] -> stopped(10, "opened")
        ["opened"] -> alone
        _ -> passes(names)
      }
    }
  }
  assert decided(run(stopped(10, "opened")), passes, 0) == #(Killed, ByCovering)
  assert decided(run(passes(Nil)), passes, 0) == #(TimedOut, BySuite)
  assert decided(run(stopped(11, "opened")), passes, 0) == #(TimedOut, BySuite)
}

pub fn a_failure_without_a_known_test_needs_the_suite_test() {
  let run = fn(status) { fn(_) { stopped(status, "unknown") } }
  assert decided(run(10), passes, 0) == #(TimedOut, BySuite)
  assert decided(run(11), passes, 0) == #(TimedOut, BySuite)
  assert decided(run(2), passes, 0) == #(TimedOut, BySuite)
}

pub fn a_test_that_enters_the_function_can_kill_test() {
  let run = fn(names) {
    case names {
      ["other", "opened"] -> stopped(10, "other")
      _ -> passes(names)
    }
  }
  assert decided(run, passes, 0) == #(Killed, ByDeciding)
}

pub fn a_slow_test_after_the_covering_ones_needs_the_suite_test() {
  let run = fn(names) {
    case names {
      ["other", "opened"] -> stopped(11, "other")
      _ -> passes(names)
    }
  }
  assert decided(run, passes, 0) == #(TimedOut, BySuite)
  // It runs once more alone, as one of the covering tests does.
  assert decided(run, stopped_long(11, _), 0) == #(TimedOut, ByEndless)
}

pub fn a_retry_of_the_open_tests_can_kill_test() {
  // The open tests run alone only in a retry and in its confirmation.
  let run = fn(names) {
    case names {
      ["opened"] -> stopped(10, "opened")
      _ -> passes(names)
    }
  }
  assert decided(run, passes, 0) == #(Killed, ByDeciding)
}

pub fn tests_that_leave_the_suite_too_little_time_do_not_decide_test() {
  assert decided(passes, passes, 30_000) == #(Lived, ByDeciding)
  assert decided(passes, passes, 30_001) == #(TimedOut, BySuite)
}

/// A test that waits past its time runs once more alone, for a hundred
/// times as long as it took, before the mutant counts as timed out.
pub fn a_test_that_never_ends_times_out_test() {
  let run = fn(names) {
    case names {
      ["closed", "opened"] -> stopped(11, "closed")
      _ -> passes(names)
    }
  }
  assert decided(run, stopped_long(11, _), 0) == #(TimedOut, ByEndless)
  assert decided(run, stopped_long(12, _), 0) == #(TimedOut, ByEndless)
  assert decided(run, stopped_long(13, _), 0) == #(TimedOut, ByEndless)
  assert decided(run, passes, 0) == #(TimedOut, BySuite)
  // An answer that does not name the run says nothing.
  assert decided(run, stopped(11, _), 0) == #(TimedOut, BySuite)
  assert decided(run, fn(_) { Ok(#(11, "")) }, 0) == #(TimedOut, BySuite)
}

/// A test that did a hundred times its work without ending does the same
/// work in every run, so no other run has to confirm it.
pub fn a_test_that_works_without_end_times_out_test() {
  // A run alone for longer would say that the test ends.
  let never = passes
  let run = fn(names) {
    case names {
      ["closed", "opened"] -> stopped(12, "closed")
      _ -> passes(names)
    }
  }
  assert decided(run, never, 0) == #(TimedOut, ByEndless)
  // So it is for a test that still computed when its time for that was over.
  let overtime = fn(names) {
    case names {
      ["closed", "opened"] -> stopped(13, "closed")
      _ -> passes(names)
    }
  }
  assert decided(overtime, never, 0) == #(TimedOut, ByEndless)
  // One of the tests that stand in for the suite.
  let other = fn(names) {
    case names {
      ["other", "opened"] -> stopped(12, "other")
      _ -> passes(names)
    }
  }
  assert decided(other, never, 0) == #(TimedOut, ByEndless)
  // The whole suite would not end either, however long the tests took.
  assert decided(other, never, 30_001) == #(TimedOut, ByEndless)
}

/// An open test can do other work in another run, so it runs again alone.
pub fn an_open_test_that_works_without_end_runs_again_test() {
  // A run alone for longer would say that the test ends.
  let never = passes
  let twice = fn(names) {
    case names {
      ["closed", "opened"] | ["opened"] -> stopped(12, "opened")
      _ -> passes(names)
    }
  }
  assert decided(twice, never, 0) == #(TimedOut, ByEndless)
  // It can reach its reductions in one run and its time in the other.
  let either = fn(names) {
    case names {
      ["closed", "opened"] -> stopped(12, "opened")
      ["opened"] -> stopped(13, "opened")
      _ -> passes(names)
    }
  }
  assert decided(either, never, 0) == #(TimedOut, ByEndless)
  // The run alone has to name the test.
  let unnamed = fn(names) {
    case names {
      ["closed", "opened"] -> stopped(12, "opened")
      ["opened"] -> Ok(#(12, ""))
      _ -> passes(names)
    }
  }
  assert decided(unnamed, never, 0) == #(TimedOut, BySuite)
  // A run alone that gives no answer confirms nothing.
  let unanswered = fn(names) {
    case names {
      ["closed", "opened"] -> stopped(12, "opened")
      ["opened"] -> Error(Nil)
      _ -> passes(names)
    }
  }
  assert decided(unanswered, never, 0) == #(TimedOut, BySuite)
  let once = fn(names) {
    case names {
      ["closed", "opened"] -> stopped(12, "opened")
      _ -> passes(names)
    }
  }
  assert decided(once, never, 0) == #(TimedOut, BySuite)
}

pub fn without_a_narrow_choice_only_a_repeated_failure_kills_test() {
  let decide = fn(covering, run) {
    mutation.decide(
      covering,
      None,
      timeout: 60,
      started: 5000,
      actions: actions(run, fn(_) { stopped(11, "closed") }, 0),
    )
  }
  let closed = [test_case("closed"), test_case("opened")]
  let once = fn(tests) {
    case tests {
      [_] -> passes(tests)
      _ -> stopped(10, "closed")
    }
  }
  assert decide([], passes) == #(TimedOut, BySuite)
  assert decide([], fn(_) { stopped(10, "closed") }) == #(TimedOut, BySuite)
  assert decide(closed, passes) == #(TimedOut, BySuite)
  assert decide(closed, once) == #(TimedOut, BySuite)
  assert decide(closed, fn(_) { stopped(10, "closed") })
    == #(Killed, ByCovering)
  assert decide(closed, fn(_) { stopped(11, "closed") }) == #(TimedOut, BySuite)
  assert decide(closed, fn(_) { stopped(12, "closed") })
    == #(TimedOut, ByEndless)
  let works_once = fn(tests) {
    case tests {
      [_] -> passes(tests)
      _ -> stopped(12, "closed")
    }
  }
  assert decide(closed, works_once) == #(TimedOut, BySuite)
}

pub fn a_mutant_that_does_not_build_runs_no_test_test() {
  let actions =
    mutation.Actions(..actions(passes, passes, 0), build: fn() {
      Error(CompileError)
    })
  assert mutation.decide(
      [],
      Some(test_map.Deciding(first: [], again: [])),
      timeout: 60,
      started: 5000,
      actions:,
    )
    == #(CompileError, ByCovering)
}
