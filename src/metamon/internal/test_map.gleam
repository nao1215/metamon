//// Which tests reach which lines, as `metamon_tests:map/0` writes it, and
//// the tests a mutant on a line has to run.

import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/set.{type Set}
import gleam/string

/// One test function, how long it took alone, under `cover`, and how many
/// reductions its process took for that. The runtime counts the work of a
/// process in reductions, about one for each call of a function, so a test
/// takes as many on a slow or busy machine as on a fast one.
pub type TestCase {
  TestCase(module: String, function: String, microseconds: Int, reductions: Int)
}

/// The tests by index, in the order of the whole suite, and for each measured
/// module its executable lines, in ascending order, with the tests that reach
/// each one. `open` holds the tests whose result can depend on more than the
/// code they run, `at_start` the lines that ran before the first test, by
/// module, and `complete` is false when the whole suite runs a test that is
/// not in the map.
pub type TestMap {
  TestMap(
    tests: Dict(Int, TestCase),
    lines: Dict(String, List(#(Int, List(Int)))),
    open: Set(Int),
    at_start: Dict(String, List(Int)),
    complete: Bool,
  )
}

/// The tests that decide whether a mutant lives in place of the whole suite:
/// `first` once, then `again` for each retry.
pub type Deciding {
  Deciding(first: List(TestCase), again: List(TestCase))
}

/// What reading a map collects before the open tests are known.
type Parsed {
  Parsed(
    tests: Dict(Int, TestCase),
    lines: Dict(String, Dict(Int, List(Int))),
    effects: List(#(Int, String)),
    at_start: Dict(String, List(Int)),
    complete: Bool,
  )
}

/// Reads the files `metamon_tests:map/0` writes, one per share, joined. The
/// tests a line lists in each share are added up. A malformed line is left
/// out, which only makes the mutants on it run the whole suite.
pub fn parse(text: String) -> TestMap {
  let parsed =
    string.split(text, "\n")
    |> list.filter(fn(line) { line != "" })
    |> list.fold(
      Parsed(dict.new(), dict.new(), [], dict.new(), complete: True),
      fn(parsed, line) {
        parse_line(parsed, string.split(line, "\t"))
        |> result.unwrap(Parsed(..parsed, complete: False))
      },
    )
  TestMap(
    tests: parsed.tests,
    lines: dict.map_values(parsed.lines, fn(_, entries) {
      dict.to_list(entries)
      |> list.sort(fn(left, right) { int.compare(left.0, right.0) })
    }),
    open: open_indices(parsed.effects),
    at_start: parsed.at_start,
    complete: parsed.complete,
  )
}

/// `parsed` with the fields of one more line. `Error(Nil)` for a test that is
/// not in the map: one that failed alone, a generator or a malformed line.
fn parse_line(parsed: Parsed, fields: List(String)) -> Result(Parsed, Nil) {
  case fields {
    ["test", index, module, function, microseconds, "pass", effect, work] -> {
      use index <- result.try(int.parse(index))
      use microseconds <- result.try(int.parse(microseconds))
      use reductions <- result.map(int.parse(work))
      let test_case = TestCase(module:, function:, microseconds:, reductions:)
      Parsed(
        ..parsed,
        tests: dict.insert(parsed.tests, index, test_case),
        effects: [#(index, effect), ..parsed.effects],
      )
    }
    ["line", module, number, indices] -> {
      use number <- result.map(int.parse(number))
      let lines = add_line(parsed.lines, module, number, parse_indices(indices))
      Parsed(..parsed, lines:)
    }
    ["start", module, number] -> {
      use number <- result.map(int.parse(number))
      let at_start =
        dict.upsert(parsed.at_start, module, fn(known) {
          [number, ..option.unwrap(known, [])]
        })
      Parsed(..parsed, at_start:)
    }
    _ -> Error(Nil)
  }
}

/// The tests whose result can depend on more than the code they run. Reading
/// an environment variable gives the same value on every run, unless a test
/// sets one.
fn open_indices(effects: List(#(Int, String))) -> Set(Int) {
  let sets_variables = list.any(effects, fn(entry) { entry.1 == "setenv" })
  list.filter_map(effects, fn(entry) {
    case entry.1 {
      "closed" -> Error(Nil)
      "getenv" if !sets_variables -> Error(Nil)
      _ -> Ok(entry.0)
    }
  })
  |> set.from_list
}

fn add_line(
  lines: Dict(String, Dict(Int, List(Int))),
  module: String,
  number: Int,
  indices: List(Int),
) -> Dict(String, Dict(Int, List(Int))) {
  use entries <- dict.upsert(lines, module)
  use known <- dict.upsert(option.unwrap(entries, dict.new()), number)
  list.append(indices, option.unwrap(known, []))
}

fn parse_indices(text: String) -> List(Int) {
  string.split(text, ",") |> list.filter_map(int.parse)
}

/// The tests a mutant on `line` of `module` runs, fastest first. The line
/// the runtime counts for an expression that spans lines is the one it
/// starts on, so a line that is not executable counts as the executable
/// line before it. An empty list means no test is known to reach the line,
/// and the mutant runs the whole suite.
pub fn covering(map: TestMap, module: String, line: Int) -> List(TestCase) {
  dict.get(map.lines, module)
  |> result.unwrap([])
  |> list.take_while(fn(entry) { entry.0 <= line })
  |> list.last
  |> result.map(fn(entry) { entry.1 })
  |> result.unwrap([])
  |> list.filter_map(dict.get(map.tests, _))
  |> list.sort(fn(left, right) {
    int.compare(left.microseconds, right.microseconds)
  })
}

/// The tests that decide a mutant whose function spans `lines` of `module`,
/// after the tests in `passed` let it live. A test that is not open and never
/// enters the function runs the same code as without the mutant and passes, so
/// it is left out, and one of those that already passed does not run again.
/// `None` means that only the whole suite can decide.
pub fn deciding(
  map: TestMap,
  module: String,
  lines: #(Int, Int),
  passed: List(TestCase),
) -> Option(Deciding) {
  let inside = fn(line) { lines.0 <= line && line <= lines.1 }
  let counted =
    dict.get(map.lines, module)
    |> result.unwrap([])
    |> list.filter(fn(entry) { inside(entry.0) })
  let ran_at_start =
    dict.get(map.at_start, module) |> result.unwrap([]) |> list.any(inside)
  case map.complete && !ran_at_start, counted {
    True, [_, ..] -> {
      let entering =
        list.flat_map(counted, fn(entry) { entry.1 }) |> set.from_list
      let again = open_tests(map)
      let first =
        in_order(map, set.union(entering, map.open))
        |> list.filter(fn(test_case) {
          list.contains(again, test_case) || !list.contains(passed, test_case)
        })
      Some(Deciding(first:, again:))
    }
    _, _ -> None
  }
}

/// `map` for a project where only the whole suite can decide a survivor.
pub fn without_deciding(map: TestMap) -> TestMap {
  TestMap(..map, complete: False)
}

/// The open tests, in the order of the whole suite.
pub fn open_tests(map: TestMap) -> List(TestCase) {
  in_order(map, map.open)
}

fn in_order(map: TestMap, indices: Set(Int)) -> List(TestCase) {
  set.to_list(indices)
  |> list.sort(int.compare)
  |> list.filter_map(dict.get(map.tests, _))
}

/// Milliseconds a test may run under a mutant: four times as long as it
/// took alone, at least two seconds and at most the 50 seconds that
/// `gleam test` gives it.
fn test_limit(test_case: TestCase) -> Int {
  int.clamp(test_case.microseconds * 4 / 1000, min: 2000, max: 50_000)
}

/// Milliseconds after which a test counts as one that never ends with a
/// mutant: a hundred times as long as it took alone, at least ten seconds
/// and at most the 50 seconds that `gleam test` gives it.
fn endless_limit(test_case: TestCase) -> Int {
  int.clamp(test_case.microseconds * 100 / 1000, min: 10_000, max: 50_000)
}

/// The arguments `metamon_tests:run/0` takes for `tests`. A test that is
/// past `test_limit` and has done more work than it did alone is still
/// computing, so it may go on until `endless_limit`.
pub fn run_arguments(tests: List(TestCase)) -> List(String) {
  list.map(tests, fn(test_case) { argument(test_case, test_limit(test_case)) })
}

/// The argument of `metamon_tests:run/0` that tells whether a test never ends
/// with a mutant, and the seconds that run may take. The test may wait until
/// `endless_limit` whatever work it has done.
pub fn endless_run(test_case: TestCase) -> #(String, Int) {
  let limit = endless_limit(test_case)
  #(argument(test_case, limit), 30 + limit / 1000)
}

/// A test for `metamon_tests:run/0`: its name, the milliseconds it may wait,
/// those it may compute and the reductions it took alone.
fn argument(test_case: TestCase, milliseconds: Int) -> String {
  [
    test_case.module,
    test_case.function,
    int.to_string(milliseconds),
    int.to_string(endless_limit(test_case)),
    int.to_string(test_case.reductions),
  ]
  |> string.join(":")
}

/// Seconds the run of `tests` may take as a whole: as long as each of them
/// may compute, and half a minute to start the runtime.
pub fn run_timeout(tests: List(TestCase)) -> Int {
  30 + int.sum(list.map(tests, endless_limit)) / 1000
}
