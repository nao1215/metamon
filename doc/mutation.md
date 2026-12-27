# Mutation testing

`gleam run -m metamon/mutation` changes one operator, `!` or boolean literal in a module under `src/` at a time and runs the tests in a copy of the project. A mutant the tests still pass with has survived: the behaviour it changed is not checked by any test.

Add metamon as a dev dependency and run it from the project root. It runs on the Erlang target and needs `erl` and `timeout` from GNU coreutils (`gtimeout` on macOS).

## What changes

- `==` and `!=` swapped, `<` and `<=`, `>` and `>=` moved across the boundary, for integers and floats
- `&&` and `||` swapped, `!` dropped, `True` and `False` swapped
- `+` and `-` swapped, `*` and `/` swapped, `%` changed to `*`, for integers and floats

Pipes, string concatenation, patterns, strings and bit array options are left alone.

## How a mutant runs

`run` first compiles the mutants together. In each copy it rewrites every mutated expression as a call to a small function at the end of the module. That function runs the mutant when its number is the active one and the original code otherwise. Every expression stays on its line, except that a guard over several lines is written on its first line, and one `gleam build` per copy holds every mutant, so a mutant needs no compiler run of its own. A test run gets the number of its mutant in the `METAMON_SCHEMA_ACTIVE` variable. A guard cannot call a function, so a `case` with a mutant in a guard reads the number once and its guards compare with it.

Some mutants are still compiled one at a time, after the others, each with its own `gleam build`:

- a mutant that changes the whole expression of an `assert`, or a `True` or `False` directly inside it, because a failed `assert` reports them
- outside a guard, an `&&` that is the first operand of another `&&` and an `||` whose first operand is another `||`, because the mutant moves an operand, so that `a && b && c` with the first operator changed reads as `a || { b && c }`
- a mutant in a guard that holds a comment, a string and a line break, or more than 12 mutants
- a division, a remainder or a multiplication whose first operand runs code or does arithmetic on floats, such as `f(a) / b` or `{ a -. b } /. c`, because before Gleam 1.18 a division ran its second operand first
- outside a guard, an operator without a space on each side
- every mutant of a module that has `metamon_schema_` outside a comment
- a mutant on a line that the compiler rejects when the mutants are compiled together
- the mutants of a module after its first 5000, because the compiler needs about 50 MiB more for every 1000 mutants in one module

When the tests fail with the mutants compiled together, or the project has an Erlang module named `metamon_schema_ffi`, every mutant is compiled alone. The output says how many mutants were compiled together and how many are left to compile one at a time.

A test that reads the modules under `src/` as text reads them with the mutants compiled together, and sees the added functions.

Before the first mutant, `run` runs each test function alone with the lines of every module under `src/` counted, and records which tests reach which line, how long each took, how many reductions it took, and which tests are open. An open test does more than compute: it draws a random seed, reads a clock or a file, sends a message, starts a process or uses state that other tests share. Every other test gives the same result whenever it runs the same code. The copies of the project share this work, one part each. Then each copy takes the next mutant whenever it is free, and for each mutant:

1. A mutant that is compiled alone is written into its module, and the copy is compiled with `gleam build`. The other mutants are in the copy already.
2. The tests that reach the mutated line run in a fresh `erl`, fastest first, and the run stops at the first test that fails. For a mutant that is compiled together with the others, the tests before the first open one run in an `erl` that the copy keeps running for all of its mutants, and only when they pass do the others run in a fresh one. A test that only computes leaves nothing behind, so it gives the same result there as in a fresh `erl`. Every test is watched as it runs there. When a mutant makes one do more than compute, or make an atom, that `erl` ends and a fresh one runs the tests again, so what that test did happens twice. A fresh one also runs them again when a test ran past its time there, since a test can be slower in an `erl` that stays. A test that fails the second time because of what it left the first time, such as a directory it made, kills the mutant. It also ends after a test that took much memory, since the tests after it would run slower, and the next mutant starts another. The `erl` that stays has every module of the project loaded, so a test that asks whether a module is loaded, or whether an atom exists that only a module it does not call names, can get another answer there. A copy whose package reaches a mutated expression while it starts, or while a module is loaded, keeps no `erl`, because a fresh one has the number of its mutant by then. An open test that fails, here or in the next step, runs once more alone in another fresh `erl`, and the mutant is killed when it fails again. A test that only fails after other tests, or because the copies of the project use the same file outside it at the same time, does not count.
3. When they pass, the other tests that enter the mutated function and every open test run in another fresh `erl`, in the order of the suite, and then the open tests run two more times. The mutant lives when all of them pass every time. A test left out here never enters the mutated function and only computes, so it passes with the mutant as it does without it.

A mutant that makes a test run without end has timed out, and `run` does not wait for a clock to say so. The map holds how many reductions each test took. The Erlang runtime counts the work of a process in reductions, about one for each function call, so a test that only computes takes as many on a busy CI runner as on an idle laptop. With a mutant, a test is stopped once it has taken a hundred times its reductions and at least a hundred million, which a loop reaches in a tenth of a second to a few seconds. The `erl` that stays answers for such a test too, since it counts the same reductions as a fresh one.

A test that waits for a message or a timer takes no reductions while it waits, so the clock stops it. After four times as long as it took alone, and at least two seconds, a test that has taken fewer reductions than it took alone stops the run. It then runs alone, and the mutant has timed out when it still waits after a hundred times as long as it took, and at least ten seconds. A test that is past that time and has taken more reductions is still computing, so it runs on until it ends, until it has taken a hundred times its reductions, or until a hundred times as long as it took, at most the 50 seconds that `gleam test` gives a test.

The whole suite, `gleam test --target erlang`, decides instead, up to three times, when the tests cannot stand in for it:

- the project is built with a Gleam older than 1.19, whose lines are not those of the source
- a test fails when it runs alone, a test is an eunit generator (`_test_`), the open tests fail when they run without the others, or `main` in `test/PACKAGE_test.gleam` does more than call `gleeunit.main`; the output says which
- no line of the mutated function is counted, or it ran before the first test, as the package started
- the tests of the mutant take so long that the suite could run out of time
- an open test fails and then passes alone

On a line that spans several lines the runtime counts the line the expression starts on, so a mutant on a line that is not counted takes the tests of the counted line before it. When the tests cannot be mapped at all, every mutant runs the whole suite and the output says why.

On a terminal, each mutant prints one mark when it finishes: `.` killed, `L` lived, `T` timed out and `x` did not compile, colored unless `NO_COLOR` is set, and the survivors are listed at the end. Elsewhere, such as in CI, each mutant prints one line.

```text
19 mutants in 2 modules
compiled 19 of 19 mutants together, 0 left to compile one at a time
mapped 1017 tests to the lines they reach in 102s
...................
decided 19 by the tests that reach the mutant, 0 by every test that could notice it, 0 by a test that never ends and 0 by the whole suite
score 100.0%: 19 killed, 0 lived, 0 timed out, 0 did not compile
```

## Commands

```sh
gleam run -m metamon/mutation -- run [--workers N] [--shard K/N] [--exclude FILE]... [FILE]...
gleam run -m metamon/mutation -- list [--shard K/N] [--exclude FILE]... [FILE]...
gleam run -m metamon/mutation -- merge FILE...
gleam run -m metamon/mutation -- baseline
gleam run -m metamon/mutation -- gate
gleam run -m metamon/mutation -- doc-check
gleam run -m metamon/mutation -- coverage [--e2e COMMAND]...
```

- `run` mutates the given modules, or every module, in `N` copies of the project (default 4) and writes `build/mutation/results.json`. `--exclude` leaves a module out, such as a generated table.
- `--shard K/N` runs part `K` of `N`: every `N`-th mutant, starting at the `K`-th.
- `list` prints the mutants without running them.
- `merge` joins the results files of parts 1 to `N` of one run into `build/mutation/results.json`, so that `gate` and `baseline` can use them. It fails when a part is missing or appears twice, or when the files come from different modules.
- `baseline` copies a run over every module that was not excluded to `doc/mutation/baseline.json`. When `doc/testing.md` has `<!-- mutation:start -->` and `<!-- mutation:end -->`, it also writes the table of killed and lived mutants per module between them.
- `gate` exits with 1 when a mutant lives that the baseline does not list.
- `doc-check` exits with 1 when the table in `doc/testing.md` does not match the baseline.
- `coverage` runs the tests with every module under `src/` measured and writes the lines they reach to `build/coverage/lcov.info`. `--e2e` adds the lines that an end-to-end suite reaches. See [Line coverage](#line-coverage).

The score is (killed + timed out) / (killed + timed out + lived); a mutant that does not compile is not counted. It is shown to a tenth of a percent and is 100.0% only when no mutant lives, so 1999 killed and 1 lived is 99.9%.

## Survivors and the gate

Some survivors cannot be killed, because the change gives the same output (`x < 0` and `x <= 0` where `x` is never 0). Recording them in the baseline lets a pull request mutate only the modules it changes and still fail on a new survivor. A survivor is matched by module, function, mutator, line text and its column in that text, so moving code to another line does not make it new.

A property test draws new inputs on each run, so a survivor runs the open tests two more times and counts only when it lives every time. A run of the whole suite may take four times as long as the tests take without a mutation, and at least a minute; a mutant that runs longer counts as timed out.

Each copy is compiled with `gleam build` first, and then each test run has `+hmax 33554432 +hmaxib true` added to `ERL_ZFLAGS`, so a process that grows past 256 MiB, binaries included, is killed and the mutant counts as killed. Without the limit, a mutant that makes a test allocate without end can fill the memory of a CI runner before the timeout ends it. A test process that recurses without end still grows to about 3.5 GB before the kill. The compiler runs without the limit, because it needs more than 256 MiB for a large module. If a test needs more than 256 MiB in one process, the run without a mutation fails and the output says so.

## Line coverage

A mutant on a line that no test reaches always survives, so line coverage shows where the survivors will be before a long run. `coverage` builds the project with `gleam build --target erlang` and measures it with Erlang's `cover` in a fresh `erl`: it measures every module under `src/`, starts the package's applications and runs every module under `test/` with eunit as `gleam test` does, and writes `build/coverage/lcov.info`. It exits with 1 when a test fails, and with 2, leaving `lcov.info` as it was, when the measuring fails. A module that `cover` cannot measure is named on standard error. The line numbers are those of the Gleam source, so the file works with any tool that reads LCOV, such as [octocov](https://github.com/k1LoW/octocov):

```yaml
# .octocov.yml
coverage:
  paths:
    - build/coverage/lcov.info
```

It needs Gleam 1.19 or later: older compilers wrote Erlang source, and `cover` reported the lines of that source instead. Only the Erlang target is measured. Code that runs only on JavaScript, an `@external` function's Erlang or JavaScript module, and a program that a test starts in another process are not counted; for a program started by an end-to-end suite, use `--e2e`. The line that declares a function with an Erlang `@external` is left out, because a call to it goes straight to the Erlang function.

Measured code runs several times slower, so each test gets 500 seconds instead of the 50 that `gleam test` gives it.

### End-to-end suites

An end-to-end suite that runs a program's escript starts it in processes of its own, which the tests do not measure. `--e2e COMMAND` counts those runs too:

```sh
gleam run -m metamon/mutation -- coverage --e2e 'OASPEC_BIN="$METAMON_COVERAGE_ESCRIPT" atago run ./e2e'
```

Before the command runs, `coverage` compiles the package once into `build/coverage/e2e/` with its lines counted and writes an escript, `build/coverage/e2e/bin/PACKAGE`, that runs the package's `main` from those modules as `gleam run` does. The command runs in `sh` with the path of that escript in `METAMON_COVERAGE_ESCRIPT`, so the suite must take the program's path from a variable. The escript runs directly or with `escript`. Each run writes the counts of its lines before it exits, and `coverage` adds them to the counts of the tests. The compiled copy replaces every call to `erlang:halt` or `init:stop` in the package's modules, its Erlang files included, so that the counts are written first; a run that ends in a dependency's call to halt writes no counts. A run starts about as fast as the real escript; on a runtime without native coverage, `cover` measures the modules on every start, which takes seconds. `coverage` exits with 1 when a command fails, and `--e2e` can be given more than once.

## On pull requests

[`.github/workflows/mutation.yml`](https://github.com/nao1215/metamon/blob/main/.github/workflows/mutation.yml) in this repository mutates the modules a pull request or push changes, runs `gate`, and mutates every module once a week. It can be copied as is.

## Splitting a long run

A project with thousands of mutants can take longer than a CI job may run. Split the weekly run over a matrix with `--shard` and join the parts in one more job:

```yaml
jobs:
  part:
    runs-on: ubuntu-latest
    timeout-minutes: 120
    strategy:
      fail-fast: false
      matrix:
        part: [1, 2, 3, 4]
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - uses: erlef/setup-beam@54075bcc5e249e4758d363f27d099f55d843f124 # v1.24.1
        with:
          otp-version: "29"
          gleam-version: "1.x"
      - run: gleam run -m metamon/mutation -- run --workers 4 --shard ${{ matrix.part }}/4
      - uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2
        with:
          name: mutation-${{ matrix.part }}
          path: build/mutation/results.json
  merge:
    needs: part
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - uses: erlef/setup-beam@54075bcc5e249e4758d363f27d099f55d843f124 # v1.24.1
        with:
          otp-version: "29"
          gleam-version: "1.x"
      - uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8.0.2
        with:
          pattern: mutation-*
          path: parts
      - run: gleam run -m metamon/mutation -- merge parts/*/results.json
      - run: gleam run -m metamon/mutation -- gate
      - uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9 # v7.0.2
        with:
          name: mutation-results
          path: build/mutation/results.json
```

Each part gets a share of every module, so the parts take about the same time. To record a new baseline from CI, download `mutation-results` to `build/mutation/results.json` and run `baseline`. A machine under heavy load can fail an unrelated test and count a mutant as killed, so a baseline made on CI is the more reliable one.
