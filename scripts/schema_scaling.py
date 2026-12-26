#!/usr/bin/env python3
"""Measure what building mutants into a module costs the compiler.

A mutation run compiles each module once with all of its mutants built in
(src/metamon/internal/schema.gleam). This script generates a module with a
given number of mutants, builds the mutants in, and prints the time and the
peak memory of `gleam build` for the module as it is and with the mutants.

    gleam build --target erlang
    python3 scripts/schema_scaling.py 1000 4000 16000

The generated projects go to build/schema-scaling/, which `gleam clean`
removes. Needs `gleam`, `erl` and GNU `time` (/usr/bin/time).
"""

from __future__ import annotations

import pathlib
import re
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
WORK = ROOT / "build" / "schema-scaling"

# Four mutants per function: `+`, `>`, `*` and `!=`, with a guard in every
# fourth function for three more.
FUNCTION = """
pub fn f{n}(a: Int, b: Int) -> Bool {{
  a + {n} > b * 2 && a != b
}}
"""

GUARDED = """
pub fn f{n}(a: Int, b: Int) -> Bool {{
  case a {{
    _ if a > {n} && b < 0 -> True
    _ -> a != b
  }}
}}
"""

EMBED = """
{ok, Source} = file:read_file("src/subject.gleam"),
{ok, Found} = 'metamon@internal@mutant':find(<<"src/subject.gleam">>, Source),
Numbered = lists:zip(lists:seq(1, length(Found)), Found),
{ok, {embedded, Text, Offsets}} = 'metamon@internal@schema':embed(Source, Numbered),
ok = file:write_file("src/subject.gleam", Text),
io:format("~B of ~B mutants built in~n", [length(Offsets), length(Found)]),
halt().
"""


def module(functions: int) -> str:
    parts = []
    for n in range(functions):
        parts.append((GUARDED if n % 4 == 3 else FUNCTION).format(n=n))
    return "".join(parts)


def timed_build(project: pathlib.Path) -> tuple[float, int]:
    result = subprocess.run(
        ["/usr/bin/time", "-v", "gleam", "build", "--target", "erlang"],
        cwd=project,
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        sys.exit(result.stderr)
    wall = re.search(r"Elapsed \(wall clock\) time.*: (?:(\d+):)?(\d+):([\d.]+)", result.stderr)
    peak = re.search(r"Maximum resident set size \(kbytes\): (\d+)", result.stderr)
    assert wall and peak
    seconds = int(wall.group(1) or 0) * 3600 + int(wall.group(2)) * 60 + float(wall.group(3))
    return seconds, int(peak.group(1)) // 1024


def measure(functions: int) -> None:
    project = WORK / f"f{functions}"
    shutil.rmtree(project, ignore_errors=True)
    (project / "src").mkdir(parents=True)
    (project / "gleam.toml").write_text('name = "scaling"\nversion = "1.0.0"\n')
    (project / "src" / "subject.gleam").write_text(module(functions))
    plain = timed_build(project)
    paths = [str(path) for path in (ROOT / "build" / "dev" / "erlang").glob("*/ebin")]
    report = subprocess.run(
        ["erl", "-noshell", "-pa", *paths, "-eval", EMBED],
        cwd=project,
        capture_output=True,
        text=True,
        check=True,
    ).stdout.strip()
    built_in = timed_build(project)
    # `gleam build` reports the peak of its own process; erlc runs in a child
    # and /usr/bin/time counts the larger of the two.
    print(
        f"{functions} functions, {report}: "
        f"plain {plain[0]:.1f} s and {plain[1]} MiB, "
        f"built in {built_in[0]:.1f} s and {built_in[1]} MiB"
    )


def main() -> None:
    counts = [int(argument) for argument in sys.argv[1:]] or [250, 1000, 4000]
    for count in counts:
        measure(count)


if __name__ == "__main__":
    main()
