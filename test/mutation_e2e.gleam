//// The commands of `gleam run -m metamon/mutation` on a small project that
//// `main` writes to `build/mutation-e2e`. It runs on Erlang, as the commands
//// do, and needs `timeout` from GNU coreutils. It is not a test that
//// gleeunit finds: it takes most of a minute, and a mutation run of this
//// repository would start it for every mutant of the commands.

import gleam/int
import gleam/io
import gleam/list
import gleam/string
import metamon/internal/mutation.{
  Baseline, Coverage, DocCheck, Gate, Killed, ListMutants, Lived, Merge, Part,
  Run, Whole,
}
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
  "pub fn is_adult(age: Int) -> Bool {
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
"

const tests: String =
  "import e2e_subject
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

fn write_project() -> Nil {
  list.each(["src", "test", "doc"], fn(directory) {
    let assert Ok(Nil) =
      simplifile.create_directory_all(project <> "/" <> directory)
  })
  write("gleam.toml", manifest)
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
  write_project()
  in_directory(project, fn() {
    run_and_record()
    join_parts()
    measure_lines()
  })
  let assert Ok(Nil) = simplifile.delete(project)
  io.println("the commands of metamon/mutation work on a project")
}

/// `run`, then the commands that read its results.
fn run_and_record() -> Nil {
  assert mutation.execute(ListMutants(exclude: [], files: [], shard: Whole))
    == Ok(0)
  assert mutation.execute(Run(workers: 1, exclude: [], files: [], shard: Whole))
    == Ok(0)
  assert statuses()
    == [
      #("is_adult", Killed),
      #("total", Killed),
      #("all", Killed),
      #("all", Killed),
      #("spare", Lived),
    ]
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
  assert text == "# Testing

<!-- mutation:start -->
| Module | Killed | Lived | Timed out | Score |
|---|---:|---:|---:|---:|
| `e2e_subject` | 4 | 1 | 0 | 80.0% |
| all | 4 | 1 | 0 | 80.0% |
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
DA:2,2
DA:6,1
DA:11,4
DA:16,0
LF:4
LH:3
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
