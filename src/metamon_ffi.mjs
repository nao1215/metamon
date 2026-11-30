// JavaScript-target FFI for metamon. Mirrors the Erlang implementation
// closely so generators and runners produce identical results across
// targets. State is held on a per-module Map keyed by string; tests on
// the JS target run sequentially within a single global, but gleeunit
// already isolates assertion lifetimes per test, so reuse is safe as
// long as the runner clears state at the start and end of each run.

import { Ok, Error as ErrorResult, List } from "./gleam.mjs";

export function now_microseconds() {
  // Date.now() returns milliseconds; multiply to match the Erlang
  // microsecond clock used by Seed.random_seed/0.
  return Date.now() * 1000;
}

export function codepoint_to_string(codepoint) {
  return String.fromCodePoint(codepoint);
}

const stateStore = new Map();

export function state_put(key, value) {
  stateStore.set(key, value);
  return undefined;
}

export function state_get(key) {
  if (stateStore.has(key)) {
    return new Ok(stateStore.get(key));
  }
  return new ErrorResult(undefined);
}

export function state_erase(key) {
  stateStore.delete(key);
  return undefined;
}

export function identity(x) {
  return x;
}

// IEEE 754 special-value constructors used by `generator.float_special`.
// JavaScript's Number type is a 64-bit IEEE 754 double, so the standard
// library exposes these directly.

export function ieee_nan() {
  return Number.NaN;
}

export function ieee_positive_infinity() {
  return Number.POSITIVE_INFINITY;
}

export function ieee_negative_infinity() {
  return Number.NEGATIVE_INFINITY;
}

export function ieee_smallest_positive_denormal() {
  return Number.MIN_VALUE;
}

export function ieee_largest_finite() {
  return Number.MAX_VALUE;
}

// Read an environment variable as Ok(string), or Error(undefined) when it is
// unset or the runtime has no process environment (a browser). Used for
// METAMON_RUNS_MULTIPLIER.
export function getenv(name) {
  const env = globalThis.process?.env;
  if (env && Object.prototype.hasOwnProperty.call(env, name)) {
    return new Ok(env[name]);
  }
  return new ErrorResult(undefined);
}

// Run a thunk and return [false, value] with its result, or [true, message]
// when it throws. A Gleam panic, `assert` or `let assert` throws an Error
// carrying its message; any other thrown value is converted with String().
export function capture_panic(thunk) {
  try {
    return [false, thunk()];
  } catch (error) {
    if (error && typeof error === "object" && typeof error.message === "string") {
      return [true, error.message];
    }
    return [true, String(error)];
  }
}

// Mutation testing runs `gleam test` as a subprocess and is Erlang-only. On
// this target the command line is still read, but no command can be found,
// so `gleam run -m metamon/mutation -- run` reports what is missing.
export function plain_arguments() {
  return List.fromArray(globalThis.process?.argv.slice(2) ?? []);
}

export function monotonic_milliseconds() {
  return Math.floor(performance.now());
}

export function find_executable(_name) {
  return new ErrorResult(undefined);
}

export function run_command(_executable, _arguments, _directory, _environment) {
  return new ErrorResult(undefined);
}

export function run_inheriting(_executable, _arguments) {
  return new ErrorResult(undefined);
}

// Mutation testing runs on the Erlang target only; these keep the module
// compiling for JavaScript.
export function progress_start() {
  return false;
}

export function progress_mark(_mark, _color) {
  return undefined;
}

export function progress_end() {
  return undefined;
}
