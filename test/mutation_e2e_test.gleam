//// Runs `mutation_e2e` among the tests when `METAMON_E2E` is set, which the
//// coverage workflow does to count its lines. Without the variable the test
//// does nothing, so `gleam test` and a mutation run stay fast.

import mutation_e2e

pub fn the_commands_work_on_a_project_test() {
  case wanted() {
    True -> mutation_e2e.main()
    False -> Nil
  }
}

@external(erlang, "mutation_test_ffi", "e2e_wanted")
fn wanted() -> Bool {
  False
}
