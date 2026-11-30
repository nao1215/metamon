//// Which tests reach which lines, as `metamon_tests:map/0` writes it, and
//// the tests a mutant on a line has to run.

import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/option
import gleam/result
import gleam/string

/// One test function and how long it took alone, under `cover`.
pub type TestCase {
  TestCase(module: String, function: String, microseconds: Int)
}

/// The tests, and for each measured module its executable lines, in
/// ascending order, with the tests that reach each one.
pub type TestMap {
  TestMap(
    tests: Dict(Int, TestCase),
    lines: Dict(String, List(#(Int, List(Int)))),
  )
}

/// Reads the files `metamon_tests:map/0` writes, one per share, joined. The
/// tests a line lists in each share are added up. A malformed line is left
/// out, which only makes the mutants on it run the whole suite.
pub fn parse(text: String) -> TestMap {
  let #(tests, lines) =
    string.split(text, "\n")
    |> list.fold(#(dict.new(), dict.new()), fn(acc, line) {
      let #(tests, lines) = acc
      case string.split(line, "\t") {
        ["test", index, module, function, microseconds, "pass"] ->
          case int.parse(index), int.parse(microseconds) {
            Ok(index), Ok(microseconds) -> #(
              dict.insert(
                tests,
                index,
                TestCase(module:, function:, microseconds:),
              ),
              lines,
            )
            _, _ -> acc
          }
        ["line", module, number, indices] ->
          case int.parse(number) {
            Ok(number) -> #(
              tests,
              add_line(lines, module, number, parse_indices(indices)),
            )
            Error(Nil) -> acc
          }
        _ -> acc
      }
    })
  TestMap(
    tests:,
    lines: dict.map_values(lines, fn(_, entries) {
      dict.to_list(entries)
      |> list.sort(fn(left, right) { int.compare(left.0, right.0) })
    }),
  )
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

/// Milliseconds a test may run under a mutant: four times as long as it
/// took alone, and at least two seconds.
pub fn test_limit(test_case: TestCase) -> Int {
  int.max(2000, test_case.microseconds * 4 / 1000)
}

/// The arguments `metamon_tests:run/0` takes for `tests`.
pub fn run_arguments(tests: List(TestCase)) -> List(String) {
  list.map(tests, fn(test_case) {
    test_case.module
    <> ":"
    <> test_case.function
    <> ":"
    <> int.to_string(test_limit(test_case))
  })
}

/// Seconds the run of `tests` may take as a whole: the sum of their limits
/// and half a minute to start the runtime.
pub fn run_timeout(tests: List(TestCase)) -> Int {
  30 + int.sum(list.map(tests, test_limit)) / 1000
}
