set shell := ["bash", "-cu"]

default:
  @just --list

deps:
  gleam deps download

format:
  gleam format

format-check:
  gleam format --check .

typecheck:
  gleam check

# Compare the public API with test/public_api.txt.
public-api-check:
  python3 scripts/public_api.py check

# Rewrite test/public_api.txt after an intended API change.
public-api-update:
  python3 scripts/public_api.py update

lint:
  gleam run -m glinter

build:
  gleam build --warnings-as-errors

test:
  gleam test

# Run the mutation commands on a small project in build/mutation-e2e.
e2e:
  gleam run -m mutation_e2e

docs:
  gleam docs build

check:
  gleam format --check .
  gleam run -m glinter
  gleam check
  python3 scripts/public_api.py check
  gleam build --warnings-as-errors
  gleam test

# Mutation testing of every module, failing on survivors the baseline lacks.
# Slow: run it on a machine with many cores, then `just mutation-record`.
mutation workers="8":
  gleam run -m metamon/mutation -- run --workers {{workers}}
  gleam run -m metamon/mutation -- gate

# Record the last full mutation run as the baseline and refresh doc/testing.md
mutation-record:
  gleam run -m metamon/mutation -- baseline

# Line coverage of the Erlang test run, written to build/coverage/lcov.info
coverage:
  gleam run -m metamon/mutation -- coverage

all: deps check

clean:
  gleam clean
