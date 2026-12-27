//// Runs the mutants of a project, records the results and compares them with
//// a baseline. See `metamon/mutation` for the commands.

import glance
import gleam/bit_array
import gleam/bool
import gleam/dict.{type Dict}
import gleam/dynamic/decode
import gleam/int
import gleam/io
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/order
import gleam/result
import gleam/set.{type Set}
import gleam/string
import metamon/internal/local_paths
import metamon/internal/mutant.{type Mutant}
import metamon/internal/process_state
import metamon/internal/schema
import metamon/internal/test_map.{type Deciding, type TestCase, type TestMap}
import simplifile

const results_path: String = "build/mutation/results.json"

const baseline_path: String = "doc/mutation/baseline.json"

const document_path: String = "doc/testing.md"

const start_marker: String = "<!-- mutation:start -->"

const end_marker: String = "<!-- mutation:end -->"

const work_root: String = "build/mutation/work"

/// Where `metamon_tests:map/0` writes the tests each line runs, in the copy.
const map_path: String = "build/mutation-tests.tsv"

const counts_path: String = "build/coverage/counts.tsv"

const lcov_path: String = "build/coverage/lcov.info"

/// Where `metamon_e2e:prepare/0` writes the compiled modules, the escript
/// and the counts of every run of the escript.
const e2e_path: String = "build/coverage/e2e"

/// The variable that gives an end-to-end suite the path of the escript.
const e2e_variable: String = "METAMON_COVERAGE_ESCRIPT"

const erlang_build: String = "build/dev/erlang"

/// A survivor is run this many more times before it counts, because property
/// tests draw a new seed on each run.
const retries: Int = 2

/// Emulator flags for each test run: a process that grows past 256 MiB,
/// counting its binaries, is killed. A mutant can make a test allocate without
/// end, and several such runs in parallel fill the memory of a CI runner
/// before the timeout ends them. A process that recurses without end grows
/// to about 13 times the limit before the kill, so a larger limit lets one
/// test run take several gigabytes.
const test_emulator_flags: String = "+hmax 33554432 +hmaxib true"

pub type Command {
  Run(workers: Int, exclude: List(String), files: List(String), shard: Shard)
  ListMutants(exclude: List(String), files: List(String), shard: Shard)
  Merge(paths: List(String))
  Gate
  Baseline
  DocCheck
  /// Measure the tests, and each end-to-end command in `e2e` too.
  Coverage(e2e: List(String))
}

/// The mutants a run covers, so that CI can split a long run over several
/// jobs.
pub type Shard {
  /// Every mutant of the chosen modules.
  Whole
  /// Part `index` of `count`, both counted from 1: every `count`-th mutant,
  /// starting at the `index`-th, so each part gets a share of every module.
  Part(index: Int, count: Int)
}

pub type MutationError {
  FailedToReadFile(path: String, reason: simplifile.FileError)
  FailedToWriteFile(path: String, reason: simplifile.FileError)
  FailedToCopyProject(path: String, reason: simplifile.FileError)
  FailedToParseModule(path: String)
  NotAResultsFile(path: String)
  CannotMerge(reason: MergeError)
  TimeoutCommandMissing
  ErlMissing
  CoverageNeedsNewerGleam(version: String)
  NoPackageName
  CoverageBuildFailed
  CoverageFailed(status: Int)
  E2ePrepareFailed(status: Int)
  UnmutatedTestsFailed(output: String)
  BaselineNeedsFullRun
}

pub type Status {
  Killed
  Lived
  TimedOut
  CompileError
}

pub type Row {
  Row(
    file: String,
    line: Int,
    column: Int,
    function: String,
    mutator: String,
    text: String,
    status: Status,
  )
}

pub type Results {
  Results(
    files: List(String),
    excluded: List(String),
    shard: Shard,
    rows: List(Row),
  )
}

pub type Summary {
  Summary(killed: Int, lived: Int, timed_out: Int, compile_error: Int)
}

pub const usage: String =
  "usage: gleam run -m metamon/mutation -- COMMAND

  run [--workers N] [--shard K/N] [--exclude FILE]... [FILE]...
      Mutate the given modules, or every module under src/, and write
      build/mutation/results.json. Each mutant runs the tests that reach its
      line, then, if it lives, every other test that could notice it. With --shard K/N, run only
      part K of N.
  list [--shard K/N] [--exclude FILE]... [FILE]...
      Print the mutants without running them.
  merge FILE...
      Join the results files of every part of a sharded run into
      build/mutation/results.json.
  gate
      Fail when a mutant lives that doc/mutation/baseline.json does not list.
  baseline
      Record build/mutation/results.json as the baseline and rewrite the table
      between <!-- mutation:start --> and <!-- mutation:end --> in
      doc/testing.md.
  doc-check
      Fail when the table in doc/testing.md does not match the baseline.
  coverage [--e2e COMMAND]...
      Run the tests with every module under src/ measured and write the
      lines they reach to build/coverage/lcov.info. Each --e2e COMMAND runs
      in sh with METAMON_COVERAGE_ESCRIPT set to an escript that runs the
      program with its lines counted, and its lines are added to those of
      the tests."

/// Reads the command line. `Error(Nil)` means the usage should be printed.
pub fn parse_arguments(arguments: List(String)) -> Result(Command, Nil) {
  case arguments {
    ["run", ..rest] -> {
      use options <- result.map(parse_options(rest, default_options(4)))
      Run(
        workers: options.workers,
        exclude: options.exclude,
        files: options.files,
        shard: options.shard,
      )
    }
    ["list", ..rest] -> {
      use options <- result.map(parse_options(rest, default_options(1)))
      ListMutants(
        exclude: options.exclude,
        files: options.files,
        shard: options.shard,
      )
    }
    ["merge", first, ..rest] -> Ok(Merge(paths: [first, ..rest]))
    ["gate"] -> Ok(Gate)
    ["baseline"] -> Ok(Baseline)
    ["doc-check"] -> Ok(DocCheck)
    ["coverage", ..rest] -> parse_e2e(rest, [])
    _ -> Error(Nil)
  }
}

fn parse_e2e(
  arguments: List(String),
  commands: List(String),
) -> Result(Command, Nil) {
  case arguments {
    [] -> Ok(Coverage(e2e: list.reverse(commands)))
    ["--e2e", "--" <> _, ..] -> Error(Nil)
    ["--e2e", command, ..rest] -> parse_e2e(rest, [command, ..commands])
    _ -> Error(Nil)
  }
}

type Options {
  Options(
    workers: Int,
    exclude: List(String),
    files: List(String),
    shard: Shard,
  )
}

fn default_options(workers: Int) -> Options {
  Options(workers:, exclude: [], files: [], shard: Whole)
}

fn parse_options(
  arguments: List(String),
  options: Options,
) -> Result(Options, Nil) {
  case arguments {
    [] ->
      Ok(
        Options(
          ..options,
          exclude: list.reverse(options.exclude),
          files: list.reverse(options.files),
        ),
      )
    ["--workers", count, ..rest] ->
      case int.parse(count) {
        Ok(count) if count > 0 ->
          parse_options(rest, Options(..options, workers: count))
        _ -> Error(Nil)
      }
    ["--shard", part, ..rest] -> {
      use shard <- result.try(parse_shard(part))
      parse_options(rest, Options(..options, shard:))
    }
    ["--exclude", file, ..rest] ->
      parse_options(
        rest,
        Options(..options, exclude: [file, ..options.exclude]),
      )
    ["--" <> _, ..] -> Error(Nil)
    [file, ..rest] ->
      parse_options(rest, Options(..options, files: [file, ..options.files]))
  }
}

/// Reads `K/N` with 1 <= K <= N.
fn parse_shard(text: String) -> Result(Shard, Nil) {
  use #(index, count) <- result.try(string.split_once(text, "/"))
  use index <- result.try(int.parse(index))
  use count <- result.try(int.parse(count))
  case 1 <= index && index <= count {
    True -> Ok(Part(index:, count:))
    False -> Error(Nil)
  }
}

fn shard_to_string(shard: Shard) -> String {
  case shard {
    Whole -> "whole"
    Part(index:, count:) -> int.to_string(index) <> "/" <> int.to_string(count)
  }
}

/// Runs `command` and returns the exit code.
pub fn execute(command: Command) -> Result(Int, MutationError) {
  case command {
    Run(workers:, exclude:, files:, shard:) ->
      run(workers, exclude, files, shard)
    ListMutants(exclude:, files:, shard:) -> list_mutants(exclude, files, shard)
    Merge(paths:) -> merge(paths)
    Gate -> gate()
    Baseline -> record_baseline()
    DocCheck -> doc_check()
    Coverage(e2e:) -> coverage(e2e)
  }
}

pub fn describe(error: MutationError) -> String {
  case error {
    FailedToReadFile(path:, reason:) ->
      "cannot read " <> path <> ": " <> simplifile.describe_error(reason)
    FailedToWriteFile(path:, reason:) ->
      "cannot write " <> path <> ": " <> simplifile.describe_error(reason)
    FailedToCopyProject(path:, reason:) ->
      "cannot copy " <> path <> ": " <> simplifile.describe_error(reason)
    FailedToParseModule(path:) -> path <> ": glance cannot parse this module"
    NotAResultsFile(path:) -> path <> ": not a mutation results file"
    CannotMerge(reason:) ->
      "cannot merge the results: " <> describe_merge_error(reason)
    TimeoutCommandMissing ->
      "neither timeout nor gtimeout is on PATH (install GNU coreutils)"
    ErlMissing -> "erl is not on PATH: coverage runs on the Erlang target"
    CoverageNeedsNewerGleam(version:) ->
      "coverage needs Gleam 1.19 or later, the first to keep the line numbers of the Gleam source in the BEAM files; gleam --version printed: "
      <> version
    NoPackageName -> "gleam.toml has no name line"
    CoverageBuildFailed ->
      "gleam build --target erlang failed, so there was nothing to measure"
    CoverageFailed(status:) ->
      "measuring the coverage failed (erl exited with "
      <> int.to_string(status)
      <> "); build/coverage/lcov.info was left as it was"
    E2ePrepareFailed(status:) ->
      "compiling the modules for --e2e failed (erl exited with "
      <> int.to_string(status)
      <> "); build/coverage/lcov.info was left as it was"
    UnmutatedTestsFailed(output:) ->
      "the tests fail before any mutation:\n" <> output
    BaselineNeedsFullRun ->
      "the baseline needs a run over every module: run without FILE arguments and --shard, or merge every part of a sharded run"
  }
}

fn describe_merge_error(error: MergeError) -> String {
  case error {
    NoResults -> "no results files"
    DifferentRuns -> "the files were made from different modules or exclusions"
    NotSharded -> "a results file is not from a sharded run"
    PartsMissingOrRepeated(count:) ->
      "every part from 1 to " <> int.to_string(count) <> " must appear once"
  }
}

// Choosing modules -----------------------------------------------------------

/// `path` as `files_in` spells it: without a `.`, a `..` or an empty part
/// between its `/`, and from `root`, the directory of the project, when it
/// is given from the root of the file system. One module given twice is
/// then one module, and the copies of the project hold it at the same
/// path. A path outside `root` stays as it is.
fn plain_path(path: String, root: String) -> String {
  let parts =
    string.split(path, "/")
    |> list.fold([], fn(parts, part) {
      case part, parts {
        ".", _ | "", _ -> parts
        "..", [above, ..rest] if above != ".." -> rest
        _, _ -> [part, ..parts]
      }
    })
    |> list.reverse
    |> string.join("/")
  case path {
    "/" <> _ ->
      case root != "" && string.starts_with("/" <> parts, root <> "/") {
        True -> string.drop_start("/" <> parts, string.length(root) + 1)
        False -> "/" <> parts
      }
    _ -> parts
  }
}

/// The modules to mutate, sorted: `files` when any are given, otherwise
/// every Gleam module in `all`, never one in `exclude`. `root` is the
/// directory of the project, or empty when it is not known.
pub fn select_modules(
  all all: List(String),
  exclude exclude: List(String),
  files files: List(String),
  root root: String,
) -> List(String) {
  let candidates = case files {
    [] -> list.filter(all, string.ends_with(_, ".gleam"))
    _ -> list.map(files, plain_path(_, root))
  }
  let exclude = list.map(exclude, plain_path(_, root))
  candidates
  |> list.filter(fn(file) { !list.contains(exclude, file) })
  |> list.unique
  |> list.sort(string.compare)
}

fn files_in(directory: String) -> Result(List(String), MutationError) {
  simplifile.get_files(directory)
  |> result.map_error(FailedToReadFile(directory, _))
}

fn read_file(path: String) -> Result(String, MutationError) {
  simplifile.read(path) |> result.map_error(FailedToReadFile(path, _))
}

fn read_directory(path: String) -> Result(List(String), MutationError) {
  simplifile.read_directory(path)
  |> result.map_error(FailedToReadFile(path, _))
}

fn chosen_files(
  exclude: List(String),
  files: List(String),
) -> Result(List(String), MutationError) {
  // Without the directory of the project a path from the root of the file
  // system stays as it is, and its module is then not found.
  let root = simplifile.current_directory() |> result.unwrap("")
  case files {
    [] -> files_in("src")
    _ -> Ok([])
  }
  |> result.map(select_modules(all: _, exclude:, files:, root:))
}

fn read_sources(
  files: List(String),
) -> Result(Dict(String, String), MutationError) {
  list.try_map(files, fn(file) {
    read_file(file) |> result.map(fn(source) { #(file, source) })
  })
  |> result.map(dict.from_list)
}

fn find_mutants(
  sources: Dict(String, String),
) -> Result(List(Mutant), MutationError) {
  dict.to_list(sources)
  |> list.sort(fn(left, right) { string.compare(left.0, right.0) })
  |> list.try_map(fn(pair) {
    mutant.find(file: pair.0, source: pair.1)
    |> result.replace_error(FailedToParseModule(pair.0))
  })
  |> result.map(list.flatten)
}

/// The chosen modules, their sources and the mutants of `shard` in them.
fn mutants_to_run(
  exclude: List(String),
  files: List(String),
  shard: Shard,
) -> Result(#(List(String), Dict(String, String), List(Mutant)), MutationError) {
  use files <- result.try(chosen_files(exclude, files))
  use sources <- result.try(read_sources(files))
  use mutants <- result.map(find_mutants(sources))
  #(files, sources, select_shard(mutants, shard))
}

fn list_mutants(
  exclude: List(String),
  files: List(String),
  shard: Shard,
) -> Result(Int, MutationError) {
  use #(_, _, mutants) <- result.map(mutants_to_run(exclude, files, shard))
  list.each(mutants, fn(mutant) {
    io.println(
      mutant.file
      <> ":"
      <> int.to_string(mutant.line)
      <> " "
      <> mutant.function
      <> " "
      <> mutant.mutator
      <> " | "
      <> mutant.text,
    )
  })
  0
}

// Running mutants ------------------------------------------------------------

fn run(
  workers: Int,
  exclude: List(String),
  files: List(String),
  shard: Shard,
) -> Result(Int, MutationError) {
  use ran <- result.try(run_all(
    workers,
    exclude,
    files,
    shard,
    Resident,
    Forgotten,
  ))
  let rows = list.map(ran.decisions, fn(decision) { decision.row })
  use _ <- result.map(
    write_results(Results(files: ran.files, excluded: exclude, shard:, rows:)),
  )
  case ran.dots {
    True -> list.each(survivor_lines(rows), io.println)
    False -> Nil
  }
  list.map(ran.decisions, fn(decision) { decision.evidence })
  |> evidence_line
  |> io.println
  io.println(summary_line(rows))
  0
}

/// One mutant of a run: its row, which tests gave it its status and, for
/// `run_traced`, every run of tests that led there, in order. With `Both`,
/// `compared` holds the same runs done the resident way, and is empty for a
/// mutant that is compiled alone.
pub type Decision {
  Decision(
    row: Row,
    evidence: Evidence,
    runs: List(TestRun),
    compared: List(TestRun),
  )
}

/// One run of tests for a mutant, short of the whole suite: the tests as
/// `metamon_tests:run/0` takes them, its exit status, the test that stopped
/// it or an empty string, and which runtime ran them.
pub type TestRun {
  TestRun(tests: List(String), status: Int, stopped: String, place: Place)
}

/// Whether a run keeps its runs of tests. They take memory for every mutant,
/// and only a comparison of the two ways reads them.
pub type Runs {
  Noted
  Forgotten
}

/// The runtime that ran the tests of one run.
pub type Place {
  /// The resident runtime of the copy, which gave the answer.
  Kept
  /// The resident runtime for this many tests, which all passed there, then
  /// a fresh one for the others, the first of which is open.
  KeptThenFresh(passed: Int)
  /// A fresh runtime for them all.
  FreshOnly
}

/// The chosen modules of a run, whether its progress was drawn as dots, and
/// its mutants, sorted as the results file has them.
type Outcome {
  Outcome(files: List(String), dots: Bool, decisions: List(Decision))
}

/// Where the tests of a built-in mutant run.
pub type Way {
  /// In the resident runtime of the copy where they can, as `run` has it.
  Resident
  /// In a fresh runtime for every run of tests.
  Fresh
  /// Both ways, one after the other. The fresh run decides, and
  /// `Decision.compared` holds the same run done the resident way. For the
  /// test that the two ways give the same answers.
  Both
}

/// Runs the mutants as `run` does, with their tests run the given `way`, and
/// returns what decided each, without writing the results.
pub fn run_traced(
  workers workers: Int,
  exclude exclude: List(String),
  files files: List(String),
  shard shard: Shard,
  way way: Way,
) -> Result(List(Decision), MutationError) {
  run_all(workers, exclude, files, shard, way, Noted)
  |> result.map(fn(ran) { ran.decisions })
}

fn run_all(
  workers: Int,
  exclude: List(String),
  files: List(String),
  shard: Shard,
  way: Way,
  traced: Runs,
) -> Result(Outcome, MutationError) {
  use #(files, sources, mutants) <- result.try(mutants_to_run(
    exclude,
    files,
    shard,
  ))
  use timeout_command <- result.try(find_timeout())
  io.println(
    int.to_string(list.length(mutants))
    <> " mutants in "
    <> int.to_string(list.length(files))
    <> " modules"
    <> case shard {
      Whole -> ""
      Part(..) -> ", part " <> shard_to_string(shard)
    },
  )
  // Copies left behind by an interrupted run.
  use _ <- result.try(delete_if_present(work_root))
  use projects <- result.try(copy_projects(workers))
  let numbered = numbered(mutants)
  use #(built, clean) <- result.try(prepare(
    projects,
    numbered,
    sources,
    timeout_command,
  ))
  io.println(built_line(set.size(built), list.length(mutants)))
  let timeout = mutant_timeout(clean)
  let mapping = case mutants {
    [] -> None
    _ -> map_tests(projects, timeout_command, timeout)
  }
  let runner =
    Runner(
      timeout_command:,
      timeout:,
      mapping:,
      built:,
      dots: progress_start(),
      way:,
      traced:,
    )
  let ran = run_mutants(projects, numbered, sources, runner)
  // The row of marks is closed before anything else is printed, an error
  // included.
  case runner.dots {
    True -> progress_end()
    False -> Nil
  }
  use decisions <- result.try(ran)
  use _ <- result.map(delete_if_present(work_root))
  Outcome(files:, dots: runner.dots, decisions:)
}

/// Runs `mutants` in `projects` and returns what decided each, sorted as
/// the results file has them. Every copy runs in a process of its own and
/// takes the next mutant that no copy has taken. First come the mutants
/// built into the copies, which need no compiling. For the others every copy
/// then gets the sources without the built-in mutants and loses the added
/// Erlang module, and each of them is compiled alone.
fn run_mutants(
  projects: List(String),
  mutants: List(#(Int, Mutant)),
  sources: Dict(String, String),
  runner: Runner,
) -> Result(List(Decision), MutationError) {
  let #(together, alone) =
    list.partition(mutants, fn(pair) { set.contains(runner.built, pair.0) })
  use first <- result.try(
    parallel_queue(projects, together, fn(project, pair) {
      Ok(run_built_in(project, pair.0, pair.1, runner))
    }),
  )
  use _ <- result.try(case set.is_empty(runner.built), alone {
    True, _ | _, [] -> Ok(Nil)
    False, _ ->
      list.try_each(projects, write_sources(_, sources))
      |> result.try(fn(_) { remove_schema_module(projects) })
  })
  use second <- result.map(
    parallel_queue(projects, alone, fn(project, pair) {
      run_mutant(project, pair.1, sources, runner)
    }),
  )
  list.append(first, second)
  |> list.sort(fn(left, right) { compare_rows(left.row, right.row) })
}

/// What every mutant of a run shares: the timeout command, the seconds the
/// whole suite may take with a mutant, the tests each line runs, the numbers of the mutants built into the
/// copies, whether the progress is drawn as dots, where the tests of a
/// built-in mutant run, and whether every run of tests is kept for
/// `Decision`. A run of many mutants would fill the memory with them.
type Runner {
  Runner(
    timeout_command: String,
    timeout: Int,
    mapping: Option(Mapping),
    built: Set(Int),
    dots: Bool,
    way: Way,
    traced: Runs,
  )
}

/// The tests that reach each line, those of them that are open, and how to
/// run some of them in a copy.
type Mapping {
  Mapping(
    erl: String,
    package: String,
    paths: List(String),
    map: TestMap,
    open: Set(TestCase),
  )
}

/// Which tests gave a mutant its status.
pub type Evidence {
  /// Those that reach it, or the compiler.
  ByCovering
  /// Every test that could notice it.
  ByDeciding
  /// One that never ends with it.
  ByEndless
  BySuite
}

/// The line that counts the mutants by the tests that decided them.
pub fn evidence_line(evidence: List(Evidence)) -> String {
  let count = fn(kind) {
    int.to_string(list.count(evidence, fn(one) { one == kind }))
  }
  "decided "
  <> count(ByCovering)
  <> " by the tests that reach the mutant, "
  <> count(ByDeciding)
  <> " by every test that could notice it, "
  <> count(ByEndless)
  <> " by a test that never ends and "
  <> count(BySuite)
  <> " by the whole suite"
}

/// What the tests that reach a mutant say about it.
type Covered {
  Decided(Status)
  /// They all passed.
  Passed
  /// This one ran past its time.
  Slow(TestCase)
  /// This one did a hundred times the work it does alone and did not end,
  /// or computed for as long as a test may.
  Endless(TestCase)
  /// Only the whole suite can tell.
  Undecided
}

type MapFailure {
  NoErl
  NoPackage
  NotReadable(path: String)
  MappingFailed(output: String)
}

/// Runs each test alone in the first copy with its lines measured, so that a
/// mutant runs only the tests that reach it. When the tests cannot be
/// mapped, it says why and every mutant runs the whole suite.
fn map_tests(
  projects: List(String),
  timeout_command: String,
  timeout: Int,
) -> Option(Mapping) {
  use first <- option.then(list.first(projects) |> option.from_result)
  let started = monotonic_milliseconds()
  let mapped = {
    use #(mapping, arguments) <- result.try(prepare_map(first))
    let shares = list.length(projects)
    use texts <- result.map(
      list.index_map(projects, fn(project, share) { #(project, share) })
      |> parallel_map(fn(pair) {
        map_share(
          pair.0,
          pair.1,
          shares,
          #(mapping, arguments),
          timeout_command,
          timeout,
        )
      })
      |> result.all,
    )
    let map = test_map.parse(string.concat(texts))
    Mapping(..mapping, map:, open: set.from_list(test_map.open_tests(map)))
  }
  case mapped {
    Ok(mapping) -> {
      io.println(mapped_line(
        dict.size(mapping.map.tests),
        started,
        monotonic_milliseconds(),
      ))
      case check_narrow(first, mapping, timeout_command, timeout) {
        Ok(Nil) -> Some(mapping)
        Error(reason) -> {
          io.println(
            "every survivor runs the whole suite: "
            <> describe_not_narrow(reason),
          )
          Some(Mapping(..mapping, map: test_map.without_deciding(mapping.map)))
        }
      }
    }
    Error(failure) -> {
      io.println("every mutant runs the whole suite: " <> describe_map(failure))
      None
    }
  }
}

/// Why a survivor needs the whole suite.
type NotNarrow {
  InexactLines
  TestNotMapped
  OtherMain(path: String)
  OpenTestsFail
}

fn describe_not_narrow(reason: NotNarrow) -> String {
  case reason {
    InexactLines -> "the lines are exact only with Gleam 1.19 or later"
    TestNotMapped -> "a test failed alone or is an eunit generator"
    OtherMain(path:) -> path <> " does more than call gleeunit.main"
    OpenTestsFail ->
      "the tests that do more than compute fail without the others"
  }
}

/// Whether the tests can be told apart well enough that a survivor does not
/// need the whole suite, or why not.
fn check_narrow(
  project: String,
  mapping: Mapping,
  timeout_command: String,
  timeout: Int,
) -> Result(Nil, NotNarrow) {
  use _ <- result.try(
    check_gleam_version(gleam_version()) |> result.replace_error(InexactLines),
  )
  use _ <- result.try(case mapping.map.complete {
    True -> Ok(Nil)
    False -> Error(TestNotMapped)
  })
  let main = "test/" <> mapping.package <> "_test.gleam"
  use _ <- result.try(
    case simplifile.read(project <> "/" <> main) |> result.map(plain_main) {
      Ok(True) -> Ok(Nil)
      _ -> Error(OtherMain(main))
    },
  )
  let open = test_map.open_tests(mapping.map)
  case run_tests(project, mapping, open, #(timeout_command, timeout), []) {
    Ok(#(0, _)) -> Ok(Nil)
    _ -> Error(OpenTestsFail)
  }
}

/// Whether the `main` function of a test module only calls `gleeunit.main`,
/// so that the whole suite is the tests of the test modules and nothing else.
pub fn plain_main(source: String) -> Bool {
  case glance.module(source) {
    Error(_) -> False
    Ok(parsed) ->
      list.any(parsed.functions, fn(definition) {
        case definition.definition {
          glance.Function(
            name: "main",
            body: [
              glance.Expression(glance.Call(
                function: glance.FieldAccess(
                  container: glance.Variable(name: "gleeunit", ..),
                  label: "main",
                  ..,
                ),
                arguments: [],
                ..,
              )),
            ],
            ..,
          ) -> True
          _ -> False
        }
      })
  }
}

/// The line that lists the survivors after the marks, one per survivor.
pub fn survivor_lines(rows: List(Row)) -> List(String) {
  rows
  |> list.filter(fn(row) { row.status == Lived })
  |> list.map(row_line)
}

/// The line that reports the map: how many tests it holds and how many
/// whole seconds making it took, from `started` to `finished` in
/// milliseconds.
pub fn mapped_line(tests: Int, started: Int, finished: Int) -> String {
  let milliseconds = finished - started
  "mapped "
  <> int.to_string(tests)
  <> " tests to the lines they reach in "
  <> int.to_string(milliseconds / 1000)
  <> "s"
}

fn describe_map(failure: MapFailure) -> String {
  case failure {
    NoErl -> "erl is not on PATH"
    NoPackage -> "gleam.toml has no name"
    NotReadable(path:) -> "cannot read " <> path
    MappingFailed(output:) -> "mapping the tests failed\n" <> output
  }
}

/// The name the table gives the module in the file `path`: the path without
/// the `src/` it starts with and the `.gleam` it ends with.
fn shown_name(path: String) -> String {
  let path = case path {
    "src/" <> rest -> rest
    _ -> path
  }
  case string.ends_with(path, ".gleam") {
    True -> string.drop_end(path, 6)
    False -> path
  }
}

/// `path`, which is inside `directory`, relative to `directory`.
pub fn relative_to(path: String, directory: String) -> String {
  string.drop_start(path, string.length(directory) + 1)
}

/// Seconds a share of the map may take: ten times the whole suite, since
/// counted code runs slower and each test runs in a process of its own.
pub fn map_timeout(suite_seconds: Int) -> Int {
  suite_seconds * 10
}

/// What the exit status of `metamon_tests:map/0` says: `Ok(False)` when
/// every test passed alone, `Ok(True)` when one failed alone and was left
/// out of the map, and `Error(Nil)` when the map was not written.
pub fn map_status(status: Int) -> Result(Bool, Nil) {
  case status {
    0 -> Ok(False)
    10 -> Ok(True)
    _ -> Error(Nil)
  }
}

/// The mapping without its map yet, and the arguments of
/// `metamon_tests:map/0` after the share: the modules to measure, `--` and
/// the test modules.
fn prepare_map(
  project: String,
) -> Result(#(Mapping, List(String)), MapFailure) {
  use erl <- result.try(find_executable("erl") |> result.replace_error(NoErl))
  let files = fn(directory) {
    simplifile.get_files(project <> "/" <> directory)
    |> result.replace_error(NotReadable(directory))
    |> result.map(list.map(_, relative_to(_, project)))
  }
  use manifest <- result.try(
    simplifile.read(project <> "/gleam.toml")
    |> result.replace_error(NotReadable("gleam.toml")),
  )
  use package <- result.try(
    package_name(manifest) |> result.replace_error(NoPackage),
  )
  use sources <- result.try(files("src"))
  use tests <- result.try(files("test"))
  use packages <- result.try(
    simplifile.read_directory(project <> "/" <> erlang_build)
    |> result.replace_error(NotReadable(erlang_build)),
  )
  let measured =
    list.filter(sources, string.ends_with(_, ".gleam"))
    |> list.map(module_name(_, in: "src/"))
  Ok(#(
    Mapping(
      erl:,
      package:,
      paths: code_paths(packages),
      map: test_map.parse(""),
      open: set.new(),
    ),
    list.append(measured, ["--", ..list.filter_map(tests, test_module)]),
  ))
}

/// The directories of the BEAM files of `packages`, relative to a project.
fn code_paths(packages: List(String)) -> List(String) {
  list.sort(packages, string.compare)
  |> list.map(fn(package) { erlang_build <> "/" <> package <> "/ebin" })
}

/// Builds `project` and maps share `share` of `shares` of the tests in it.
fn map_share(
  project: String,
  share: Int,
  shares: Int,
  arguments: #(Mapping, List(String)),
  timeout_command: String,
  timeout: Int,
) -> Result(String, MapFailure) {
  let #(mapping, rest) = arguments
  use _ <- result.try(
    case gleam_in(project, "build", timeout_command, timeout, []) {
      Ok(#(0, _)) -> Ok(Nil)
      Ok(#(_, output)) -> Error(MappingFailed(output:))
      Error(Nil) -> Error(MappingFailed(output: "gleam is not on PATH"))
    },
  )
  let arguments =
    list.flatten([
      [mapping.erl, "-noshell", "-pa", ..mapping.paths],
      ["-eval", "metamon_tests:map().", "-extra", map_path, mapping.package],
      [int.to_string(share), int.to_string(shares), ..rest],
    ])
  use #(status, output) <- result.try(
    run_limited(timeout_command, map_timeout(timeout), arguments, project, [])
    |> result.replace_error(MappingFailed(
      output: timeout_command <> " not found",
    )),
  )
  use failed_alone <- result.try(
    map_status(status) |> result.replace_error(MappingFailed(output:)),
  )
  // A test that failed alone is left out of the map, so the mutants it
  // reaches run the other tests and then the whole suite.
  case failed_alone {
    True -> io.println(output)
    False -> Nil
  }
  simplifile.read(project <> "/" <> map_path)
  |> result.replace_error(NotReadable(map_path))
}

// Building the mutants in ----------------------------------------------------

/// The line that says how many mutants one build of a copy holds.
pub fn built_line(built: Int, mutants: Int) -> String {
  "compiled "
  <> int.to_string(built)
  <> " of "
  <> int.to_string(mutants)
  <> " mutants together, "
  <> int.to_string(mutants - built)
  <> " left to compile one at a time"
}

/// Builds as many mutants as possible into every copy and runs the tests
/// once with none of them active. Returns the numbers of the mutants built
/// in and the milliseconds the tests took. When the tests fail with the
/// mutants built in, the copies get their sources back, lose the added
/// Erlang module and no mutant is built in. Their `build` directories keep
/// what the compiler wrote, which the next `gleam build` replaces.
fn prepare(
  projects: List(String),
  mutants: List(#(Int, Mutant)),
  sources: Dict(String, String),
  timeout_command: String,
) -> Result(#(Set(Int), Int), MutationError) {
  use built <- result.try(build_in(projects, mutants, sources, timeout_command))
  let measured = measure_unmutated(projects, timeout_command)
  case measured, set.is_empty(built) {
    Ok(clean), _ -> Ok(#(built, clean))
    Error(error), True -> Error(error)
    Error(_), False -> {
      use _ <- result.try(list.try_each(projects, write_sources(_, sources)))
      use _ <- result.try(remove_schema_module(projects))
      use clean <- result.map(measure_unmutated(projects, timeout_command))
      #(set.new(), clean)
    }
  }
}

/// `mutants`, each with its number. The numbers start at 1, as 0 stands for
/// no mutant.
pub fn numbered(mutants: List(a)) -> List(#(Int, a)) {
  list.index_map(mutants, fn(mutant, index) { #(index + 1, mutant) })
}

/// Finds the mutants that compile together in the first copy, then writes
/// the modules that hold them into the other copies and compiles those at
/// the same time. Returns the numbers of the mutants built in. When a copy
/// does not compile, every copy gets its sources back and no mutant is built
/// in.
fn build_in(
  projects: List(String),
  mutants: List(#(Int, Mutant)),
  sources: Dict(String, String),
  timeout_command: String,
) -> Result(Set(Int), MutationError) {
  case projects, mutants {
    [first, ..rest], [_, ..] -> {
      use taken <- result.try(has_schema_module(first))
      use <- bool.guard(taken, Ok(set.new()))
      use built <- result.try(build_in_copies(
        first,
        rest,
        mutants,
        sources,
        timeout_command,
      ))
      case set.is_empty(built) {
        True -> remove_schema_module(projects) |> result.replace(built)
        False -> Ok(built)
      }
    }
    _, _ -> Ok(set.new())
  }
}

fn build_in_copies(
  first: String,
  rest: List(String),
  mutants: List(#(Int, Mutant)),
  sources: Dict(String, String),
  timeout_command: String,
) -> Result(Set(Int), MutationError) {
  let projects = [first, ..rest]
  use _ <- result.try(
    list.try_each(projects, fn(project) {
      write_file(project <> "/" <> schema.ffi_path, schema.ffi_source)
    }),
  )
  use plan <- result.try(compile_together(
    first,
    mutants,
    sources,
    timeout_command,
  ))
  use <- bool.guard(set.is_empty(plan.built), Ok(plan.built))
  use compiled <- result.try(compile_copies(rest, plan.sources, timeout_command))
  case compiled {
    Ok(Nil) -> Ok(plan.built)
    Error(Nil) ->
      list.try_each(projects, write_sources(_, sources))
      |> result.replace(set.new())
  }
}

/// Whether the project has an Erlang module with the name of the one that
/// `run` adds. Erlang modules share one namespace, so the mutants of such a
/// project are compiled one at a time.
fn has_schema_module(project: String) -> Result(Bool, MutationError) {
  list.try_map(["src", "test"], fn(directory) {
    case simplifile.get_files(project <> "/" <> directory) {
      Ok(files) -> Ok(files)
      Error(simplifile.Enoent) -> Ok([])
      Error(reason) -> Error(FailedToReadFile(directory, reason))
    }
  })
  |> result.map(fn(files) { names_schema_module(list.flatten(files)) })
}

/// Whether one of `files` is the Erlang module that `run` adds.
pub fn names_schema_module(files: List(String)) -> Bool {
  let name = filepath_base(schema.ffi_path)
  list.any(files, fn(file) { filepath_base(file) == name })
}

/// The part of `path` after its last `/`.
fn filepath_base(path: String) -> String {
  string.split(path, "/") |> list.last |> result.unwrap(path)
}

/// Takes the added Erlang module out of every copy, for a run that compiles
/// every mutant alone.
fn remove_schema_module(projects: List(String)) -> Result(Nil, MutationError) {
  list.try_each(projects, fn(project) {
    delete_if_present(project <> "/" <> schema.ffi_path)
  })
}

/// Writes `sources` into each of `projects` and compiles them at the same
/// time. The inner error says that one of them did not compile.
fn compile_copies(
  projects: List(String),
  sources: Dict(String, String),
  timeout_command: String,
) -> Result(Result(Nil, Nil), MutationError) {
  parallel_map(projects, fn(project) {
    use _ <- result.map(write_sources(project, sources))
    case gleam_in(project, "build", timeout_command, schema_timeout, []) {
      Ok(#(0, _)) -> Ok(Nil)
      _ -> Error(Nil)
    }
  })
  |> result.all
  |> result.map(fn(copies) { result.all(copies) |> result.replace(Nil) })
}

/// Seconds a copy may take to compile with the mutants built in, as long as
/// the run of the tests without a mutant may take.
const schema_timeout: Int = 900

/// How often the first copy is compiled again without the mutants that the
/// compiler named, before every mutant is compiled alone.
const schema_rounds: Int = 8

/// Compiles `project` with `candidates` built in and returns the plan that
/// compiled. `schema.settle` leaves out the mutants the compiler names. When
/// no mutant is built in, the sources are as they were.
fn compile_together(
  project: String,
  candidates: List(#(Int, Mutant)),
  sources: Dict(String, String),
  timeout_command: String,
) -> Result(schema.Plan, MutationError) {
  use plan <- result.try(
    schema.settle(candidates, sources, schema_rounds, fn(plan) {
      use _ <- result.map(write_sources(project, plan.sources))
      case gleam_in(project, "build", timeout_command, schema_timeout, []) {
        Ok(#(0, _)) -> schema.Compiled
        Ok(#(124, _)) | Ok(#(137, _)) | Error(Nil) -> schema.Stopped
        Ok(#(_, output)) -> schema.Rejected(output)
      }
    }),
  )
  case set.is_empty(plan.built) {
    True -> write_sources(project, sources) |> result.replace(plan)
    False -> Ok(plan)
  }
}

/// Writes each module of `sources`, by its path in the project, into the
/// copy `project`.
fn write_sources(
  project: String,
  sources: Dict(String, String),
) -> Result(Nil, MutationError) {
  dict.to_list(sources)
  |> list.try_each(fn(pair) { write_file(project <> "/" <> pair.0, pair.1) })
}

/// Runs the tests once without a mutation and returns how many milliseconds
/// they took.
fn measure_unmutated(
  projects: List(String),
  timeout_command: String,
) -> Result(Int, MutationError) {
  case projects {
    [] -> Ok(0)
    [first, ..] -> {
      let started = monotonic_milliseconds()
      let #(status, output) = test_in(first, timeout_command, 900, [])
      let elapsed = monotonic_milliseconds() - started
      case status {
        Lived -> Ok(elapsed)
        Killed | TimedOut | CompileError -> Error(UnmutatedTestsFailed(output:))
      }
    }
  }
}

/// The mutants `shard` covers.
pub fn select_shard(mutants: List(a), shard: Shard) -> List(a) {
  case shard {
    Whole -> mutants
    Part(index:, count:) -> share(mutants, of: count, for: index - 1)
  }
}

/// The items worker `worker` of `workers` runs: every `workers`-th item,
/// starting at `worker`.
fn share(items: List(a), of workers: Int, for worker: Int) -> List(a) {
  items
  |> list.index_map(fn(item, index) { #(index, item) })
  |> list.filter(fn(entry) { entry.0 % workers == worker })
  |> list.map(fn(entry) { entry.1 })
}

/// Seconds a mutant may run: four times the clean run, at least a minute.
pub fn mutant_timeout(clean_run_milliseconds: Int) -> Int {
  int.max(60, clean_run_milliseconds * 4 / 1000)
}

fn delete_if_present(path: String) -> Result(Nil, MutationError) {
  case simplifile.delete(path) {
    Ok(Nil) | Error(simplifile.Enoent) -> Ok(Nil)
    Error(reason) -> Error(FailedToWriteFile(path, reason))
  }
}

fn find_timeout() -> Result(String, MutationError) {
  ["timeout", "gtimeout"]
  |> list.find(fn(name) { find_executable(name) |> result.is_ok })
  |> result.replace_error(TimeoutCommandMissing)
}

/// Makes one copy of the project for each worker and returns their paths.
fn copy_projects(workers: Int) -> Result(List(String), MutationError) {
  list.repeat(work_root <> "/w", workers)
  |> list.index_map(fn(prefix, index) { prefix <> int.to_string(index) })
  |> list.try_map(fn(project) {
    copy_project(project) |> result.replace(project)
  })
}

/// Copies the project into `destination`, with the compiled dependencies so
/// that each copy only recompiles the mutated module.
fn copy_project(destination: String) -> Result(Nil, MutationError) {
  use _ <- result.try(
    simplifile.create_directory_all(destination <> "/build")
    |> result.map_error(FailedToCopyProject(destination, _)),
  )
  use entries <- result.try(read_directory("."))
  copied_entries(entries)
  |> list.map(fn(entry) { #(entry, destination <> "/" <> entry) })
  |> list.append([
    #("build/packages", destination <> "/build/packages"),
    #("build/dev", destination <> "/build/dev"),
  ])
  |> list.try_each(fn(pair) { copy_entry(pair.0, pair.1) })
  |> result.try(fn(_) { keep_path_dependencies(destination) })
}

/// A dependency given by a path relative to the project is somewhere else
/// seen from a copy, so the copy's `gleam.toml` and `manifest.toml` get the
/// path from the root of the file system.
fn keep_path_dependencies(destination: String) -> Result(Nil, MutationError) {
  use root <- result.try(
    simplifile.current_directory()
    |> result.map_error(FailedToCopyProject(".", _)),
  )
  list.try_each(["gleam.toml", "manifest.toml"], fn(name) {
    let path = destination <> "/" <> name
    case simplifile.read(path) {
      // A project that was never built has no manifest.
      Error(_) -> Ok(Nil)
      Ok(text) -> write_file(path, local_paths.absolute(text, root))
    }
  })
}

/// The top-level entries a copy of the project gets. The build directory is
/// copied separately, without the earlier mutation runs.
pub fn copied_entries(entries: List(String)) -> List(String) {
  list.filter(entries, fn(entry) {
    !list.contains(["build", ".git", "node_modules"], entry)
  })
}

fn copy_entry(source: String, target: String) -> Result(Nil, MutationError) {
  let copied = case simplifile.is_directory(source) {
    Ok(True) -> simplifile.copy_directory(source, target)
    Ok(False) -> simplifile.copy_file(source, target)
    Error(reason) -> Error(reason)
  }
  case copied {
    Ok(Nil) -> Ok(Nil)
    // build/dev is missing until the project has been built once.
    Error(simplifile.Enoent) -> Ok(Nil)
    Error(reason) -> Error(FailedToCopyProject(source, reason))
  }
}

fn run_mutant(
  project: String,
  mutant: Mutant,
  sources: Dict(String, String),
  runner: Runner,
) -> Result(Decision, MutationError) {
  let path = project <> "/" <> mutant.file
  let applied = {
    use original <- result.try(dict.get(sources, mutant.file))
    use mutated <- result.map(mutant.apply(source: original, mutant:))
    #(original, mutated)
  }
  // A copy whose module cannot be written or restored would run every later
  // mutant of this worker against the wrong source, so the run stops.
  use #(status, evidence, runs) <- result.map(case applied {
    Error(Nil) -> Ok(#(CompileError, ByCovering, #([], [])))
    Ok(#(original, mutated)) -> {
      use _ <- result.try(write_file(path, mutated))
      let decided = mutant_status(project, mutant, runner, None)
      use _ <- result.map(write_file(path, original))
      decided
    }
  })
  report(mutant, status, evidence, runs, runner)
}

/// Runs the tests of a mutant that is built into `project` under `number`.
/// The copy is compiled already, so only the number changes.
fn run_built_in(
  project: String,
  number: Int,
  mutant: Mutant,
  runner: Runner,
) -> Decision {
  let #(status, evidence, runs) =
    mutant_status(project, mutant, runner, Some(number))
  report(mutant, status, evidence, runs, runner)
}

/// Prints the progress of one mutant and makes its row.
fn report(
  mutant: Mutant,
  status: Status,
  evidence: Evidence,
  runs: #(List(TestRun), List(TestRun)),
  runner: Runner,
) -> Decision {
  let row =
    Row(
      file: mutant.file,
      line: mutant.line,
      column: mutant.column,
      function: mutant.function,
      mutator: mutant.mutator,
      text: mutant.text,
      status:,
    )
  case runner.dots {
    True -> progress_mark(status_mark(status), status_color(status))
    False -> io.println(row_line(row))
  }
  Decision(row:, evidence:, runs: runs.0, compared: runs.1)
}

/// The status of the mutant that `project` holds, with the runs of tests
/// that led to it and those runs done the resident way for `Both`: the
/// mutant written into its source when `active` is `None`, otherwise the
/// built-in one with that number, which each test run gets in its
/// environment.
fn mutant_status(
  project: String,
  mutant: Mutant,
  runner: Runner,
  active: Option(Int),
) -> #(Status, Evidence, #(List(TestRun), List(TestRun))) {
  let Runner(timeout_command:, timeout:, mapping:, ..) = runner
  let environment = case active {
    Some(number) -> [#(schema.variable, int.to_string(number))]
    None -> []
  }
  let whole = fn() {
    retry_while_lived(retries, fn(_) {
      test_in(project, timeout_command, timeout, environment).0
    })
  }
  case mapping {
    None -> #(whole(), BySuite, #([], []))
    Some(mapping) -> {
      let module = module_name(mutant.file, in: "src/")
      let covering = test_map.covering(mapping.map, module, mutant.line)
      let deciding =
        test_map.deciding(mapping.map, module, mutant.function_lines, covering)
      let limit = #(timeout_command, timeout)
      let #(status, evidence) =
        decide(
          covering,
          deciding,
          timeout:,
          started: monotonic_milliseconds(),
          actions: Actions(
            build: fn() {
              // Every copy was compiled with its built-in mutants.
              use <- bool.guard(option.is_some(active), Ok(Nil))
              case gleam_in(project, "build", timeout_command, timeout, []) {
                Ok(#(0, _)) -> Ok(Nil)
                Ok(#(124, _)) | Ok(#(137, _)) -> Error(TimedOut)
                _ -> Error(CompileError)
              }
            },
            run: run_noted(project, mapping, _, limit, #(
              active,
              runner.way,
              runner.traced,
            )),
            run_long: fn(test_case) {
              let #(argument, seconds) = test_map.endless_run(test_case)
              run_metamon_tests(
                project,
                mapping,
                [argument],
                #(timeout_command, seconds),
                environment,
              )
            },
            whole:,
            now: monotonic_milliseconds,
          ),
        )
      #(status, evidence, #(noted_runs(runs_key), noted_runs(compared_key)))
    }
  }
}

/// Runs `tests` for the mutant that `project` holds. `active` holds the
/// number of a built-in mutant, where its tests run and whether the run is
/// kept for `noted_runs`. Any other mutant gets a fresh runtime.
fn run_noted(
  project: String,
  mapping: Mapping,
  tests: List(TestCase),
  limit: #(String, Int),
  active: #(Option(Int), Way, Runs),
) -> Ran {
  let #(number, way, traced) = active
  let fresh = fn(environment) {
    let ran = run_tests(project, mapping, tests, limit, environment)
    note_run(runs_key, noted(traced, tests, ran, FreshOnly))
    ran
  }
  let resident = fn(number, key) {
    let #(ran, place) =
      run_built_in_tests(project, mapping, tests, limit, number)
    note_run(key, noted(traced, tests, ran, place))
    ran
  }
  let numbered = fn(number) { [#(schema.variable, int.to_string(number))] }
  case number, way {
    None, _ -> fresh([])
    Some(number), Fresh -> fresh(numbered(number))
    Some(number), Resident -> resident(number, runs_key)
    Some(number), Both -> {
      let ran = fresh(numbered(number))
      let _ = resident(number, compared_key)
      ran
    }
  }
}

/// The key of the runs of tests of the mutant that this process decides.
const runs_key: String = "metamon_mutation_runs"

/// The key of those runs done the resident way.
const compared_key: String = "metamon_mutation_compared"

/// One run of `tests` as `Decision` holds it, or nothing unless `traced`.
pub fn noted(
  traced: Runs,
  tests: List(TestCase),
  ran: Result(#(Int, String), Nil),
  place: Place,
) -> List(TestRun) {
  use <- bool.guard(traced == Forgotten, [])
  let #(status, output) = result.unwrap(ran, #(-1, ""))
  let stopped =
    failed_test(output, tests)
    |> option.map(fn(test_case) {
      test_case.module <> ":" <> test_case.function
    })
    |> option.unwrap("")
  [TestRun(tests: test_map.run_arguments(tests), status:, stopped:, place:)]
}

/// Keeps `runs` under `key` for `noted_runs`.
fn note_run(key: String, runs: List(TestRun)) -> Nil {
  case runs {
    [] -> Nil
    _ ->
      process_state.put(key, list.append(runs, process_state.read(key, or: [])))
  }
}

/// The runs that `note_run` kept in this process under `key`, in order,
/// which it forgets.
fn noted_runs(key: String) -> List(TestRun) {
  let runs = process_state.read(key, or: [])
  process_state.erase(key)
  list.reverse(runs)
}

/// The exit status and the output of `metamon_tests:run/0`.
type Ran =
  Result(#(Int, String), Nil)

/// What `decide` does with the copy that holds the mutant.
pub type Actions {
  Actions(
    /// Compiles the copy, or gives the status of a mutant that stops there.
    build: fn() -> Result(Nil, Status),
    /// Runs tests until one fails, takes too long or works without end.
    run: fn(List(TestCase)) -> Ran,
    /// Runs one test for as long as `test_map.endless_run` gives it.
    run_long: fn(TestCase) -> Ran,
    /// Runs the whole suite until it fails, or as often as a survivor does.
    whole: fn() -> Status,
    now: fn() -> Int,
  )
}

/// Runs the tests in `covering`, which reach the mutant, and when they let it
/// live those in `deciding`, which enter its function or are open. When those
/// cannot tell, the whole suite decides. The suite may take `timeout` seconds
/// with a mutant, and this mutant `started` at that reading of the clock.
///
/// A mutant with a test that never ends has timed out. The whole suite would
/// wait for that test until eunit stops it or until its own time is over, so
/// no run of the suite is needed to say so.
pub fn decide(
  covering: List(TestCase),
  deciding: Option(Deciding),
  timeout timeout: Int,
  started started: Int,
  actions actions: Actions,
) -> #(Status, Evidence) {
  case covering, deciding {
    [], None -> #(actions.whole(), BySuite)
    _, _ ->
      case actions.build() {
        Error(status) -> #(status, ByCovering)
        Ok(Nil) -> decide_built(covering, deciding, timeout, started, actions)
      }
  }
}

fn decide_built(
  covering: List(TestCase),
  deciding: Option(Deciding),
  timeout: Int,
  started: Int,
  actions: Actions,
) -> #(Status, Evidence) {
  let suite = fn() { #(actions.whole(), BySuite) }
  case run_confirmed(covering, deciding, actions), deciding {
    Decided(status), _ -> #(status, ByCovering)
    Endless(_), _ -> #(TimedOut, ByEndless)
    Passed, Some(deciding) ->
      case run_deciding(deciding, started, timeout, actions) {
        Some(TimedOut) -> #(TimedOut, ByEndless)
        Some(status) -> #(status, ByDeciding)
        None -> suite()
      }
    Slow(slow), Some(_) ->
      case never_ends(slow, actions) {
        True -> #(TimedOut, ByEndless)
        False -> suite()
      }
    Passed, None | Slow(_), None | Undecided, _ -> suite()
  }
}

/// Whether `slow`, which waited past its time among other tests, does not
/// end alone either in the time `test_map.endless_run` gives it. The run has
/// to name that test on its last line.
fn never_ends(slow: TestCase, actions: Actions) -> Bool {
  let #(argument, _) = test_map.endless_run(slow)
  case actions.run_long(slow) {
    Ok(#(11, output)) | Ok(#(12, output)) | Ok(#(13, output)) ->
      last_line(output) == Ok(argument)
    _ -> False
  }
}

/// Runs `tests` until one fails. An open test that fails is run again alone
/// in a fresh `erl`, so that a test that only fails after the others, or
/// because another copy of the project uses the same file, does not kill the
/// mutant; the mutant is killed when it fails both times. A test that is not
/// open fails alone too. So it is for a test that did a hundred times its
/// work without ending, or that still computed after a hundred times its
/// time: one that is not open does the same work in every run. A test that
/// waited past its time only says that the mutant is slower.
fn run_confirmed(
  tests: List(TestCase),
  deciding: Option(Deciding),
  actions: Actions,
) -> Covered {
  let failed_for = fn(output) {
    failed_test(output, tests) |> option.to_result(Nil)
  }
  let is_closed = fn(failed) {
    case deciding {
      Some(deciding) -> !list.contains(deciding.again, failed)
      None -> False
    }
  }
  // What the test that stopped the run with `status` says when it stops a
  // run alone as well.
  let confirmed = fn(status, output, covered) {
    case failed_for(output) {
      Error(Nil) -> Undecided
      Ok(failed) ->
        case is_closed(failed) {
          True -> covered(failed)
          False ->
            case stops_alone(failed, status, actions) {
              True -> covered(failed)
              False -> Undecided
            }
        }
    }
  }
  case actions.run(tests) {
    Ok(#(0, _)) -> Passed
    Ok(#(11, output)) ->
      failed_for(output) |> result.map(Slow) |> result.unwrap(Undecided)
    Ok(#(10, output)) -> confirmed(10, output, fn(_) { Decided(Killed) })
    Ok(#(12, output)) -> confirmed(12, output, Endless)
    Ok(#(13, output)) -> confirmed(13, output, Endless)
    _ -> Undecided
  }
}

/// Whether `failed`, which stopped a run with `status`, stops a run alone the
/// same way. A test that works without end can reach its reductions first in
/// one run and its time first in another.
fn stops_alone(failed: TestCase, status: Int, actions: Actions) -> Bool {
  case actions.run([failed]) {
    Ok(#(again, output)) ->
      failed_test(output, [failed]) == Some(failed)
      && case status, again {
        12, 13 | 13, 12 -> True
        _, _ -> status == again
      }
    Error(Nil) -> False
  }
}

/// Runs the tests that stand in for the whole suite, and for each retry the
/// open ones, since the result of the others cannot change. `None` when they
/// did not decide, or when they let the mutant live but its tests, which
/// `started`, took so long that the whole suite could run out of time. A test
/// that does not end says `TimedOut`.
fn run_deciding(
  deciding: Deciding,
  started: Int,
  timeout: Int,
  actions: Actions,
) -> Option(Status) {
  let run = fn(tests) {
    case run_confirmed(tests, Some(deciding), actions) {
      Passed -> Some(Lived)
      Decided(status) -> Some(status)
      Endless(_) -> Some(TimedOut)
      Slow(slow) ->
        case never_ends(slow, actions) {
          True -> Some(TimedOut)
          False -> None
        }
      Undecided -> None
    }
  }
  use status <- option.then(run(deciding.first))
  case status == Lived, fits_the_suite(actions.now() - started, timeout) {
    False, _ -> Some(status)
    True, False -> None
    True, True ->
      list.repeat(deciding.again, retries)
      |> list.fold(Some(status), fn(status, tests) {
        case status {
          Some(Lived) -> run(tests)
          _ -> status
        }
      })
  }
}

/// Whether the whole suite would end in time with a mutant whose tests took
/// `elapsed` milliseconds: without the mutant it takes a quarter of `timeout`
/// at most, so half of it is left for those tests.
pub fn fits_the_suite(elapsed: Int, timeout: Int) -> Bool {
  elapsed <= timeout * 1000 / 2
}

/// Runs `tests` with `metamon_tests:run/0`, for no longer than the whole
/// suite may take: `limit` holds the timeout command and those seconds.
fn run_tests(
  project: String,
  mapping: Mapping,
  tests: List(TestCase),
  limit: #(String, Int),
  environment: List(#(String, String)),
) -> Ran {
  case tests {
    [] -> Ok(#(0, ""))
    _ ->
      run_metamon_tests(
        project,
        mapping,
        test_map.run_arguments(tests),
        #(limit.0, int.min(test_map.run_timeout(tests), limit.1)),
        environment,
      )
  }
}

/// Runs `tests` for the built-in mutant `number` and says which runtime ran
/// them. `split_run` says how the resident runtime of `project` and a fresh
/// one share them.
fn run_built_in_tests(
  project: String,
  mapping: Mapping,
  tests: List(TestCase),
  limit: #(String, Int),
  number: Int,
) -> #(Ran, Place) {
  let active = [#(schema.variable, int.to_string(number))]
  split_run(
    tests,
    open: set.contains(mapping.open, _),
    seconds: int.min(test_map.run_timeout(tests), limit.1),
    kept: fn(tests, seconds) {
      resident_run(
        mapping.erl,
        list.flatten([
          ["-noinput", "-pa", ..mapping.paths],
          ["-eval", "metamon_tests:serve().", "-extra", mapping.package],
        ]),
        in: project,
        with: schema.with_number([#("ERL_ZFLAGS", test_flags())]),
        active: number,
        tests: test_map.run_arguments(tests),
        seconds:,
      )
    },
    fresh: fn(tests, seconds) {
      run_metamon_tests(
        project,
        mapping,
        test_map.run_arguments(tests),
        #(limit.0, seconds),
        active,
      )
    },
    now: monotonic_milliseconds,
  )
}

/// Runs `tests`, which may take `seconds` as a whole, and says which runtime
/// ran them. The tests run in order until one fails, and a test that is not
/// `open` leaves nothing behind for the tests after it. So those before the
/// first open test run in the `kept` runtime, and when they pass, the others
/// run in a `fresh` one for the seconds that are left at that reading of
/// `now`, in milliseconds. One runtime that runs them all has no more time
/// either, so a run that is too slow stays too slow. When the kept runtime
/// cannot answer for a fresh one, a fresh one runs them all.
pub fn split_run(
  tests: List(TestCase),
  open open: fn(TestCase) -> Bool,
  seconds seconds: Int,
  kept kept: fn(List(TestCase), Int) -> Result(#(Int, String), Nil),
  fresh fresh: fn(List(TestCase), Int) -> Result(#(Int, String), Nil),
  now now: fn() -> Int,
) -> #(Result(#(Int, String), Nil), Place) {
  let #(closed, others) =
    list.split_while(tests, fn(test_case) { !open(test_case) })
  use <- bool.lazy_guard(closed == [], fn() {
    #(fresh(tests, seconds), FreshOnly)
  })
  let started = now()
  case kept(closed, seconds), others {
    Error(Nil), _ -> #(fresh(tests, seconds), FreshOnly)
    Ok(#(0, _)), [_, ..] -> {
      // The limit is in whole seconds, and a part of one counts as one, so
      // that tests with time left still run.
      let left = seconds * 1000 - { now() - started }
      let ran = case left > 0 {
        True -> fresh(others, { left + 999 } / 1000)
        // What the timeout command gives, which takes 0 for no limit.
        False -> Ok(#(124, ""))
      }
      #(ran, KeptThenFresh(list.length(closed)))
    }
    Ok(stopped), _ -> #(Ok(stopped), Kept)
  }
}

/// Calls `metamon_tests:run/0` with the package and `arguments` in a fresh
/// `erl` in `project`, stopped by the timeout command after the seconds in
/// `limit`. `environment` is added to the variables of the run.
fn run_metamon_tests(
  project: String,
  mapping: Mapping,
  arguments: List(String),
  limit: #(String, Int),
  environment: List(#(String, String)),
) -> Result(#(Int, String), Nil) {
  let arguments =
    list.flatten([
      [mapping.erl, "-noshell", "-pa", ..mapping.paths],
      ["-eval", "metamon_tests:run().", "-extra", mapping.package, ..arguments],
    ])
  run_limited(limit.0, limit.1, arguments, project, [
    #("ERL_ZFLAGS", test_flags()),
    ..environment
  ])
}

/// The test `metamon_tests:run/0` names on the last line of its output when
/// one fails.
pub fn failed_test(output: String, tests: List(TestCase)) -> Option(TestCase) {
  {
    use line <- result.try(last_line(output))
    list.find(tests, fn(test_case) {
      test_map.run_arguments([test_case]) == [line]
    })
  }
  |> option.from_result
}

/// The last line of `output` that is not empty.
fn last_line(output: String) -> Result(String, Nil) {
  string.split(output, "\n")
  |> list.map(string.trim)
  |> list.filter(fn(line) { line != "" })
  |> list.last
}

fn row_line(row: Row) -> String {
  status_name(row.status)
  <> " "
  <> row.file
  <> ":"
  <> int.to_string(row.line)
  <> " "
  <> row.mutator
}

/// The character a mutant gets in the dots: a dot for a killed one, so the
/// mutants to look at stand out.
fn status_mark(status: Status) -> String {
  case status {
    Killed -> "."
    Lived -> "L"
    TimedOut -> "T"
    CompileError -> "x"
  }
}

/// The color of each mark: green for killed, bold red for lived and yellow
/// for timed out.
fn status_color(status: Status) -> String {
  case status {
    Killed -> "32"
    Lived -> "1;31"
    TimedOut -> "33"
    CompileError -> ""
  }
}

/// Runs `attempt` (with the attempt number, from 0) until a mutant does not
/// live, at most `retries` more times.
pub fn retry_while_lived(retries: Int, attempt: fn(Int) -> Status) -> Status {
  retry_from(0, retries, attempt)
}

fn retry_from(number: Int, retries: Int, attempt: fn(Int) -> Status) -> Status {
  case attempt(number) {
    Lived if number < retries -> retry_from(number + 1, retries, attempt)
    status -> status
  }
}

/// Compiles the project, then runs its tests with `test_emulator_flags`. The
/// compile comes first because the flags would also reach the Erlang compiler,
/// which needs more than the limit for a large module; the test run then finds
/// everything compiled.
fn test_in(
  project: String,
  timeout_command: String,
  timeout: Int,
  environment: List(#(String, String)),
) -> #(Status, String) {
  case gleam_in(project, "build", timeout_command, timeout, []) {
    Ok(#(0, _)) ->
      case
        gleam_in(project, "test", timeout_command, timeout, [
          #("ERL_ZFLAGS", test_flags()),
          ..environment
        ])
      {
        Ok(#(0, output)) -> #(Lived, output)
        Ok(#(124, output)) | Ok(#(137, output)) -> #(TimedOut, output)
        Ok(#(_, output)) -> #(classify_failure(output), output)
        Error(Nil) -> #(CompileError, "")
      }
    Ok(#(124, output)) | Ok(#(137, output)) -> #(TimedOut, output)
    Ok(#(_, output)) -> #(CompileError, output)
    Error(Nil) -> #(CompileError, "")
  }
}

/// Runs `gleam <command> --target erlang` in `project`, stopped after
/// `timeout` seconds.
fn gleam_in(
  project: String,
  command: String,
  timeout_command: String,
  timeout: Int,
  environment: List(#(String, String)),
) -> Result(#(Int, String), Nil) {
  let arguments = ["gleam", command, "--target", "erlang"]
  run_limited(timeout_command, timeout, arguments, project, environment)
}

/// Runs a program and its arguments in `project`, stopped after `seconds`.
fn run_limited(
  timeout_command: String,
  seconds: Int,
  arguments: List(String),
  project: String,
  environment: List(#(String, String)),
) -> Result(#(Int, String), Nil) {
  run_command(
    timeout_command,
    ["--kill-after=10", int.to_string(seconds), ..arguments],
    in: project,
    with: schema.with_number(environment),
  )
}

/// `ERL_ZFLAGS` for a test run: the variable of this process, if set, with
/// `test_emulator_flags` added.
fn test_flags() -> String {
  case getenv("ERL_ZFLAGS") {
    Ok(flags) -> flags <> " " <> test_emulator_flags
    Error(Nil) -> test_emulator_flags
  }
}

/// A failed `gleam test` that never ran a test did not compile.
pub fn classify_failure(output: String) -> Status {
  case
    string.contains(output, "error: ") && !string.contains(output, " passed")
  {
    True -> CompileError
    False -> Killed
  }
}

fn sort_rows(rows: List(Row)) -> List(Row) {
  list.sort(rows, compare_rows)
}

/// The order of the rows in a results file.
fn compare_rows(left: Row, right: Row) -> order.Order {
  string.compare(left.file, right.file)
  |> order.break_tie(with: int.compare(left.line, right.line))
  |> order.break_tie(with: int.compare(left.column, right.column))
  |> order.break_tie(with: string.compare(left.mutator, right.mutator))
}

// Results --------------------------------------------------------------------

fn status_name(status: Status) -> String {
  case status {
    Killed -> "KILLED"
    Lived -> "LIVED"
    TimedOut -> "TIMED_OUT"
    CompileError -> "COMPILE_ERROR"
  }
}

fn row_to_json(row: Row) -> json.Json {
  json.object([
    #("file", json.string(row.file)),
    #("line", json.int(row.line)),
    #("column", json.int(row.column)),
    #("function", json.string(row.function)),
    #("mutator", json.string(row.mutator)),
    #("text", json.string(row.text)),
    #("status", json.string(status_name(row.status))),
  ])
}

fn row_decoder() -> decode.Decoder(Row) {
  use file <- decode.field("file", decode.string)
  use line <- decode.field("line", decode.int)
  use column <- decode.field("column", decode.int)
  use function <- decode.field("function", decode.string)
  use mutator <- decode.field("mutator", decode.string)
  use text <- decode.field("text", decode.string)
  use status <- decode.field("status", status_decoder())
  decode.success(Row(file:, line:, column:, function:, mutator:, text:, status:))
}

fn status_decoder() -> decode.Decoder(Status) {
  use name <- decode.then(decode.string)
  case name {
    "KILLED" -> decode.success(Killed)
    "LIVED" -> decode.success(Lived)
    "TIMED_OUT" -> decode.success(TimedOut)
    "COMPILE_ERROR" -> decode.success(CompileError)
    _ -> decode.failure(Killed, "mutant status")
  }
}

/// One mutant per line keeps the baseline diff readable. Each row is
/// serialised on its own, so a line of source holding `},{` stays intact.
pub fn results_to_json(results: Results) -> String {
  "{\"files\":"
  <> json.to_string(json.array(results.files, json.string))
  <> ",\"excluded\":"
  <> json.to_string(json.array(results.excluded, json.string))
  <> case results.shard {
    Whole -> ""
    Part(..) ->
      ",\"shard\":"
      <> json.to_string(json.string(shard_to_string(results.shard)))
  }
  <> ",\"mutants\":[\n"
  <> string.join(
    list.map(results.rows, fn(row) { json.to_string(row_to_json(row)) }),
    ",\n",
  )
  <> "\n]}\n"
}

pub fn results_from_json(text: String) -> Result(Results, Nil) {
  let decoder = {
    use files <- decode.field("files", decode.list(decode.string))
    use excluded <- decode.optional_field(
      "excluded",
      [],
      decode.list(decode.string),
    )
    use shard <- decode.optional_field("shard", Whole, shard_decoder())
    use rows <- decode.field("mutants", decode.list(row_decoder()))
    decode.success(Results(files:, excluded:, shard:, rows:))
  }
  json.parse(text, decoder) |> result.replace_error(Nil)
}

fn shard_decoder() -> decode.Decoder(Shard) {
  use text <- decode.then(decode.string)
  case parse_shard(text) {
    Ok(shard) -> decode.success(shard)
    Error(Nil) -> decode.failure(Whole, "shard K/N")
  }
}

fn read_results(path: String) -> Result(Results, MutationError) {
  use text <- result.try(read_file(path))
  results_from_json(text) |> result.replace_error(NotAResultsFile(path))
}

fn write_results(results: Results) -> Result(Nil, MutationError) {
  write_file(results_path, results_to_json(results))
}

fn write_file(path: String, contents: String) -> Result(Nil, MutationError) {
  let directory =
    string.split(path, "/")
    |> list.reverse
    |> list.drop(1)
    |> list.reverse
    |> string.join("/")
  use _ <- result.try(
    simplifile.create_directory_all(directory)
    |> result.map_error(FailedToWriteFile(directory, _)),
  )
  simplifile.write(path, contents)
  |> result.map_error(FailedToWriteFile(path, _))
}

pub fn summarise(rows: List(Row)) -> Summary {
  let count = fn(status) { list.count(rows, fn(row) { row.status == status }) }
  Summary(
    killed: count(Killed),
    lived: count(Lived),
    timed_out: count(TimedOut),
    compile_error: count(CompileError),
  )
}

/// (killed + timed out) / (killed + timed out + lived), to a tenth of a
/// percent. A timed-out mutant counts as killed: the change made a test hang.
/// Mutants that did not compile are left out.
fn score(summary: Summary) -> String {
  let detected = summary.killed + summary.timed_out
  percent(detected, of: detected + summary.lived)
}

/// `part` of `whole` to a tenth of a percent, and 100.0% when `whole` is 0.
/// Only the whole is 100.0% and only none of it is 0.0%: 1999 of 2000 is
/// 99.9%, so a score never hides the one mutant that lives.
fn percent(part: Int, of whole: Int) -> String {
  case whole {
    0 -> "100.0%"
    _ -> {
      let rounded = { part * 1000 + whole / 2 } / whole
      let tenths = case rounded {
        1000 if part < whole -> 999
        0 if part > 0 -> 1
        _ -> rounded
      }
      int.to_string(tenths / 10) <> "." <> int.to_string(tenths % 10) <> "%"
    }
  }
}

fn summary_line(rows: List(Row)) -> String {
  let summary = summarise(rows)
  "score "
  <> score(summary)
  <> ": "
  <> int.to_string(summary.killed)
  <> " killed, "
  <> int.to_string(summary.lived)
  <> " lived, "
  <> int.to_string(summary.timed_out)
  <> " timed out, "
  <> int.to_string(summary.compile_error)
  <> " did not compile"
}

// Gate and baseline ----------------------------------------------------------

fn key(row: Row) -> #(String, String, String, String, Int) {
  #(row.file, row.function, row.mutator, row.text, row.column)
}

/// Survivors in `results` that `baseline` does not list. A survivor is
/// matched by module, function, mutator, line text and column, not by line
/// number, so moving code does not make it new.
pub fn new_survivors(
  in results: List(Row),
  against baseline: List(Row),
) -> List(Row) {
  let known =
    baseline
    |> list.filter(fn(row) { row.status == Lived })
    |> list.map(key)
    |> set.from_list
  list.filter(results, fn(row) {
    row.status == Lived && !set.contains(known, key(row))
  })
}

fn gate() -> Result(Int, MutationError) {
  use baseline <- result.try(read_results(baseline_path))
  use results <- result.map(read_results(results_path))
  let new = new_survivors(in: results.rows, against: baseline.rows)
  list.each(new, fn(row) {
    io.println(
      "new survivor "
      <> row.file
      <> ":"
      <> int.to_string(row.line)
      <> " in "
      <> row.function
      <> ": "
      <> row.mutator
      <> "\n    "
      <> row.text,
    )
  })
  case new {
    [] -> {
      io.println(
        "no new survivors among "
        <> int.to_string(list.length(results.rows))
        <> " mutants",
      )
      0
    }
    _ -> {
      io.println(
        int.to_string(list.length(new))
        <> " mutants live that the baseline does not list. Add a test that kills them, or record them with `gleam run -m metamon/mutation -- baseline` and say why.",
      )
      1
    }
  }
}

/// Whether `results` ran every mutant of every module in `all` that it did not
/// exclude.
pub fn is_full_run(results: Results, all: List(String)) -> Bool {
  results.shard == Whole
  && results.files
  == select_modules(
    all:,
    exclude: results.excluded,
    files: [],
    root: simplifile.current_directory() |> result.unwrap(""),
  )
}

fn merge(paths: List(String)) -> Result(Int, MutationError) {
  use parts <- result.try(list.try_map(paths, read_results))
  use merged <- result.try(
    merge_results(parts) |> result.map_error(CannotMerge),
  )
  use _ <- result.map(write_results(merged))
  io.println(summary_line(merged.rows))
  0
}

/// Why the parts of a sharded run cannot be joined.
pub type MergeError {
  /// No results file was given.
  NoResults
  /// The parts mutated different modules or excluded different ones.
  DifferentRuns
  /// A results file comes from a run without `--shard`.
  NotSharded
  /// A part from 1 to `count` is missing or appears twice, or the parts
  /// disagree on `count`.
  PartsMissingOrRepeated(count: Int)
}

/// Joins the results of every part of one sharded run. The parts must share
/// their modules and exclusions, and each of 1 to N must appear once.
pub fn merge_results(parts: List(Results)) -> Result(Results, MergeError) {
  use first <- result.try(list.first(parts) |> result.replace_error(NoResults))
  use <- bool.guard(
    !list.all(parts, fn(part) {
      part.files == first.files && part.excluded == first.excluded
    }),
    Error(DifferentRuns),
  )
  use shards <- result.try(
    list.try_map(parts, fn(part) {
      case part.shard {
        Part(index:, count:) -> Ok(#(index, count))
        Whole -> Error(NotSharded)
      }
    }),
  )
  use _ <- result.map(covers_every_part(shards))
  Results(
    files: first.files,
    excluded: first.excluded,
    shard: Whole,
    rows: list.flat_map(parts, fn(part) { part.rows }) |> sort_rows,
  )
}

/// Whether `shards` holds each of 1 to N once, all with the same N.
fn covers_every_part(shards: List(#(Int, Int))) -> Result(Nil, MergeError) {
  let count = case shards {
    [#(_, count), ..] -> count
    [] -> 0
  }
  let indices = list.sort(list.map(shards, fn(shard) { shard.0 }), int.compare)
  let expected =
    int.range(from: 1, to: count + 1, with: [], run: fn(acc, index) {
      [index, ..acc]
    })
    |> list.reverse
  case list.all(shards, fn(shard) { shard.1 == count }) && indices == expected {
    True -> Ok(Nil)
    False -> Error(PartsMissingOrRepeated(count:))
  }
}

fn record_baseline() -> Result(Int, MutationError) {
  use results <- result.try(read_results(results_path))
  use all <- result.try(files_in("src"))
  case is_full_run(results, all) {
    False -> Error(BaselineNeedsFullRun)
    True -> {
      use _ <- result.try(write_file(baseline_path, results_to_json(results)))
      use _ <- result.map(update_document(results.rows))
      0
    }
  }
}

/// Rewrites the table in doc/testing.md. A project without the file or the
/// markers keeps only the JSON baseline.
fn update_document(rows: List(Row)) -> Result(Nil, MutationError) {
  case simplifile.read(document_path) {
    Error(_) -> Ok(Nil)
    Ok(text) ->
      case render_document(text, rows) {
        Ok(rendered) -> write_file(document_path, rendered)
        Error(Nil) -> Ok(Nil)
      }
  }
}

fn doc_check() -> Result(Int, MutationError) {
  use baseline <- result.map(read_results(baseline_path))
  case simplifile.read(document_path) {
    Error(_) -> 0
    Ok(text) ->
      case document_matches(text, baseline.rows) {
        True -> 0
        False -> {
          io.println(
            document_path
            <> " does not match "
            <> baseline_path
            <> "; run `gleam run -m metamon/mutation -- baseline`",
          )
          1
        }
      }
  }
}

/// Whether the table in `text` shows `rows`. A text without the markers has
/// no table to compare.
pub fn document_matches(text: String, rows: List(Row)) -> Bool {
  case render_document(text, rows) {
    Ok(rendered) -> rendered == text
    Error(Nil) -> True
  }
}

/// The table of killed, lived and timed-out mutants per module.
fn table(rows: List(Row)) -> String {
  let modules =
    list.map(rows, fn(row) { row.file })
    |> list.unique
    |> list.sort(string.compare)
  let line = fn(name, rows) {
    let summary = summarise(rows)
    "| "
    <> name
    <> " | "
    <> int.to_string(summary.killed)
    <> " | "
    <> int.to_string(summary.lived)
    <> " | "
    <> int.to_string(summary.timed_out)
    <> " | "
    <> score(summary)
    <> " |"
  }
  [
    "| Module | Killed | Lived | Timed out | Score |",
    "|---|---:|---:|---:|---:|",
    ..list.map(modules, fn(module) {
      let name = shown_name(module)
      line(
        "`" <> name <> "`",
        list.filter(rows, fn(row) { row.file == module }),
      )
    })
  ]
  |> list.append([line("all", rows)])
  |> string.join("\n")
}

/// `text` with the table between the markers replaced. `Error(Nil)` when the
/// markers are missing.
pub fn render_document(text: String, rows: List(Row)) -> Result(String, Nil) {
  use #(head, rest) <- result.try(string.split_once(text, start_marker))
  use #(_, tail) <- result.map(string.split_once(rest, end_marker))
  head <> start_marker <> "\n" <> table(rows) <> "\n" <> end_marker <> tail
}

// Line coverage --------------------------------------------------------------

/// Runs the tests in a fresh `erl` with the modules under `src/` measured by
/// Erlang's `cover`, then writes the counts as LCOV. The line numbers `cover`
/// reports are the lines of the Gleam source. The lines each command in `e2e`
/// reaches are added to those of the tests.
fn coverage(e2e: List(String)) -> Result(Int, MutationError) {
  use erl <- result.try(
    find_executable("erl") |> result.replace_error(ErlMissing),
  )
  use _ <- result.try(check_gleam_version(gleam_version()))
  use manifest <- result.try(read_file("gleam.toml"))
  use package <- result.try(
    package_name(manifest) |> result.replace_error(NoPackageName),
  )
  // `gleam run -m metamon/mutation` in a project that depends on metamon
  // compiles only the dependencies, so the project and its tests are built
  // here before `cover` looks for their BEAM files.
  use _ <- result.try(
    case run_inheriting("gleam", ["build", "--target", "erlang"]) {
      Ok(0) -> Ok(Nil)
      _ -> Error(CoverageBuildFailed)
    },
  )
  use sources <- result.try(files_in("src"))
  use tests <- result.try(files_in("test"))
  use packages <- result.try(read_directory(erlang_build))
  use _ <- result.try(write_file(counts_path, ""))
  let erlang_modules =
    list.filter(sources, string.ends_with(_, ".erl"))
    |> list.filter_map(test_module)
  let sources = list.filter(sources, string.ends_with(_, ".gleam"))
  let measured = list.map(sources, module_name(_, in: "src/"))
  use contents <- result.try(read_sources(sources))
  let paths = code_paths(packages)
  let arguments =
    list.flatten([
      ["-noshell", "-pa", ..paths],
      ["-eval", "metamon_ffi:measure_coverage().", "-extra", counts_path],
      [package, ..measured],
      ["--", ..list.filter_map(tests, test_module)],
    ])
  use status <- result.try(case run_inheriting(erl, arguments) {
    Ok(0) -> Ok(0)
    Ok(1) -> Ok(1)
    Ok(status) -> Error(CoverageFailed(status))
    Error(Nil) -> Error(ErlMissing)
  })
  use counts <- result.try(read_file(counts_path))
  use #(e2e_status, e2e_counts) <- result.try(case e2e {
    [] -> Ok(#(0, ""))
    _ -> measure_e2e(e2e, erl:, package:, paths:, measured:, erlang_modules:)
  })
  let #(lcov, summary) =
    coverage_report(counts <> e2e_counts, skipped_lines(contents))
  use _ <- result.try(write_file(lcov_path, lcov))
  io.println(summary)
  Ok(int.max(status, e2e_status))
}

fn gleam_version() -> String {
  case run_command("gleam", ["--version"], in: ".", with: []) {
    Ok(#(0, output)) -> string.trim(output)
    _ -> "nothing"
  }
}

/// The lines of `sources` to leave out of the report, by module. glance is
/// only used to find them, so a module it cannot parse is still measured,
/// with none of its lines skipped.
fn skipped_lines(sources: Dict(String, String)) -> Dict(String, List(Int)) {
  dict.to_list(sources)
  |> list.map(fn(entry) {
    #(
      module_name(entry.0, in: "src/"),
      external_lines(entry.1) |> result.unwrap([]),
    )
  })
  |> dict.from_list
}

/// Compiles the package once with its lines counted, runs each command with
/// the escript that runs the program from those modules, and returns 1 when a
/// command fails, 0 otherwise, with the counts of every run of the escript.
fn measure_e2e(
  commands: List(String),
  erl erl: String,
  package package: String,
  paths paths: List(String),
  measured measured: List(String),
  erlang_modules erlang_modules: List(String),
) -> Result(#(Int, String), MutationError) {
  use _ <- result.try(delete_if_present(e2e_path))
  let arguments =
    list.flatten([
      ["-noshell", "-pa", ..paths],
      ["-eval", "metamon_e2e:prepare().", "-extra", e2e_path, package],
      measured,
      ["--", ..erlang_modules],
    ])
  use _ <- result.try(case run_inheriting(erl, arguments) {
    Ok(0) -> Ok(Nil)
    Ok(status) -> Error(E2ePrepareFailed(status))
    Error(Nil) -> Error(ErlMissing)
  })
  use directory <- result.try(
    simplifile.current_directory()
    |> result.map_error(FailedToReadFile(".", _)),
  )
  let environment =
    e2e_variable <> "=" <> directory <> "/" <> e2e_path <> "/bin/" <> package
  let failures =
    list.filter_map(commands, fn(command) {
      run_inheriting("env", [environment, "sh", "-c", command])
      |> e2e_failure(command, _)
    })
  list.each(failures, io.println_error)
  use files <- result.try(files_in(e2e_path <> "/counts"))
  use counts <- result.try(list.try_map(files, read_file))
  let status = case failures {
    [] -> 0
    _ -> 1
  }
  Ok(#(status, string.concat(counts)))
}

/// The message for an `--e2e` command that `run_inheriting` ran with
/// `status`, or `Error(Nil)` when it passed.
pub fn e2e_failure(
  command: String,
  status: Result(Int, Nil),
) -> Result(String, Nil) {
  case status {
    Ok(0) -> Error(Nil)
    Ok(status) ->
      Ok(
        "the --e2e command exited with "
        <> int.to_string(status)
        <> ": "
        <> command,
      )
    Error(Nil) -> Ok("env is not on PATH, so --e2e cannot run: " <> command)
  }
}

/// The value of the `name` line of a `gleam.toml`.
pub fn package_name(manifest: String) -> Result(String, Nil) {
  string.split(manifest, "\n")
  |> list.find_map(fn(line) {
    case string.split_once(string.trim(line), "=") {
      Ok(#(key, value)) ->
        case string.trim(key), string.trim(value) {
          "name", "\"" <> rest -> string.split_once(rest, "\"")
          _, _ -> Error(Nil)
        }
      Error(Nil) -> Error(Nil)
    }
  })
  |> result.map(fn(pair) { pair.0 })
}

/// Fails unless `gleam --version` printed 1.19 or later. Older compilers
/// wrote Erlang source, so `cover` reported the lines of that source instead.
pub fn check_gleam_version(version: String) -> Result(Nil, MutationError) {
  let numbers =
    string.replace(version, "gleam ", "")
    |> string.split(".")
    |> list.map(int.parse)
  case numbers {
    [Ok(major), Ok(minor), ..] if major > 1 || major == 1 && minor >= 19 ->
      Ok(Nil)
    _ -> Error(CoverageNeedsNewerGleam(version))
  }
}

/// The Erlang module name of a Gleam file under `root`:
/// `src/a/b.gleam` in `src/` is `a@b`.
fn module_name(path: String, in root: String) -> String {
  path
  |> string.drop_start(string.length(root))
  |> string.drop_end(string.length(".gleam"))
  |> string.replace("/", "@")
}

/// The modules gleeunit runs: every Gleam module under `test/`, and every
/// Erlang module by its file name.
pub fn test_module(path: String) -> Result(String, Nil) {
  case string.ends_with(path, ".gleam"), string.ends_with(path, ".erl") {
    True, _ -> Ok(module_name(path, in: "test/"))
    _, True ->
      string.split(path, "/")
      |> list.last
      |> result.map(string.drop_end(_, string.length(".erl")))
    _, _ -> Error(Nil)
  }
}

/// The lines that declare a function implemented in Erlang. A call to one
/// goes straight to the Erlang function, so `cover` reports its line as never
/// reached.
pub fn external_lines(source: String) -> Result(List(Int), glance.Error) {
  use parsed <- result.map(glance.module(source))
  let bytes = bit_array.from_string(source)
  list.filter_map(parsed.functions, fn(definition) {
    let is_erlang =
      list.any(definition.attributes, fn(attribute) {
        case attribute {
          glance.Attribute(
            name: "external",
            arguments: [glance.Variable(name: "erlang", ..), ..],
          ) -> True
          _ -> False
        }
      })
    use <- bool.guard(!is_erlang, Error(Nil))
    bit_array.slice(bytes, 0, definition.definition.location.start)
    |> result.try(bit_array.to_string)
    |> result.map(fn(before) { list.length(string.split(before, "\n")) })
  })
  |> list.sort(int.compare)
}

/// How many times the tests reached one line of a module.
type Count {
  Count(module: String, line: Int, calls: Int)
}

/// The LCOV file and a summary line for the counts that
/// `metamon_ffi:measure_coverage/0` writes, one `module<TAB>line<TAB>calls`
/// per line. A line that appears more than once, as it does when the tests
/// and an end-to-end suite both reach it, gets the sum of its calls. The
/// lines in `skipped`, by module, are left out.
pub fn coverage_report(
  counts: String,
  skipped: Dict(String, List(Int)),
) -> #(String, String) {
  let by_module =
    string.split(counts, "\n")
    |> list.filter_map(parse_count)
    |> list.filter(fn(count) {
      let lines = dict.get(skipped, count.module) |> result.unwrap([])
      !list.contains(lines, count.line)
    })
    |> list.fold(dict.new(), fn(sums, count) {
      let key = #(count.module, count.line)
      let sum = dict.get(sums, key) |> result.unwrap(0)
      dict.insert(sums, key, sum + count.calls)
    })
    |> dict.to_list
    |> list.map(fn(entry) {
      Count(module: entry.0.0, line: entry.0.1, calls: entry.1)
    })
    |> list.group(fn(count) { count.module })
    |> dict.to_list
    |> list.sort(fn(a, b) { string.compare(a.0, b.0) })
    |> list.map(fn(entry) {
      #(entry.0, list.sort(entry.1, fn(a, b) { int.compare(a.line, b.line) }))
    })
  let all = list.flat_map(by_module, fn(entry) { entry.1 })
  let reached = list.count(all, fn(count) { count.calls > 0 })
  #(
    string.concat(
      list.map(by_module, fn(entry) { lcov_record(entry.0, entry.1) }),
    ),
    "line coverage "
      <> percent(reached, of: list.length(all))
      <> ": "
      <> int.to_string(reached)
      <> " of "
      <> int.to_string(list.length(all))
      <> " lines reached",
  )
}

fn parse_count(line: String) -> Result(Count, Nil) {
  case string.split(line, "\t") {
    [module, line, calls] -> {
      use line <- result.try(int.parse(line))
      use calls <- result.map(int.parse(calls))
      Count(module:, line:, calls:)
    }
    _ -> Error(Nil)
  }
}

/// The LCOV record of `module`, whose counts are sorted by line.
fn lcov_record(module: String, counts: List(Count)) -> String {
  let data =
    list.map(counts, fn(count) {
      "DA:"
      <> int.to_string(count.line)
      <> ","
      <> int.to_string(count.calls)
      <> "\n"
    })
  "SF:src/"
  <> string.replace(module, "@", "/")
  <> ".gleam\n"
  <> string.concat(data)
  <> "LF:"
  <> int.to_string(list.length(counts))
  <> "\nLH:"
  <> int.to_string(list.count(counts, fn(count) { count.calls > 0 }))
  <> "\nend_of_record\n"
}

// FFI ------------------------------------------------------------------------

/// Runs every item in its own Erlang process. Other targets run them in turn.
@external(erlang, "metamon_ffi", "parallel_map")
fn parallel_map(items: List(a), fun: fn(a) -> b) -> List(b) {
  list.map(items, fun)
}

/// Runs `run` on a worker and an item for every item and returns the
/// values in the order of the items. Each worker is a process of its own
/// that takes the next item no worker has taken, so a worker with slow
/// items takes fewer of them. After an error no worker takes another item,
/// and the first error in the order of the items comes back. Other targets
/// run the items in turn with the first worker.
@external(erlang, "metamon_ffi", "parallel_queue")
pub fn parallel_queue(
  workers: List(worker),
  items: List(item),
  run: fn(worker, item) -> Result(value, error),
) -> Result(List(value), error) {
  case workers {
    [] -> Ok([])
    [worker, ..] -> list.try_map(items, run(worker, _))
  }
}

/// Runs `tests`, as `metamon_tests:run/0` takes them, with the built-in
/// mutant `active` in the resident runtime of `project`, which this process
/// starts with `executable`, `arguments` and `environment` when it has none.
/// The answer is the exit status and the output of `metamon_tests:run/0`
/// when every test passed or one failed. `Error(Nil)` means that a fresh
/// runtime could answer differently: the resident one did not start, it
/// ended, a test did more in it than compute or ran past its time, or the
/// run took more than `seconds`. Other targets have no resident runtime.
@external(erlang, "metamon_ffi", "resident_run")
fn resident_run(
  executable: String,
  arguments: List(String),
  in project: String,
  with environment: List(#(String, String)),
  active number: Int,
  tests tests: List(String),
  seconds seconds: Int,
) -> Result(#(Int, String), Nil) {
  let _ = #(executable, arguments, project, environment, number, tests, seconds)
  Error(Nil)
}

@external(erlang, "metamon_ffi", "monotonic_milliseconds")
@external(javascript, "../../metamon_ffi.mjs", "monotonic_milliseconds")
fn monotonic_milliseconds() -> Int

@external(erlang, "metamon_ffi", "find_executable")
@external(javascript, "../../metamon_ffi.mjs", "find_executable")
fn find_executable(name: String) -> Result(String, Nil)

/// The exit status and the combined stdout and stderr of a command run in
/// `directory` with `environment` added to the variables of this process.
/// Only the start and the end of a long output are kept.
@external(erlang, "metamon_ffi", "run_command")
@external(javascript, "../../metamon_ffi.mjs", "run_command")
fn run_command(
  executable: String,
  arguments: List(String),
  in directory: String,
  with environment: List(#(String, String)),
) -> Result(#(Int, String), Nil)

/// The exit status of a command run in the current directory, which writes
/// to the standard output and error of this process.
@external(erlang, "metamon_ffi", "run_inheriting")
@external(javascript, "../../metamon_ffi.mjs", "run_inheriting")
fn run_inheriting(
  executable: String,
  arguments: List(String),
) -> Result(Int, Nil)

@external(erlang, "metamon_ffi", "getenv")
@external(javascript, "../../metamon_ffi.mjs", "getenv")
fn getenv(name: String) -> Result(String, Nil)

/// Whether the progress of a run is drawn as dots: standard output is a
/// terminal. Sets up the column count the marks wrap at.
@external(erlang, "metamon_ffi", "progress_start")
@external(javascript, "../../metamon_ffi.mjs", "progress_start")
fn progress_start() -> Bool

/// Prints one mark, in the SGR color `color` unless it is empty or NO_COLOR
/// is set, and starts a new line at the terminal width.
@external(erlang, "metamon_ffi", "progress_mark")
@external(javascript, "../../metamon_ffi.mjs", "progress_mark")
fn progress_mark(mark: String, color: String) -> Nil

/// Ends the open line of marks.
@external(erlang, "metamon_ffi", "progress_end")
@external(javascript, "../../metamon_ffi.mjs", "progress_end")
fn progress_end() -> Nil
