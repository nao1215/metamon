//// Per-process state behind `metamon.annotate`, `metamon.classify` and
//// `metamon.cover`: the process dictionary on Erlang, so each gleeunit test
//// process has its own, and one module-level Map on JavaScript, which the
//// runner clears between runs.

import gleam/result

/// Store `value` under `key` in per-process state.
@external(erlang, "metamon_ffi", "state_put")
@external(javascript, "../../metamon_ffi.mjs", "state_put")
pub fn put(key: String, value: a) -> Nil

/// Read the value stored under `key`, or `default` when there is none.
/// Nothing checks the type: every key must always hold the same type.
pub fn read(key: String, or default: a) -> a {
  get(key) |> result.unwrap(default)
}

@external(erlang, "metamon_ffi", "state_get")
@external(javascript, "../../metamon_ffi.mjs", "state_get")
fn get(key: String) -> Result(a, Nil)

/// Remove the entry for `key`. Idempotent.
@external(erlang, "metamon_ffi", "state_erase")
@external(javascript, "../../metamon_ffi.mjs", "state_erase")
pub fn erase(key: String) -> Nil
