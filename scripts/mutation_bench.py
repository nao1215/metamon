#!/usr/bin/env python3
"""Time a mutation run and show where the time goes.

Writes a project to build/mutation-bench/ and runs
`gleam run -m metamon/mutation -- run` in it. The project has four kinds of
functions, so that a run takes each way a mutant can go:

    tested by tests that only compute       killed in the resident runtime
    tested by a test that draws a number    killed in a fresh runtime
    not tested                              lives
    `a && b && c`                           the first `&&` is compiled alone

    gleam build --target erlang
    python3 scripts/mutation_bench.py                  # 40 functions, 2 workers
    python3 scripts/mutation_bench.py --functions 200 --workers 4
    python3 scripts/mutation_bench.py --way fresh      # a fresh runtime per run
    python3 scripts/mutation_bench.py --way both       # compare the two ways

It prints the time of the parts a run is made of (starting `erl`, a
`gleam build` with nothing to compile, `gleam test`), then the time of each
phase of the run. `--way both` runs every run of tests both ways and fails
when the resident runtime gives another answer than a fresh one. `--project DIR` uses the project in DIR, which must
depend on this checkout of metamon, in place of the generated one.

Needs `gleam`, `erl` and `timeout` (GNU coreutils). `gleam clean` removes
build/mutation-bench/.
"""

from __future__ import annotations

import argparse
import pathlib
import re
import statistics
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
WORK = ROOT / "build" / "mutation-bench"

MANIFEST = """name = "bench_subject"
version = "1.0.0"

[dependencies]
gleam_stdlib = ">= 0.44.0 and < 2.0.0"
metamon = {{ path = "{metamon}" }}

[dev-dependencies]
gleeunit = ">= 1.0.0 and < 2.0.0"
"""

# Three mutants, killed by a test that only computes.
COMPUTED = """
pub fn between{n}(value: Int) -> Bool {{
  value >= {n} && value < {n} + 10
}}
"""

COMPUTED_TEST = """
pub fn between{n}_test() {{
  assert !bench_subject.between{n}({n} - 1)
  assert bench_subject.between{n}({n})
  assert bench_subject.between{n}({n} + 9)
  assert !bench_subject.between{n}({n} + 10)
}}
"""

# One mutant, killed by a test that draws a number.
DRAWN = """
pub fn shift{n}(value: Int) -> Int {{
  value + {n} + 1
}}
"""

DRAWN_TEST = """
pub fn shift{n}_test() {{
  let drawn = int.random(100)
  assert bench_subject.shift{n}(drawn) == drawn + {n} + 1
}}
"""

# One mutant that no test reaches.
SPARE = """
pub fn spare{n}(value: Int) -> Int {{
  value - {n}
}}
"""

# Two mutants. The one of the first `&&` is compiled alone.
CHAIN = """
pub fn all{n}(a: Bool, b: Bool, c: Bool) -> Bool {{
  a && b && c
}}
"""

CHAIN_TEST = """
pub fn all{n}_test() {{
  assert bench_subject.all{n}(True, True, True)
  assert !bench_subject.all{n}(False, True, True)
  assert !bench_subject.all{n}(True, False, True)
  assert !bench_subject.all{n}(True, True, False)
}}
"""

TEST_HEAD = """import bench_subject
import gleam/int
import gleeunit

pub fn main() -> Nil {
  gleeunit.main()
}
"""

# Runs the mutants the given way and compares the runs that were done both
# ways. `run_traced` gives {decision, Row, Evidence, Runs, Compared} with
# {test_run, Tests, Status, Stopped, Place} in the two lists. The place of a
# compared run is kept when the resident runtime answered, fresh_only when a
# fresh one ran every test again, and {kept_then_fresh, N} when the resident
# one passed the first N tests and a fresh one ran the others.
#
# The run fails when the resident runtime answers differently: a kept run
# differs, or the fresh run stops at one of the N tests that the resident
# runtime passed. The other differences are counted and shown without
# failing. The first of the tests that a fresh runtime ran both times is an
# open one, which can draw its input and stop one run and not the next.
TRACED = """
{{ok, Decisions}} = 'metamon@internal@mutation':run_traced({workers}, [], [], whole, {way}),
Answer = fun({{test_run, T, S, St, _}}) -> {{T, S, St}} end,
Pairs = [{{Row, Fresh, Again}}
         || {{decision, Row, _, Runs, Compared}} <- Decisions, Compared =/= [],
            {{Fresh, Again}} <- lists:zip(Runs, Compared)],
Differ = [Pair || {{_, Fresh, Again}} = Pair <- Pairs, Answer(Fresh) =/= Answer(Again)],
Among = fun(Stopped, Specs) ->
    Start = <<Stopped/binary, ":">>,
    Stopped =/= <<>> andalso
        lists:any(fun(Spec) -> binary:match(Spec, Start) =:= {{0, byte_size(Start)}} end, Specs)
end,
Wrong = fun({{_, {{test_run, _, _, Stopped, _}}, {{test_run, Tests, _, _, Place}}}}) ->
    case Place of
        kept -> true;
        {{kept_then_fresh, Passed}} -> Among(Stopped, lists:sublist(Tests, Passed));
        fresh_only -> false
    end
end,
Resident = [Pair || Pair <- Differ, Wrong(Pair)],
Runs = [Run || {{decision, _, _, R, C}} <- Decisions,
               Run <- case C of [] -> R; _ -> C end],
Kept = [Run || {{test_run, _, _, _, kept}} = Run <- Runs],
Split = [Run || {{test_run, _, _, _, {{kept_then_fresh, _}}}} = Run <- Runs],
io:format("~B mutants, ~B runs of tests, ~B answered by the resident runtime, "
          "~B more started there~n",
          [length(Decisions), length(Runs), length(Kept), length(Split)]),
Show = fun({{{{row, File, Line, _, _, Mutator, _, _}}, Fresh, Again}}) ->
    {{_, S1, St1}} = Answer(Fresh),
    {{_, S2, St2}} = Answer(Again),
    io:format("  ~ts:~B ~ts: ~B ~ts, then ~B ~ts~n", [File, Line, Mutator, S1, St1, S2, St2])
end,
case '{way}' of
    both ->
        io:format("~B of ~B runs differ where the resident runtime answered~n",
                  [length(Resident), length(Pairs)]),
        lists:foreach(Show, Resident),
        io:format("~B runs differ in tests that a fresh runtime ran both times~n",
                  [length(Differ -- Resident)]),
        lists:foreach(Show, Differ -- Resident);
    _ -> ok
end,
halt(case Resident of [] -> 0; _ -> 1 end).
"""


def write_project(functions: int, metamon: pathlib.Path) -> None:
    source, tests = [], [TEST_HEAD]
    for n in range(functions):
        kind = n % 8
        if kind == 5:
            source.append(DRAWN.format(n=n))
            tests.append(DRAWN_TEST.format(n=n))
        elif kind == 6:
            source.append(SPARE.format(n=n))
        elif kind == 7:
            source.append(CHAIN.format(n=n))
            tests.append(CHAIN_TEST.format(n=n))
        else:
            source.append(COMPUTED.format(n=n))
            tests.append(COMPUTED_TEST.format(n=n))
    for directory in ("src", "test"):
        (WORK / directory).mkdir(parents=True, exist_ok=True)
    files = {
        "gleam.toml": MANIFEST.format(metamon=metamon.as_posix()),
        "src/bench_subject.gleam": "".join(source),
        "test/bench_subject_test.gleam": "".join(tests),
    }
    for name, text in files.items():
        path = WORK / name
        if not path.exists() or path.read_text() != text:
            path.write_text(text)


def seconds(command: list[str], project: pathlib.Path, runs: int = 3) -> float:
    """The median time of `command`, which must succeed."""
    times = []
    for _ in range(runs):
        started = time.monotonic()
        result = subprocess.run(command, cwd=project, capture_output=True, text=True, check=False)
        times.append(time.monotonic() - started)
        if result.returncode != 0:
            sys.exit(f"{' '.join(command)} failed:\n{result.stdout}{result.stderr}")
    return statistics.median(times)


def code_paths(project: pathlib.Path) -> list[str]:
    return sorted(str(path) for path in (project / "build" / "dev" / "erlang").glob("*/ebin"))


def package_name(project: pathlib.Path) -> str:
    found = re.search(r'^name\s*=\s*"([^"]+)"', (project / "gleam.toml").read_text(), re.M)
    if not found:
        sys.exit("gleam.toml has no name")
    return found.group(1)


def parts(project: pathlib.Path) -> None:
    paths = code_paths(project)
    package = package_name(project)
    start = ["erl", "-noshell", "-pa", *paths, "-eval", "metamon_tests:run().", "-extra", package]
    print(f"erl, started and stopped with no test     {seconds(start, project):7.2f} s")
    build = ["gleam", "build", "--target", "erlang"]
    print(f"gleam build with nothing to compile       {seconds(build, project):7.2f} s")
    tests = ["gleam", "test", "--target", "erlang"]
    print(f"gleam test                                {seconds(tests, project):7.2f} s")


def run(project: pathlib.Path, workers: int, way: str) -> int:
    if way == "resident":
        command = ["gleam", "run", "-m", "metamon/mutation", "--", "run", "--workers", str(workers)]
    else:
        command = [
            "erl", "-noshell", "-pa", *code_paths(project),
            "-eval", TRACED.format(workers=workers, way=way),
        ]  # fmt: skip
    started = time.monotonic()
    marks = {"start": started}
    mutants = 0
    with subprocess.Popen(
        command, cwd=project, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True
    ) as process:
        assert process.stdout
        for line in process.stdout:
            now = time.monotonic()
            if re.match(r"\d+ mutants in ", line):
                marks["found"] = now
                mutants = int(line.split()[0])
            elif line.startswith("compiled "):
                marks["compiled"] = now
            elif line.startswith("mapped ") or "runs the whole suite" in line:
                marks.setdefault("mapped", now)
            elif re.match(r"(KILLED|LIVED|TIMED_OUT|COMPILE_ERROR) ", line):
                continue
            print("    " + line.rstrip())
    finished = time.monotonic()
    if process.returncode != 0:
        return process.returncode
    compiled = marks.get("compiled", finished)
    mapped = marks.get("mapped", compiled)
    print(f"copies, build with the mutants, clean run {compiled - started:7.2f} s")
    print(f"mapping the tests                         {mapped - compiled:7.2f} s")
    print(f"the mutants                               {finished - mapped:7.2f} s", end="")
    if mutants:
        print(f"  ({(finished - mapped) / mutants * 1000:.0f} ms each)")
    else:
        print()
    print(f"the whole run                             {finished - started:7.2f} s")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--functions", type=int, default=40)
    parser.add_argument("--workers", type=int, default=2)
    parser.add_argument("--way", choices=["resident", "fresh", "both"], default="resident")
    parser.add_argument("--project", type=pathlib.Path)
    arguments = parser.parse_args()
    if arguments.project is None:
        project = WORK
        write_project(arguments.functions, ROOT)
    else:
        project = arguments.project.resolve()
    build = subprocess.run(
        ["gleam", "build", "--target", "erlang"],
        cwd=project, capture_output=True, text=True, check=False,
    )  # fmt: skip
    if build.returncode != 0:
        sys.exit(build.stderr)
    parts(project)
    return run(project, arguments.workers, arguments.way)


if __name__ == "__main__":
    sys.exit(main())
