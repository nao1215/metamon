//// Tests with a known effect each, for `the_map_names_the_effect_of_each_test`
//// in `mutation_test.gleam`. They run in `gleam test` too.

import gleam/dict
import gleam/int
import gleam/io
import gleam/option.{Some}
import gleam/result
import gleam/string
import metamon
import metamon/generator
import simplifile

pub fn computes_test() {
  let sum =
    dict.from_list([#("a", "1"), #("b", "2")])
    |> dict.fold(0, fn(sum, _, text) {
      sum + { int.parse(text) |> result.unwrap(0) }
    })
  assert sum == 3
}

pub fn prints_test() {
  io.println("printed")
}

pub fn fixes_its_seed_test() {
  let config = metamon.Config(..metamon.default_config(), seed: Some(1))
  use number <- metamon.forall_with(
    config,
    generator.int(generator.range(from: 0, to: 9)),
  )
  assert number >= 0
}

pub fn draws_a_seed_test() {
  use number <- metamon.forall(generator.int(generator.range(from: 0, to: 9)))
  assert number >= 0
}

pub fn reads_a_file_test() {
  let assert Ok(text) = simplifile.read("gleam.toml")
  assert string.contains(text, "metamon")
}

/// What a module with mutants built in does on every mutated expression.
/// It is not an effect: the number stays the same for a whole run.
/// The number is whatever a mutation run of this repository made active.
pub fn reads_the_active_mutant_test() {
  assert read_term(True) >= 0
}

pub fn reads_another_term_test() {
  assert read_term(False) == 0
}

@external(erlang, "mutation_test_ffi", "read_term")
fn read_term(of_schema: Bool) -> Int {
  let _ = of_schema
  0
}
