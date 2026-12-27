//// The commands of `gleam run -m metamon/mutation` on a small project that
//// `main` writes to `build/mutation-e2e`. It runs on Erlang, as the commands
//// do, and needs `timeout` from GNU coreutils. It is not a test that
//// gleeunit finds: it takes more than a minute, and a mutation run of this
//// repository would start it for every mutant of the commands.

import gleam/bool
import gleam/int
import gleam/io
import gleam/list
import gleam/string
import metamon/internal/mutation.{
  type TestRun, Baseline, Both, Coverage, DocCheck, FreshOnly, Gate, Kept,
  Killed, ListMutants, Lived, Merge, Part, Run, TimedOut, Whole,
}
import metamon/internal/schema
import simplifile

const project: String = "build/mutation-e2e"

const manifest: String =
  "name = \"e2e_subject\"
version = \"1.0.0\"

[dependencies]
gleam_stdlib = \">= 0.44.0 and < 2.0.0\"
metamon = { path = \"../..\" }

[dev-dependencies]
gleeunit = \">= 1.0.0 and < 2.0.0\"
"

const subject: String =
  "import gleam/int

pub fn is_adult(age: Int) -> Bool {
  age >= 18
}

pub fn total(a: Int, b: Int) -> Int {
  a + b
}

/// The mutant of the first `&&` is compiled alone.
pub fn all(a: Bool, b: Bool, c: Bool) -> Bool {
  a && b && c
}

/// No test calls this function.
pub fn spare(a: Int) -> Int {
  a - 1
}

/// The test that only computes passes with either `+` as `-`.
pub fn sum(a: Int, b: Int, c: Int) -> Int {
  a + b + c
}

/// With `>=` as `>`, 0 takes the branch that draws a number.
pub fn steady(value: Int) -> Int {
  case value >= 0 {
    True -> value
    False -> value + int.random(1)
  }
}
"

/// A function for the end of `subject`, and its test. A mutant that never
/// ends has timed out as soon as its test took a hundred million reductions,
/// when the compiler keeps the lines of the source, as Gleam 1.19 and later
/// do. Otherwise the whole suite decides and waits 50 seconds for the test,
/// so the project has this function only with such a compiler.
const endless_subject: String =
  "
/// With `-` as `+` this never ends.
pub fn count_down(from: Int) -> Int {
  case from <= 0 {
    True -> from
    False -> count_down(from - 1)
  }
}
"

const tests: String =
  "import e2e_subject
import gleam/int
import gleeunit

pub fn main() -> Nil {
  gleeunit.main()
}

pub fn is_adult_test() {
  assert !e2e_subject.is_adult(17)
  assert e2e_subject.is_adult(18)
}

pub fn total_test() {
  assert e2e_subject.total(2, 3) == 5
}

pub fn all_test() {
  assert e2e_subject.all(True, True, True)
  assert !e2e_subject.all(False, True, True)
  assert !e2e_subject.all(True, False, True)
  assert !e2e_subject.all(True, True, False)
}

pub fn sum_test() {
  assert e2e_subject.sum(1, 0, 0) == 1
}

/// Drawing a number makes this test open.
pub fn sum_of_drawn_numbers_test() {
  let drawn = int.random(5) + 1
  assert e2e_subject.sum(1, drawn, drawn) == 1 + 2 * drawn
}

pub fn steady_test() {
  assert e2e_subject.steady(0) == 0
  assert e2e_subject.steady(5) == 5
}
"

const endless_tests: String =
  "
pub fn count_down_test() {
  assert e2e_subject.count_down(3) == 0
}
"

const document: String =
  "# Testing

<!-- mutation:start -->
<!-- mutation:end -->
"

/// Writes a file of the project unless it holds `text` already.
fn write(path: String, text: String) -> Nil {
  let path = project <> "/" <> path
  case simplifile.read(path) == Ok(text) {
    True -> Nil
    False -> {
      let assert Ok(Nil) = simplifile.write(path, text)
      Nil
    }
  }
}

fn write_project(exact: Bool) -> Nil {
  list.each(["src", "test", "doc"], fn(directory) {
    let assert Ok(Nil) =
      simplifile.create_directory_all(project <> "/" <> directory)
  })
  write("gleam.toml", manifest)
  let #(subject, tests) = case exact {
    True -> #(subject <> endless_subject, tests <> endless_tests)
    False -> #(subject, tests)
  }
  write("src/e2e_subject.gleam", subject)
  write("test/e2e_subject_test.gleam", tests)
  let assert Ok(Nil) = simplifile.write(project <> "/doc/testing.md", document)
  let _ = simplifile.delete(project <> "/doc/mutation")
  Nil
}

fn statuses() -> List(#(String, mutation.Status)) {
  let assert Ok(text) = simplifile.read("build/mutation/results.json")
  let assert Ok(results) = mutation.results_from_json(text)
  list.map(results.rows, fn(row) { #(row.function, row.status) })
}

/// Runs the commands in the project and takes the project away again.
/// `gleam run -m mutation_e2e` starts here, and so does the test in
/// `mutation_e2e_test` when it is asked to.
pub fn main() -> Nil {
  let exact = mutation.check_gleam_version(gleam_version()) == Ok(Nil)
  resident_cases()
  write_project(exact)
  in_directory(project, fn() {
    run_and_record(exact)
    compare_ways(exact)
    join_parts()
    measure_lines()
  })
  let assert Ok(Nil) = simplifile.delete(project)
  io.println("the commands of metamon/mutation work on a project")
}

/// The status of every mutant of the project, in the order of the results.
fn expected(exact: Bool) -> List(#(String, mutation.Status)) {
  let always = [
    #("is_adult", Killed),
    #("total", Killed),
    #("all", Killed),
    #("all", Killed),
    #("spare", Lived),
    #("sum", Killed),
    #("sum", Killed),
    #("steady", Lived),
    #("steady", Lived),
  ]
  case exact {
    True ->
      list.append(always, [#("count_down", Killed), #("count_down", TimedOut)])
    False -> always
  }
}

/// Every run of tests for a built-in mutant gives the same answer in the
/// resident runtime of the copy as in a fresh one, so each mutant gets the
/// status and the test that kills it either way. `Both` runs them both ways.
fn compare_ways(exact: Bool) -> Nil {
  let assert Ok(decisions) =
    mutation.run_traced(
      workers: 1,
      exclude: [],
      files: [],
      shard: Whole,
      way: Both,
    )
  assert list.map(decisions, fn(decision) {
      #(decision.row.function, decision.row.status)
    })
    == expected(exact)
  let answers = fn(runs: List(TestRun)) {
    list.map(runs, fn(run) { #(run.tests, run.status, run.stopped) })
  }
  list.each(decisions, fn(decision) {
    assert decision.compared == []
      || answers(decision.compared) == answers(decision.runs)
  })
  // With lines that are not those of the source, other tests run for a
  // mutant, so only the answers are compared.
  use <- bool.guard(!exact, Nil)
  // Which of the runs the resident runtime answered, for the mutants of one
  // function.
  let resident = fn(function) {
    list.filter(decisions, fn(decision) { decision.row.function == function })
    |> list.flat_map(fn(decision) { decision.compared })
    |> list.map(fn(run) { #(run.status, run.place) })
  }
  // The tests of these functions only compute. The first `&&` of `all` is
  // compiled alone, which leaves nothing to compare.
  assert resident("is_adult") == [#(10, Kept)]
  assert resident("all") == [#(10, Kept)]
  // With `>=` as `>` the test of `steady` draws a number, which could leave
  // something behind, so the resident runtime ends and a fresh one runs the
  // test again. The runs after it are those of the open test.
  let assert [#(0, FreshOnly), ..] = resident("steady")
  assert list.all(resident("steady"), fn(run) { run == #(0, FreshOnly) })
  // These come after `steady`, so another resident runtime answers for the
  // test that fails. The test that works without end takes the same
  // reductions in a fresh runtime, so the resident one answers for it too.
  assert resident("count_down") == [#(10, Kept), #(12, Kept)]
}

/// What the resident runtime does with code that a fresh runtime could
/// answer differently for. Each case is a package of Erlang modules, and a
/// request is the number of a mutant and its tests. An answer comes with
/// whether the runtime stays for the next request.
fn resident_cases() -> Nil {
  let passed = Ok(#(0, ""))
  let run = fn(name) { "resident_case_test:" <> name <> ":20000:20000:0" }
  // A test that took 50 reductions alone, which may wait for 300
  // milliseconds and compute for 20 seconds.
  let measured = fn(name) { "resident_case_test:" <> name <> ":300:20000:50" }
  let stopped = fn(status, name) { Ok(#(status, run(name) <> "\n")) }
  let tests =
    "-module(resident_case_test).
-export([passes_test/0, makes_an_atom_test/0, finds_no_atom_test/0,
         writes_a_term_test/0, finds_no_term_test/0, grows_test/0,
         never_ends_test/0, waits_test/0, counts_test/0, copies_test/0]).

passes_test() -> ok.

%% The compiler must not know the name.
name() -> put(resident_case_name, \"resident_case_made\"), get(resident_case_name).

makes_an_atom_test() -> list_to_atom(name()).

finds_no_atom_test() ->
    try list_to_existing_atom(name()) of
        _ -> exit(found)
    catch
        error:badarg -> ok
    end.

writes_a_term_test() -> persistent_term:put(resident_case_term, 1).

finds_no_term_test() -> none = persistent_term:get(resident_case_term, none).

grows_test() -> grow([]).

grow(List) -> grow([List, List | List]).

never_ends_test() -> never_ends_test().

waits_test() -> receive after infinity -> ok end.

%% More than the 50 reductions of `measured`, and then longer than its 300
%% milliseconds.
counts_test() -> count(1000), receive after 400 -> ok end.

%% Few reductions for the time it takes, so the time is over first.
copies_test() -> copy(binary:copy(<<0>>, 1000000)).

copy(Binary) -> copy(binary:copy(Binary)).

count(0) -> ok;
count(Left) -> count(Left - 1).
"
  let cache =
    "-module(resident_case_cache).
-on_load(init/0).
-export([read/0]).

init() -> persistent_term:put(resident_case_cache, metamon_schema_ffi:active()).

read() -> persistent_term:get(resident_case_cache).
"
  // With the module that reads the number of the active mutant, as a copy
  // with built-in mutants has it.
  let only_tests = [
    #("metamon_schema_ffi", schema.ffi_source),
    #("resident_case_test", tests),
  ]
  // Tests that only compute leave the runtime as it was.
  assert resident_answers(only_tests, [
      #(1, [run("passes_test"), run("finds_no_term_test")]),
      #(2, [run("finds_no_term_test")]),
    ])
    == [#(passed, True), #(passed, True)]
  // A module that reads the mutant when it is loaded has the result of no
  // mutant here and that of mutant 1 in a fresh runtime.
  assert resident_answers([#("resident_case_cache", cache), ..only_tests], [
      #(1, [run("passes_test")]),
    ])
    == [#(Error(Nil), False)]
  // An atom stays for good, and the tests after it in a fresh runtime would
  // not find it, so a fresh one has to run them all.
  assert resident_answers(only_tests, [
      #(1, [run("passes_test"), run("makes_an_atom_test")]),
      #(2, [run("finds_no_atom_test")]),
    ])
    == [#(Error(Nil), False), #(passed, True)]
  // So does a term, and a fresh runtime has to run that test again.
  assert resident_answers(only_tests, [
      #(1, [run("passes_test"), run("writes_a_term_test")]),
      #(2, [run("finds_no_term_test")]),
    ])
    == [#(Error(Nil), False), #(passed, True)]
  // A test that the runtime stops for its memory fails, and the tests after
  // it would run slower.
  assert resident_answers(only_tests, [
      #(1, [run("passes_test"), run("grows_test"), run("passes_test")]),
      #(2, [run("passes_test")]),
    ])
    == [#(stopped(10, "grows_test"), False), #(passed, True)]
  // A test that runs past its time here could end in time in a fresh
  // runtime, so a fresh one has to say.
  assert resident_answers(only_tests, [
      #(1, [run("passes_test"), "resident_case_test:never_ends_test:300:300:0"]),
      #(2, [run("passes_test")]),
    ])
    == [#(Error(Nil), False), #(passed, True)]
  // So it is for a test that waits, whatever it took alone.
  assert resident_answers(only_tests, [
      #(1, [run("passes_test"), measured("waits_test")]),
      #(2, [run("passes_test")]),
    ])
    == [#(Error(Nil), False), #(passed, True)]
  // A test that works without end takes the same reductions in a fresh
  // runtime, so the answer stands. Its process was killed, so the runtime
  // ends.
  assert resident_answers(only_tests, [
      #(1, [run("passes_test"), measured("never_ends_test")]),
      #(2, [run("passes_test")]),
    ])
    == [
      #(Ok(#(12, measured("never_ends_test") <> "\n")), False),
      #(passed, True),
    ]
  // A test that still computes when its time is over, here 100 milliseconds,
  // could end in time in a fresh runtime. It takes a hundred million
  // reductions in about a second.
  let copies = "resident_case_test:copies_test:100:300:50"
  assert resident_answers(only_tests, [
      #(1, [run("passes_test"), copies]),
      #(2, [run("passes_test")]),
    ])
    == [#(Error(Nil), False), #(passed, True)]
  // So could one that would end. It is not endless before it took a hundred
  // million reductions.
  assert resident_answers(only_tests, [
      #(1, [run("passes_test"), measured("counts_test")]),
      #(2, [run("passes_test")]),
    ])
    == [#(Error(Nil), False), #(passed, True)]
}

@external(erlang, "mutation_test_ffi", "resident_answers")
fn resident_answers(
  sources: List(#(String, String)),
  requests: List(#(Int, List(String))),
) -> List(#(Result(#(Int, String), Nil), Bool)) {
  let _ = #(sources, requests)
  []
}

/// `run`, then the commands that read its results.
fn run_and_record(exact: Bool) -> Nil {
  assert mutation.execute(ListMutants(exclude: [], files: [], shard: Whole))
    == Ok(0)
  assert mutation.execute(Run(workers: 1, exclude: [], files: [], shard: Whole))
    == Ok(0)
  assert statuses() == expected(exact)
  // The copies are gone after the run.
  assert simplifile.is_directory("build/mutation/work") == Ok(False)

  // Without a baseline the gate cannot read it.
  let assert Error(mutation.FailedToReadFile(
    path: "doc/mutation/baseline.json",
    ..,
  )) = mutation.execute(Gate)
  assert mutation.execute(Baseline) == Ok(0)
  assert mutation.execute(Gate) == Ok(0)
  assert mutation.execute(DocCheck) == Ok(0)
  let assert Ok(text) = simplifile.read("doc/testing.md")
  let counts = case exact {
    True -> "7 | 3 | 1 | 72.7%"
    False -> "6 | 3 | 0 | 66.7%"
  }
  assert text == "# Testing

<!-- mutation:start -->
| Module | Killed | Lived | Timed out | Score |
|---|---:|---:|---:|---:|
| `e2e_subject` | " <> counts <> " |
| all | " <> counts <> " |
<!-- mutation:end -->
"
  // A table that no longer matches the baseline fails the check.
  let assert Ok(Nil) = simplifile.write("doc/testing.md", document)
  assert mutation.execute(DocCheck) == Ok(1)
}

/// `merge` joins the files of the parts of a run. The joined results show a
/// survivor that the baseline does not list, so the gate fails.
fn join_parts() -> Nil {
  let row = fn(function, line, status) {
    mutation.Row(
      file: "src/e2e_subject.gleam",
      line:,
      column: 6,
      function:,
      mutator: ">= -> >",
      text: "age >= 18",
      status:,
    )
  }
  let part = fn(index, rows) {
    let path = "build/part" <> int.to_string(index) <> ".json"
    let results =
      mutation.Results(
        files: ["src/e2e_subject.gleam"],
        excluded: [],
        shard: Part(index:, count: 2),
        rows:,
      )
    let assert Ok(Nil) =
      simplifile.write(path, mutation.results_to_json(results))
    path
  }
  let first = part(1, [row("is_adult", 2, Lived)])
  let second = part(2, [row("total", 6, Killed)])
  assert mutation.execute(Merge(paths: [first]))
    == Error(mutation.CannotMerge(mutation.PartsMissingOrRepeated(count: 2)))
  assert mutation.execute(Merge(paths: [second, first])) == Ok(0)
  assert statuses() == [#("is_adult", Lived), #("total", Killed)]
  assert mutation.execute(Gate) == Ok(1)
  let assert Error(mutation.NotAResultsFile(path: "gleam.toml")) =
    mutation.execute(Merge(paths: ["gleam.toml"]))
  Nil
}

/// `coverage` writes the lines that the tests of the project reach. A
/// Gleam before 1.19 gives no lines to count, and the command says so.
fn measure_lines() -> Nil {
  case mutation.execute(Coverage(e2e: [])) {
    Error(mutation.CoverageNeedsNewerGleam(version:)) -> {
      // Only a Gleam before 1.19 may say so.
      let assert Ok(#("gleam 1", rest)) = string.split_once(version, ".")
      let assert Ok(#(minor, _)) = string.split_once(rest, ".")
      let assert Ok(minor) = int.parse(minor)
      assert minor < 19
    }
    outcome -> {
      assert outcome == Ok(0)
      let assert Ok(text) = simplifile.read("build/coverage/lcov.info")
      assert text == "SF:src/e2e_subject.gleam
DA:4,2
DA:8,1
DA:13,4
DA:18,0
DA:23,2
DA:28,2
DA:29,2
DA:30,0
DA:36,4
DA:37,1
DA:38,3
LF:11
LH:9
end_of_record
"
    }
  }
}

@external(erlang, "mutation_test_ffi", "in_directory")
fn in_directory(directory: String, run: fn() -> Nil) -> Nil {
  let _ = directory
  run()
}

@external(erlang, "mutation_test_ffi", "gleam_version")
fn gleam_version() -> String {
  ""
}
