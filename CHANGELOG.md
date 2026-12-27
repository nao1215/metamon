# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

## [0.25.0] - 2026-12-28

### Changed

- `gleam run -m metamon/mutation -- run` tells a test that never ends by the work it does. While it maps the tests, `run` records how many reductions each one takes, which is how the Erlang runtime counts the work of a process. With a mutant, a test that has taken a hundred times its reductions, and at least a hundred million, is stopped, which a loop reaches in a tenth of a second to a few seconds. The count does not depend on how busy the machine is. Before, `run` waited for a clock. It waited twice for four times the time of the test and at least two seconds, then once more for a hundred times its time and at least ten seconds. A test that waits for a message or a timer is still stopped that way. With 2 workers, the 209 mutants of multipartkit took 114 seconds instead of 198.
- A mutant with a test that never ends is reported as timed out. It was reported as killed. The score counts both, so it stays the same, and 11 of the 205 killed mutants of multipartkit are timed out now.
- A test that is past its time with a mutant and still computing runs on, in a fresh `erl`, until it ends or until a hundred times its time. Such a mutant went to the whole suite before.

## [0.24.0] - 2026-12-27

### Changed

- `gleam run -m metamon/mutation -- run` compiles the mutants together. Each copy of the project gets every mutated expression rewritten as a call that runs the mutant whose number is active, so one `gleam build` per copy replaces one per mutant, and a test run gets the number in `METAMON_SCHEMA_ACTIVE`. A mutant that cannot be compiled this way is compiled alone as before. The results files of multipartkit, sparklinekit and three modules of this repository were the same both ways. `run` prints how many mutants went each way. With 2 workers, the 209 mutants of multipartkit took 204 seconds instead of 383.
- `run` keeps one `erl` running in each copy of the project for the mutants that are compiled together. The tests before the first open test run there, so a mutant that one of them kills no longer waits for a runtime to start. Every test is watched as it runs there. When a mutant makes one do more than compute, make an atom or run past its time, that `erl` ends and a fresh one runs the tests again, so what that test did happens twice. The kept `erl` also ends after a test that took much memory. A project that reaches a mutated expression while it starts keeps no `erl`. The open tests, and the tests of a mutant that is compiled alone, run in a fresh `erl` as before. With 2 workers, a run over the 375 mutants of the project that `scripts/mutation_bench.py` writes took 24 seconds instead of 63. The 209 mutants of multipartkit took 182 to 195 seconds instead of 200, because nine mutants that never end take most of that time. The results files are the same.
- Each copy of the project takes the next mutant when it is free. A copy got every N-th mutant beforehand, so one copy could still run slow mutants after the others had finished.
- Finding the mutants of a module reads its lines once. It read them again for every mutant, which took 18 seconds for a module with 5000 mutants and takes 0.2 seconds now.

### Fixed

- `gleam run -m metamon/mutation -- run` works in a project with a local dependency given by a relative path in an inline table, such as `core = { path = "../core" }`. The copies of the project looked for the dependency relative to themselves, so the run stopped with "the tests fail before any mutation" and a file error from `gleam`. Each copy now gets the absolute path in its `gleam.toml` and `manifest.toml`.
- `run` and `list` take a module given by a path from the root of the file system, such as `/home/me/app/src/m.gleam`, and one with `..` in it. The mutants of the first were written beside the copy of the project and never compiled, so every one of them lived. `src/../src/m.gleam` counted as a second module beside `src/m.gleam`.
- `run` counts a test that calls C code of a package as open, so it runs again alone before it kills a mutant. The check looked for an `on_load` attribute, which the runtime does not keep, so it never found one.
- A score is 100.0% only when no mutant lives, and line coverage only when every line is reached. Rounding showed 1999 killed and 1 lived as 100.0%, which is 99.9% now. In the same way a score above zero is at least 0.1%.
- The table that `baseline` writes into `doc/testing.md` names a module by its whole path under `src/`. A module in a directory named `src`, such as `src/app/src/util.gleam`, was shown as `app/util`.

## [0.23.0] - 2026-12-23

### Changed

- `gleam run -m metamon/mutation -- run` no longer runs the whole suite three times for a mutant that lives. While it maps the tests, it also records which of them do more than compute, such as drawing a random seed, reading a file or starting a process. A mutant that lives now runs the tests that enter its function and those tests, since no other test can notice it. The whole suite still decides when a test fails alone, when `main` of the tests does more than call `gleeunit.main`, or with a Gleam older than 1.19, and the output says so. With 2 workers, 52 mutants from all modules of packkit took 464 seconds instead of 3406 and 309 mutants of sparklinekit 315 instead of 579, with the same results.
- A mutant that makes a test run a hundred times as long as it took alone, and at least ten seconds, is killed without waiting for the 50 seconds after which `gleam test` stops the test. With 2 workers, the 165 mutants of multipartkit took 142 seconds instead of 416, with the same results.
- `run` prints how many mutants each kind of test run decided, on the line before the score.

## [0.22.0] - 2026-12-01

### Changed

- `gleam run -m metamon/mutation -- run` first runs each test function alone with the lines under `src/` counted, split over the copies of the project, and records which tests reach which line. A mutant then runs the tests that reach its line in a fresh `erl`, fastest first, and stops at the first failure; the failing test runs once more alone, and the mutant is killed when it fails again. Otherwise the mutant runs `gleam test` as before, so a survivor or a timeout is still decided by the whole suite, and a survivor still has to pass it three times. On packkit with 4 workers, the 63 mutants of `checksum.gleam` took 1119 seconds instead of 2028, with the same 56 killed and 7 lived; making the map took 83 of those seconds.
- On a terminal, `run` prints one mark per mutant (`.` killed, `L` lived, `T` timed out, `x` did not compile) and lists the survivors at the end. Elsewhere it still prints one line per mutant.

## [0.21.0] - 2026-11-28

### Added

- `coverage --e2e COMMAND` adds the lines that an end-to-end suite reaches. The package is compiled once with its lines counted, and the command runs with `METAMON_COVERAGE_ESCRIPT` set to an escript that runs the program from those modules; each run writes its counts before it exits.

## [0.20.1] - 2026-11-28

### Fixed

- `gleam run -m metamon/mutation -- coverage` builds the project with `gleam build --target erlang` before it measures. In a project that depends on metamon, `gleam run -m metamon/mutation` compiles only the dependencies, so in a fresh checkout 0.20.0 found none of the project's modules and stopped with `no_module_measured`.
- The coverage run gives each test 500 seconds instead of 50. Code measured by `cover` runs several times slower, and a packkit test that passes `gleam test` timed out.

## [0.20.0] - 2026-11-28

### Added

- `gleam run -m metamon/mutation -- coverage` runs the tests on the Erlang target with every module under `src/` measured by Erlang's `cover` and writes the lines they reach to `build/coverage/lcov.info`, with the line numbers of the Gleam source. It needs Gleam 1.19 or later. octocov and other tools that read LCOV can report it.

## [0.19.1] - 2026-11-28

### Fixed

- `gleam run -m metamon/mutation -- run` compiles each copy with `gleam build` before `gleam test`, so the 256 MiB limit of 0.19.0 applies only to the test run. With the limit on the compiler as well, oaspec's run stopped before any mutant: the Erlang compiler needed more than 256 MiB for one of its modules.

## [0.19.0] - 2026-11-27

### Added

- `gleam run -m metamon/mutation -- run --shard K/N` runs part `K` of `N` of the mutants, and `merge` joins the results files of every part into `build/mutation/results.json` for `gate` and `baseline`. A long run can then be split over a CI matrix. The page on mutation testing shows a workflow.

### Fixed

- A process in a test run is killed when it grows past 256 MiB instead of 1 GiB. A mutant that made a function recurse without end grew its test run to 12 GB before the 1 GiB limit killed it, and two such runs at once stopped finanza's full run on a 16 GB runner. With 256 MiB the same run peaks at 3.5 GB. The test suites of 14 packages that use metamon pass with the new limit.

## [0.18.0] - 2026-11-27

### Fixed

- `gleam run -m metamon/mutation -- run` no longer runs a CI runner out of memory. Mutants that made a test allocate without end filled the 16 GB of a GitHub-hosted runner within 30 seconds, and the job was stopped (exit code 143 after a mutant was reported as TIMED_OUT, or "The hosted runner lost communication with the server"). A process in a test run that grows past 1 GiB is now killed, and the mutant counts as killed. Only the first and the last 64 KiB of a test run's output are kept.

## [0.17.0] - 2026-11-27

### Fixed

- `gleam run -m metamon/mutation -- run` stops with an error when it cannot write a mutated module into a copy of the project or restore it. It used to go on, and the later mutants of that copy ran against the wrong source.

## [0.16.0] - 2026-11-27

### Added

- `gleam run -m metamon/mutation` runs mutation testing on the Erlang target. It changes one operator, `!` or boolean literal at a time, runs `gleam test` in parallel copies of the project, records the survivors of a full run as a baseline and fails a run that has a survivor the baseline does not list. It was written for qrkit and moved here so the other packages can use it. metamon now depends on glance.

## [0.15.0] - 2026-11-23

### Changed

- A failing edge value shrinks like a random input. The built-in edge values of every generator carry their shrink trees, so `int(range(from: 0, to: 100))` with `assert n < 50` reports `50` instead of the edge `100`. Values added with `with_examples` are still reported as they are.
- `float(from:, to:)` draws 53-bit fractions instead of one of a million steps, and shrinks toward 0.0 (or the lower bound) and whole numbers instead of toward the bounds, so `assert x <. 500.0` reports `500.0` instead of `1000.0`.
- `character(of: Unicode)` shrinks toward U+0000 across the whole set; a value above the surrogates used to shrink only to U+E000. `bool()` shrinks `True` to `False`, and `option_of` shrinks `Some(x)` to `None` before shrinking `x`.
- Sizes grow from 0 on the first random input, after the edge values. With the 16 default edge values the first random input used to get size 16.
- Regression entries are replayed only when the generator reproduces the recorded input, so plain `forall` properties can share a regression file, and entries recorded by an older generator are skipped instead of replaying a different input.
- `Config.seed`: `Some(-n)` and `Some(n + 2^32)` no longer give the same inputs as `Some(n)`.
- A fixed seed gives other inputs than in 0.14.0 for `float`, for `int` ranges wider than 65,536 values, and for sized generators that have edge values. Regression entries recorded with 0.14.0 that no longer reproduce are skipped.

### Fixed

- `int` ranges wider than 2^32 values cover the whole range. `range(from: 0, to: 1_000_000_000_000)` stayed below 4,294,967,296, and the safe-integer range produced no positive value. Ranges wider than 2^53 values stay exact on JavaScript within the safe integers. Ranges wider than 65,536 values are no longer biased toward their lower part.
- `float(from: -1.7e308, to: 1.7e308)` no longer crashes on Erlang with `badarith` (or overflows to Infinity on JavaScript).
- `approximately` no longer raises `badarith` on Erlang when the difference of the two floats is beyond the largest float, and holds for equal infinities.
- `permutation_of` runs in linear time.
- Regression files escape backslashes as TOML requires, so a recorded input that contains a backslash, such as a string, reads back unchanged.

## [0.14.0] - 2026-11-22

### Changed

- Breaking: the public API is two modules, `metamon` and `metamon/generator`. Everything else is internal or removed. Packages that use metamon in their tests need updating.
- Breaking: a property is `fn(a) -> Nil` and fails by panicking, so Gleam's `assert` and `let assert` work inside it. The report shows the panic message, and the failing input is shrunk while the property still panics.
- Breaking: `Config` is a plain record with `runs`, `seed: Option(Int)`, `max_size`, `shrink_limit`, `max_edges`, `regression_file: Option(String)` and `output: Output`. Override fields of `default_config()`; the runners panic on invalid values when they start.
- Breaking: `Morph(a, b)` replaces the opaque `Mr` and has two constructors, `Morph(name:, transform:, relation:)` and `Equivariant(name:, input:, output:, relation:)`. `forall_morph` takes a list of morphs and reports every one that fails. `Transform` and `Relation` are plain records in `metamon`.
- Breaking: ranges and character sets are part of `metamon/generator`: `range(from:, to:)`, `linear_range(from:, to:)`, the `Characters` type, `character(of:)`, `string(of:, length:)` and `string_from(characters:, length:)`. Collection generators take labelled lengths, and `sample(generator, count:, seed:)` draws values.
- Breaking: `classify(label:, when:)`, `cover(at_least:, label:, when:)` and `annotate(label:, value:)` are in `metamon`.
- The JSON failure report has a `panic_message` key.
- A panic inside the function, a transform or a relation of `forall_morph` and `assert_morph` is a failure of that morph: it is shrunk, reported with its message, and the other morphs are still checked.
- Shrinking keeps only inputs that fail the same way as the original failure, with the same panic message or the same broken relation. A message that contains the input stops shrinking at the first failing input; put the value in `annotate` instead.
- Edge cases count toward `Config.runs`, so `runs: 1` tries one input.
- Regression files use schema version 2, which records `max_size`. Version 1 files are still read, with `max_size` 99. Entries recorded by earlier versions for round trips (under `(plain property)`) or for string and list edge cases may no longer replay; delete and re-record them.

```gleam
// Before
let config =
  metamon.default_config()
  |> metamon.with_seed(metamon.seed(42))
  |> metamon.with_runs_or_panic(300)
metamon.forall_with(
  config,
  generator.list_of(generator.int(range.constant(-100, 100)), range.constant(0, 20)),
  fn(items) { list.reverse(list.reverse(items)) == items },
)

// After
let config = metamon.Config(..metamon.default_config(), seed: Some(42), runs: 300)
metamon.forall_with(
  config,
  generator.list_of(
    generator.int(generator.range(from: -100, to: 100)),
    length: generator.range(from: 0, to: 20),
  ),
  fn(items) { assert list.reverse(list.reverse(items)) == items },
)
```

### Removed

- Breaking: the modules `metamon/config`, `metamon/relation`, `metamon/transform`, `metamon/transform/list`, `metamon/transform/string`, `metamon/transform/dict`, `metamon/coverage`, `metamon/annotate`, `metamon/diff`, `metamon/stateful`, `metamon/command` and `metamon/generator/{range,seed,tree,shrink,edges}`.
- Breaking: the configuration setters, getters and `_or_panic` variants, `seed`, `random_seed`, `mr`, `mr_equivariant`, `equivariant_under`, `name_of`, `forall_observable`, `forall_morphs`, `forall_morph_n`, the partial and `under` round-trip runners, n-ary relations, the relation and transform catalogues beyond `equal`, `approximately`, `equivalent_under` and `permutation_of`, `cover_at_least`, `classify_in_bucket`, `collect`, `footnote`, and the generator shortcuts that one range or character set replaces (`non_negative_int`, `positive_int`, `negative_int`, `byte`, `ascii_*`, `string_*`, `unicode_codepoint`, `bit_array_printable`, `bit_array_utf8`, `float_special_edges`, `non_empty_list_of`, `map7`, `map8`, `tuple7`, `tuple8`, `resize`, `scale`, `statistics`, `add_edges`).
- The CRDT case study page, which was written for the old API.

### Fixed

- `cover(at_least: p)` is met when exactly `p` percent of the runs hit the label. Floating-point rounding used to report a shortfall.
- `forall`, `forall_with` and the `forall_round_trip` runners now shrink a failing input. They used to report the first failing input with `shrinks: 0`.
- A generated list keeps shrinking after an element is dropped, and never shrinks below the range's minimum length.
- The configured `max_size` now reaches the generators. Ranges used to grow as if `max_size` were 99.
- The coverage percentage is now hits per run. A label counts at most once per run, and calling `cover` or `classify` several times in a run no longer lowers or raises other labels' percentages.
- Annotations appear in the order they were registered, and only the annotations of the reported input are shown.
- `forall_morph` with several morphs now replays and records regression entries, checks coverage and shrinks, like the other runners.
- Round-trip runners key their regression entries by the round-trip name, so two round trips sharing a file no longer replay each other's entries.
- String generators no longer add `" "` and `"\n"` as edge cases outside the character set.
- Generating a long list on JavaScript no longer overflows the stack.
- Failure reports show the structured list and tuple diff again, and strings are no longer escaped twice.
- A regression file that cannot be written is reported in the failure footnote instead of being ignored. Entries are appended instead of rewriting the file.

## [0.13.0] - 2026-11-19

### Changed

- The runner's bookkeeping functions are marked `@internal` and leave the HexDocs: `annotate.reset`, `annotate.current_annotations`, `annotate.current_footnotes`, and `coverage.reset`, `snapshot`, `shortfalls`, `actual_pct`, `hits_for`, `requirements_of`, `collected_of`, `first_shortfall`, `target_pct_of` with the `coverage.Snapshot` type. Properties record with `annotate`, `footnote`, `classify`, `cover` and `collect` as before; the runner reads and clears the buffers itself. Existing calls still compile.

### Added

- The release workflow now creates the GitHub Release and attaches the package tarball, `checksums.txt`, its cosign signature (`checksums.txt.sigstore.json`) and build provenance (`.intoto.jsonl`). See "Verifying releases" in the README.

## [0.12.0] - 2026-09-29

### Added

- `tree.lazy_shrinks(fn() -> List(a))`: a shrink stream whose elements are listed only when it is first forced, for custom generators whose shrink candidates are expensive to build.

### Changed

- Generating lists and strings is much faster. `list_of` built every drop-shrink candidate of every suffix of each generated list up front, so a list of length n cost O(n^2) work even when the property passed and shrinking never ran. The candidates are now built only when a failure is shrunk, in the same order as before. metamon's own test suite goes from 44 s to 5 s; in automata a property over strings of up to 200 characters that timed out at 10 times its runs now passes at 100 times in about 7 s. `tree.unfold` likewise expands a node only when its shrinks are forced.

## [0.11.0] - 2026-09-29

### Added

- `METAMON_RUNS_MULTIPLIER`: a positive integer in this environment variable multiplies the run count of every property, so a nightly job can run far more inputs than a pull request without editing tests. Unset, nothing changes; any other value stops the run with an error naming the variable.

## [0.10.0] - 2026-09-10

### Changed

- `gleam.toml` now declares `gleam = ">= 1.14.0"`, the oldest compiler that builds and tests the package unchanged; `gleam_stdlib` 1.0 already requires it. CI tests that floor on OTP 27 and 28, and the latest Gleam 1.x on OTP 29.

## [0.9.0] - 2026-05-20

### Changed

- `metamon/generator/range`: `range.constant`, `range.linear`, `range.linear_from`, and `range.exponential` now silently swap inverted `lo > hi` bounds instead of panicking. This matches the lenient convention `generator.float` already uses for its `(min, max)` arguments — a property-based testing surface should not pick whichever crash policy was wired into a particular constructor when both halves accept the same arithmetic. `range.linear_from` continues to panic when the supplied `origin` falls outside the (post-swap) `[lo, hi]` interval, because an out-of-range origin would emit values outside the documented bounds at small sizes; that diagnostic is preserved verbatim. (#89)

## [0.8.0] - 2026-05-10

### Tests

- New `test/config_boundary_test.gleam` module pins the validation
  contracts of every `with_*` config builder (`with_runs`,
  `with_max_size`, `with_shrink_limit`, `with_max_edges`,
  `with_regression_file`) and every `range` constructor
  (`singleton`, `constant`, `linear`, `linear_from`,
  `exponential`) for negative, zero, smallest-valid, very-large,
  inverted-bounds, and singleton-pair inputs. Centralising these
  cases in one module makes it obvious which builder × boundary
  pairs are pinned and prevents the per-builder leakage pattern
  that produced #35 and #52. (#83)
- New `test/json_schema_contract_test.gleam` module pins the JSON
  failure-report schema declared stable in README §JSON output.
  Triggers each public failure shape that emits JSON
  (`forall`, `forall_morph`, `forall_round_trip`) and asserts that
  every one of the 17 README-listed top-level keys is present, plus
  the documented value-type for `config_seed` / `runs_done` /
  `runs_total` / `shrinks_done` (Int), `shrink_capped` (Bool),
  `annotations` / `footnotes` (Array), and `coverage` (Object or
  null). Locks down the contract that downstream `jq` pipelines,
  GitHub Actions annotations, and LLM-driven analysis steps depend
  on. (#82)
- New `test/regression_robustness_test.gleam` module pins the
  deviation behaviour of `regression.parse` /
  `parse_with_version`: malformed TOML, truncated blocks,
  unknown future schema_version, malformed schema_version line,
  bad value types, missing required fields, CRLF line endings,
  UTF-8 BOM, large multi-block files, and duplicate keys in one
  block. Adds three PBT-style fuzz tests using metamon's own
  `string_printable_ascii` and `string_unicode` generators that
  assert "no panic" across 200 iterations each — the only public
  surface ingesting user-controlled file content gets the same
  fuzz discipline metamon applies to its other public surface.
  Companion to #58 (which pinned the format); #84 pins the
  format-deviation behaviour. (#84)

## [0.7.0] - 2026-05-11

### Documentation

- README adds a **"Case study: CRDT algebraic laws"** section between
  Stateful / model-based testing and Configuration. The case study
  shows how a single user-defined type (G-Counter) can be tested
  against three algebraic laws — idempotency, commutativity,
  associativity — using `metamon.forall`. Demonstrates the idiomatic
  fallback to `forall` when properties are n-ary equations that don't
  fit the unary `idempotency_of` / `commutativity_of` MR templates.
  The example pitches metamon as a natural fit for distributed-systems
  / state-replication library authors who reach for property-based
  testing first. The three test functions in the example are mirrored
  in `test/readme_test.gleam` so the sample cannot drift from the
  actual API. Table of contents updated to link the new section. (#79)

## [0.6.0] - 2026-05-09

### Documentation

- README's `## Round-trip variants` section now opens with a short
  "Tip — encoder / decoder libraries" callout that shows the canonical
  starter property for any package that owns a paired `encode` /
  `decode`. The callout is intentionally a copy-pasteable
  `forall_round_trip` snippet so codec authors see the recipe before
  diving into the partial / custom-equality variants. (#75)

### Added

- Property-based self-tests in
  `test/metamon_self_property_test.gleam` that exercise `transform`,
  `relation`, and `generator` laws against metamon-generated inputs
  rather than the point fixtures the existing per-feature test files
  use. Highlights: `transform.then` is associative with `identity` as
  a two-sided neutral and `repeat(t, n)` equals n compositions;
  `relation.and` / `or` / `invert` match the corresponding boolean
  operations and `invert ∘ invert == identity`; `relation.equal` is
  reflexive and symmetric; `relation.permutation_of` and
  `subset_of` hold on every list compared with itself and on the
  reverse pair; `generator.non_negative_int` / `positive_int` /
  `negative_int` / `byte` produce values in their documented ranges;
  `generator.list_of(_, range.constant(0, n))` produces lists of
  length in `[0, n]` and `non_empty_list_of` always produces at
  least one element.

## [0.5.0] - 2026-05-07

### Fixed
- `metamon.forall_morphs([], ...)` and `metamon.forall_morph_n` /
  `forall_morph_n_with` with an empty `transforms` list no longer pass
  vacuously. The runner panics with a structured "empty MR list /
  empty transforms list (vacuous test)" message that points users at
  `forall(...)` for the no-MR case. This matches the existing
  empty-list rejection in `frequency` / `one_of` / `element_of`. (#50)
- `metamon/stateful.run(model, real, [])` no longer returns
  `Passed(ran: 0, skipped: 0)` silently. The function panics with a
  structured "empty commands list (vacuous test)" message that points
  users at `forall(...)` for the non-stateful case. The companion
  `assert_passed` panics with the same message when handed an
  `Outcome` with `ran == 0 && skipped == 0`, so a vacuous outcome
  produced by other means still surfaces. Companion to #50. (#54)
- `metamon/stateful.assert_passed` panics when handed an `Outcome`
  with `ran == 0 && skipped > 0` — i.e. every command's
  `precondition` returned `False` for the model the runner walked.
  The message names the API and the skipped count and asks the
  caller to adjust preconditions or the initial model so at least
  one command fires; silently passing previously hid precondition /
  initial-model bugs (model never advanced, `precondition` always
  returned `False`, etc.). Companion to #54. (#55)
- `metamon/coverage.cover` validates `target_pct` at the call site
  and panics with `"metamon.coverage.cover: target_pct must be in
  [0.0, 100.0] (got <value>)"` for values outside that range or for
  `NaN`. Out-of-range targets previously slid through and turned a
  copy-paste typo (`50.0` → `500.0`) into a confusing coverage
  shortfall on every run. The companion `cover_at_least` rejects
  negative `min_hits` with a similar structured message. Same
  "fail visibly on misconfiguration" stance as `relation.approximately`
  (#34) and `Range.linear_from` (#35). (#52)

### Changed
- **Breaking:** `generator.frequency` now panics with a structured
  message (`"metamon.frequency: weight must be >= 1 (got <w> at
  position <n>)"`) when any pair carries a weight of `0` or a
  negative weight. The previous behaviour silently coerced
  `weight < 1` to `1`, so `frequency([(0, gen_a), (1, gen_b)])`
  was a 50/50 split rather than the intended "always pick `gen_b`",
  and a `weight = max(0, computed)` defensive pattern lost its
  safety net. Test authors who used `weight = 0` to keep a
  placeholder slot must now drop the entry instead. (#48)

### Added
- Regression-file format gains a `schema_version = 1` header line.
  Newly written files always carry the header; legacy v0 files
  (without the header) are still accepted by the parser. A future
  schema bump (v2+) is rejected with a structured `ParseError`
  (`UnsupportedSchemaVersion` / `MalformedSchemaVersion`) returned
  from a new `regression.parse_with_version/1`. The lenient
  `regression.parse/1` used by the runner returns `[]` (skip replay)
  on version mismatch instead of aborting the run, so a stale
  checked-in regression file from a newer metamon does not break a
  downgrade. The schema is documented in the
  `metamon/internal/regression` module docstring; the
  `with_regression_file` config builder docstring points at it and
  spells out the concurrency contract (each call reads-appends-writes
  the file, so parallel workers should split paths). (#58)
- `generator.map7`, `generator.map8`, `generator.tuple6`,
  `generator.tuple7`, and `generator.tuple8` extend the existing
  applicative-map / tupling family up to arity eight. Records with
  six to eight fields (HTTP `Request`, multipart `Part`, OpenAPI
  `Operation`, etc.) can now be built with a single applicative
  composition that preserves integrated shrinking, instead of the
  `bind`-based workaround whose shallow-shrinking caveat is
  documented in the Limitations section. Stops at eight because
  arity nine is comfortably above every record in the audited
  workload; reach for nested `map2` / `bind` (and accept the caveat)
  for higher arities. (#57)
- `metamon.forall_round_trip_partial` and
  `forall_round_trip_partial_with` now register an automatic
  `coverage.cover_at_least(1, "encoder_accepted", ...)` requirement
  for each input. When the user's encoder rejects every input the
  generator produces, the runner panics with a structured "coverage
  shortfall" message naming the `encoder_accepted` label, instead of
  passing silently as `100 / 100`. This catches the #28 follow-up
  foot-gun (a generator-vs-encoder mismatch produces a green test
  with zero round-trips actually exercised). Callers who need a
  stricter floor (e.g. "≥ 50% of inputs must round-trip") can stack
  a `coverage.cover(50.0, "encoder_accepted", ...)` call inside their
  own property body — coverage labels accumulate. (#49)
- `command.no_precondition` is a clearer-named synonym for
  `command.always`. The "no precondition" reading matches the
  constructor's actual contract (the precondition arm is `fn(_m) {
  True }`); "always" reads as "always runs", which overstates the
  guarantee — the command's `run` step can still return `Error`,
  halting the sequence. `command.always` is kept as a non-deprecated
  alias so existing call sites continue to compile. Prefer
  `no_precondition` in new code. (#56)
- `relation.set_subset_of()` is a set-semantics counterpart to
  `relation.subset_of()` (which is multiset). `set_subset_of([1, 1],
  [1])` is `True`; `subset_of([1, 1], [1])` remains `False`. The
  multiset version's docstring is rewritten to make the multiset
  contract explicit and to point at `set_subset_of` for the
  alternative; the README modules table tags both with `(multiset)`
  / `(set)` so readers don't have to guess. Reach for `set_subset_of`
  on header-style lists where presence matters but count does not;
  reach for `subset_of` (multiset) when matching with multiplicity is
  the intent. (#53)
- `generator.float_special()` and `generator.float_special_edges()`
  expose the IEEE 754 special-value edges that the regular
  `generator.float(lo, hi)` never emits: `NaN`, `+Infinity`,
  `-Infinity`, the smallest positive denormal, the largest finite
  double, and the anchors `0.0`, `-0.0`, `1.0`. Codec / serialisation
  properties that need to exercise these edges (`NaN != NaN`
  breaking round-trips, `Infinity` formatting issues, `-0.0`
  round-trip drift) can use the new generator directly or splice
  `float_special_edges()` into an existing range generator via
  `with_examples`. The `float/2` docstring now states explicitly
  that it is finite-only and points at `float_special` for IEEE
  edges.

  Target asymmetry: on JavaScript the non-finite slots return
  genuine `NaN` / `±Infinity` via `Number.{NaN, POSITIVE_INFINITY,
  NEGATIVE_INFINITY}`. On the BEAM they return finite sentinels
  (largest finite double, signed for `-Infinity`) because the
  standard `<<F/float>>` pattern, `binary_to_term/1` with
  NEW_FLOAT_EXT, and `binary_to_float/1` all reject non-finite IEEE
  754 bit patterns — there is no portable way to construct NaN /
  ±Infinity from pure Erlang. Properties that strictly require
  genuine non-finite inputs must run on the JavaScript target.
  (#51)

### Documentation
- `generator.unicode_codepoint` and `generator.string_unicode`
  docstrings now spell out the surrogate exclusion: lone surrogates
  (`0xD800–0xDFFF`) and other malformed UTF-8 byte sequences are not
  reachable through these generators because Gleam strings are UTF-8.
  A parser-hardening property that must accept or reject malformed
  UTF-8 input has to drop down to `bit_array(byte_len)` and operate
  at the byte level. The docstrings also note the absence of a
  built-in NFC-vs-NFD normalisation bias — equivalent codepoint
  sequences (`"é"` as `U+00E9` vs `U+0065 U+0301`) are sampled
  independently. README §3.0 carries the same note in one paragraph.
  (#59)
- `metamon.seed/1` (and the underlying `metamon/generator/seed.seed`)
  docstring now describes the full normalisation: the integer is
  masked to a 32-bit non-negative window, and a masked-to-zero value
  is silently replaced with `0xDEADBEEF` because the xorshift family
  has `0` as a fixed point. Failure-report headers annotate the
  canonical state with the original input when normalisation kicked
  in (e.g. `config seed: 3735928559 (originally seed(0))`), so a
  user who pins `seed(0)` in source can map the report back to that
  source line. The seed module also exposes a new `original_input/1`
  accessor returning `Option(Int)` for downstream tools that want
  the user-visible value. The JSON failure report gains a matching
  `config_seed_original` field. (#47)

## [0.4.0] - 2026-05-07

### Documentation
- README §2.2.1 (new) walks through round-trip recipes for codecs
  whose `encode` / `decode` types don't line up with the
  `forall_round_trip` happy path: partial encoders
  (`forall_round_trip_partial`) and source types whose decoded form
  needs a custom equality (`forall_round_trip_under`). Both snippets
  are exercised by `gleam test` via `test/readme_test.gleam` and
  cannot drift out of sync with the API. (#32)
- README *Limitations* section restructured: each caveat now carries
  an explicit **What you'll observe** narrative and a
  **Workaround** entry, and the section gains coverage of two
  caveats that previously had no doc anchor: `generator.filter` panics
  after 100 consecutive rejections, and `with_examples` accumulates
  without deduplication. The five existing caveats (`Transform(a)`
  type, `Relation(b)` arity, `bind` shrink shallowness, `recursive`
  branch-swap, JS parallel runner state) were rewritten in the same
  format. (#36)

### Added
- `generator.bit_array_unaligned(bit_len)` produces a `BitArray` whose
  total length in bits is in the configured range and may be sub-byte
  (i.e. not a multiple of 8). Use it to fuzz code paths that take an
  arbitrary `BitArray`: codec internals, length-prefixed framing,
  bignum bit walks, and parsers that must reject (or handle) sub-byte
  tails. The byte-aligned `bit_array(byte_len)` remains the right
  default for byte-oriented properties. (#31)
- `metamon.forall_round_trip_under` and
  `forall_round_trip_under_with` accept a caller-supplied
  `Relation(a)` instead of structural `==` for the round-trip
  comparison. Use this when the source type has an opaque or
  normalising shape (multipart `Part` with re-derived caches, MIME
  types whose essence lowercases, etc.). Compose with
  `relation.equivalent_under(via, name)` to compare on a projection.
  (#29)
- `metamon.forall_round_trip_partial` and
  `forall_round_trip_partial_with` for codecs whose encoder is partial
  (`encode: fn(a) -> Result(b, e)`). Inputs the encoder rejects with
  `Error(_)` are treated as out of scope and skipped — the property is
  vacuously satisfied for them. Use this when wrapping codecs with
  structural preconditions (byte-alignment requirements, value-range
  checks, hrp / version constraints) without the boilerplate
  `let assert Ok(s) = encode(...)` shim. (#28)

### Changed
- **Breaking:** `relation.approximately(epsilon)` now panics at
  construction when `epsilon < 0.0`. The previous behaviour silently
  produced a degenerate "always false" relation that broke reflexivity
  (a value was no longer "approximately equal" to itself), which is
  almost always a sign mistake on the caller's part. Failing visibly
  matches the project's posture for malformed numeric inputs in
  `Range.constant` / `Range.linear`. (#34)
- **Breaking:** `Range.linear_from(origin, lo, hi)` now panics at
  construction when `origin` lies outside `[lo, hi]`. The previous
  behaviour silently emitted `origin` (and only `origin`) at small
  sizes — for `linear_from(100, 0, 10)`, every value generated at
  `size = 0` was `100`, outside the documented `[0, 10]` interval.
  This matched neither `Range.linear`'s automatic in-bounds origin
  selection nor the `Range` contract that values stay inside the
  configured interval. Failing visibly catches the misuse early. (#35)
- **Breaking:** `generator.string_ascii(len)` now samples the full
  ASCII range (`0x00`..`0x7F`) at random, including control bytes
  (`0x00`..`0x1F`, `0x7F`). Previously the random sampler used
  `ascii_printable` (`0x20`..`0x7E`) and control characters were
  reachable only via curated edges — properties fuzzing parsers that
  must handle control bytes never explored those branches. Reach for
  `string_printable_ascii` if your property depends on printable-only
  input. (#33)
- **Breaking:** parameter renames on the BitArray generators to
  disambiguate the unit:
  - `generator.bit_array(len)` → `generator.bit_array(byte_len)`
  - `generator.bit_array_printable(len)` → `generator.bit_array_printable(byte_len)`
  - `generator.bit_array_utf8(len)` → `generator.bit_array_utf8(codepoint_len)`
  Positional callers are unaffected; only call sites that used the
  labelled form (`bit_array(len: ...)`) need updating. The new names
  make the unit obvious at the call site. (#30)

## [0.3.0] - 2026-05-06

### Added
- `metamon.forall_round_trip` and `metamon.forall_round_trip_with`
  runners for the `decode(encode(x)) == Ok(x)` shape. Failure reports
  include the header `round_trip[<name>]` so the panic message
  identifies which round-trip broke; the underlying machinery is the
  same as `forall`, including shrinking of the source input. (#18)
- `metamon.forall_observable` and `metamon.forall_observable_with`
  runners. The predicate returns `#(observation, holds)`; the
  observation is rendered into the failure report under the label
  `predicate value`, removing the manual
  `annotate.annotate_value` instrumentation step that asymmetric
  with `forall_morph`'s built-in source/follow-up rendering. (#17)
- `generator.element_of(values)` — shortcut for
  `one_of(list.map(values, return))`. Panics on an empty list,
  mirroring `one_of([])`. Every value becomes an edge. (#16)
- Character-class string shortcuts: `generator.string_alpha`,
  `string_alphanumeric`, `string_digit`, and
  `string_printable_ascii`. The last differs from `string_ascii` by
  skipping the curated edge cases that include `\t` and `\n`. (#15)
- `BitArray` generator shortcuts: `generator.bit_array_printable`
  (every byte in `0x20`..`0x7E`) and `generator.bit_array_utf8`
  (`len` is the codepoint count, not the byte count). (#15)

### Documentation
- README §4.2 now documents the four domain-specific relation
  combinators with worked examples: `relation.approximately`,
  `permutation_of`, `subset_of`, `monotone`. (#19)
- README §2.2 (round-trip) rewritten on top of `forall_round_trip`;
  the older two `forall`-based round-trip examples are removed in
  favour of the named-header runner. (#18)
- README §1.1 (new) walks through `forall_observable` for properties
  whose branch hinges on an intermediate value. (#17)
- README §3.0 shortcut catalog extended with the new string and
  bit_array generators; existing `ascii_*` family cross-referenced
  for single-character generators. (#15)
- README §Install gets a new "Dependency footprint" subsection
  explaining when `simplifile` and `gleam_json` are reached and the
  trade-off behind metamon's single-package shape. (#20)

## [0.2.0] - 2026-05-06

### Fixed
- `generator.string`, `generator.string_ascii`, `generator.string_unicode`,
  and `generator.list_of` now filter their curated edge values by the
  user-supplied length `Range`. Previously, edges were appended
  unconditionally, so `string_ascii(range.constant(5, 8))` emitted `""`,
  `" "`, `"OAuth2Token"` (length 11) and other lengths outside the
  documented window — a property assuming `5 <= len(s) <= 8` could fail
  spuriously on the very first edge run. The string variants additionally
  dedupe their per-layer edge list (`""` no longer appears multiple
  times within a single source). (#3)

### Added
- `metamon.with_runs_or_panic`, `with_max_size_or_panic`,
  `with_shrink_limit_or_panic`, `with_max_edges_or_panic`, and
  `with_regression_file_or_panic` panic-on-error variants of the
  validating config builders. Use in test code where the bound is a
  literal and the `let assert Ok(c) = ...` arm is dead code; the
  validating variants are still the right choice when the value
  comes from disk, env vars, or a CLI flag. The panic message
  carries the structured `ConfigError` so misuse is still legible.
  (#6)

### Changed
- **BREAKING** `metamon/generator/range`: `range.constant`, `range.linear`,
  `range.linear_from`, and `range.exponential` now panic at construction
  when `lo > hi` instead of silently swapping the bounds. An inverted pair
  is almost always a bug (swapped arguments), so failing visibly catches
  it earlier than a normalisation that the README never documented. Match
  metamon's existing "fail visibly on misconfiguration" stance (`with_runs(0)`
  errors, `filter` panics when the predicate rejects everything). (#7)
- **BREAKING** `metamon.commutativity_of` no longer takes the `of:` parameter.
  The argument was never read by the body — the swap transform and structural
  equality are independent of the supplied function — and forced callers to
  thread the operator twice (once into the template, once into `forall_morph`).
  Drop `of:` at the call site:
  ```gleam
  // before
  let mr = metamon.commutativity_of(name: "add_commutative", of: add)
  // after
  let mr = metamon.commutativity_of(name: "add_commutative")
  ```
  (#5)

## [0.1.0] - 2026-05-06

Initial public release.

### Added

#### Property-based testing
- `metamon.forall` / `metamon.forall_with` — single-input predicate
  search with deterministic seeding.
- `metamon/generator` — opaque `Generator(a)` with full applicative
  combinators (`map`, `bind`, `map2`..`map6`, `tuple2`..`tuple5`,
  `one_of`, `frequency`, `sized`, `resize`, `scale`, `filter`,
  `recursive`).
- Standard generators: `int(Range)`, `float`, `bool`,
  `non_negative_int`, `positive_int`, `negative_int`, `byte`,
  `bit_array`, `ascii_*`, `unicode_codepoint`, `string*`, `list_of`,
  `non_empty_list_of`, `dict_of`, `set_of`, `option_of`, `result_of`.
- Edge values: every standard generator carries a curated boundary
  set that the runner consumes before random sampling. Users add
  their own with `with_examples` / `add_edges`.
- Range-based size scaling: `singleton`, `constant`, `linear`,
  `linear_from`, `exponential` (Hedgehog-style).

#### Metamorphic testing
- `metamon.forall_morph` / `forall_morph_with` / `forall_morphs` —
  binary metamorphic relations.
- `metamon.forall_morph_n` / `forall_morph_n_with` —
  N-ary metamorphic relations across many follow-up outputs.
- `metamon.assert_morph` — single-input MR for regression tests.
- MR templates: `idempotency_of`, `invariant_under`,
  `equivariant_under`, `commutativity_of`.
- `metamon/transform` (with `list` / `string` / `dict` sub-modules):
  named, deterministic input transforms with `then`, `repeat`,
  `rename`, `constant`.
- `metamon/relation`: named binary predicates (`equal`, `not_equal`,
  `equivalent_under`, `approximately`, `permutation_of`,
  `subset_of`, `monotone`, `implies`, `and`, `or`, `invert`) and
  N-ary relations (`RelationN`, `all_equal`, `pairwise`).

#### Stateful / model-based testing
- `metamon/command` — `Command(model, real)` type and constructors.
- `metamon/stateful` — `run(initial_model, initial_real, commands)`
  with `Outcome(model)` (`Passed` / `Failed`) and `assert_passed`.

#### Failure reporting
- Multi-line text output with shrunk source/follow-up inputs and
  outputs, structural diff, transform/relation names, configured
  seed, and a paste-ready `assert_morph` reproduce block.
- Single-line JSON output via
  `metamon.with_output_format(config.Json)` with a stable schema
  for CI dashboards and LLM analysis.
- `metamon/diff` — structural diff (`Same`/`Differ`/`ListDiff`/
  `TupleDiff`/`StringDiff`) used by the failure formatter.
- `metamon/annotate` — `annotate`, `annotate_value`, `footnote` for
  per-property context that is invisible on success and shown on
  failure.

#### Coverage
- `metamon/coverage` — `classify`, `cover` (percentage),
  `cover_at_least` (absolute count), `classify_in_bucket` (mutually
  exclusive grouping), `collect`. Coverage shortfalls fail the
  property even when every individual run passed.

#### Configuration & determinism
- xorshift32 PRNG (`metamon/generator/seed`) with `split` for
  bit-identical streams on BEAM and JavaScript targets.
- `metamon/config`: opaque `Config` with `with_runs`, `with_seed`,
  `with_max_size`, `with_shrink_limit`, `with_max_edges`,
  `with_regression_file`, `with_diff_enabled`, `with_output_format`.
  Validators return `Result(Config, ConfigError)` instead of
  silently falling back to defaults.

#### Regression file
- `metamon.with_regression_file(path)` — failures are appended to a
  TOML log keyed by `(seed, run_index, size, edge_index)` and
  replayed at the start of subsequent runs before any random
  generation.

### Notes

- Runtime dependencies: `gleam_stdlib`, `gleam_json`, `simplifile`.
  No external property-based testing library is wrapped; everything
  (`Seed`, `Tree`, `Range`, `Generator`, shrink, runner) is
  implemented inside metamon.
- Targets: Erlang/OTP 27 and 28 on BEAM; Node 22 and 24 on
  JavaScript. CI runs both matrices on every push.
- See `Limitations` in the README for known scope cuts (no
  type-changing input transforms, no heterogeneous relations,
  shallow `bind` / `recursive` shrinks).

[0.1.0]: https://github.com/nao1215/metamon/releases/tag/v0.1.0
