//// The mutants built into a module: what the text looks like, which mutants
//// are left out, and that each one acts like the mutant applied alone.

import glance
import gleam/bit_array
import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/set
import gleam/string
import metamon/internal/mutant.{type Mutant}
import metamon/internal/schema
import simplifile

fn numbered(source: String) -> List(#(Int, Mutant)) {
  let assert Ok(found) = mutant.find(file: "src/m.gleam", source:)
  list.index_map(found, fn(found, index) { #(index + 1, found) })
}

/// `source` with every mutant built in, numbered from 1 in source order.
fn embedded(source: String) -> schema.Embedded {
  let assert Ok(embedded) = schema.embed(source:, mutants: numbered(source))
  embedded
}

/// The module without the functions added at its end.
fn body(source: String) -> String {
  let text = embedded(source).source
  case string.split_once(text, "\n@external(erlang, \"metamon_schema_ffi\"") {
    Ok(#(before, _)) -> before
    Error(Nil) -> text
  }
}

/// The mutators of the mutants of `source` that are not built in.
fn left_out(source: String) -> List(String) {
  let offsets = embedded(source).offsets
  numbered(source)
  |> list.filter(fn(pair) { !list.contains(offsets, { pair.1 }.offset) })
  |> list.map(fn(pair) { { pair.1 }.mutator })
}

// The text --------------------------------------------------------------------

pub fn an_operator_becomes_a_call_with_its_number_test() {
  let text = embedded("pub fn f(a, b) { a + b }\n").source
  assert string.starts_with(
    text,
    "pub fn f(a, b) { metamon_schema_add(1,a , b) }\n",
  )
  assert string.contains(
    text,
    "\n@external(erlang, \"metamon_schema_ffi\", \"active\")\nfn metamon_schema_active() -> Int\n",
  )
  assert string.contains(
    text,
    "\nfn metamon_schema_add(number: Int, left: Int, right: Int) -> Int {
  case metamon_schema_active() == number {
    True -> left - right
    False -> left + right
  }
}\n",
  )
}

pub fn every_operator_has_a_function_of_its_types_test() {
  let cases = [
    #("==", "eq", "left: a, right: a) -> Bool", "left != right"),
    #("!=", "ne", "left: a, right: a) -> Bool", "left == right"),
    #("<", "lt", "left: Int, right: Int) -> Bool", "left <= right"),
    #("<=", "le", "left: Int, right: Int) -> Bool", "left < right"),
    #(">", "gt", "left: Int, right: Int) -> Bool", "left >= right"),
    #(">=", "ge", "left: Int, right: Int) -> Bool", "left > right"),
    #("<.", "lt_float", "left: Float, right: Float) -> Bool", "left <=. right"),
    #("<=.", "le_float", "left: Float, right: Float) -> Bool", "left <. right"),
    #(">.", "gt_float", "left: Float, right: Float) -> Bool", "left >=. right"),
    #(">=.", "ge_float", "left: Float, right: Float) -> Bool", "left >. right"),
    #("+", "add", "left: Int, right: Int) -> Int", "left - right"),
    #("-", "sub", "left: Int, right: Int) -> Int", "left + right"),
    #("*", "mul", "left: Int, right: Int) -> Int", "left / right"),
    #("/", "div", "left: Int, right: Int) -> Int", "left * right"),
    #("%", "rem", "left: Int, right: Int) -> Int", "left * right"),
    #("+.", "add_float", "left: Float, right: Float) -> Float", "left -. right"),
    #("-.", "sub_float", "left: Float, right: Float) -> Float", "left +. right"),
    #("*.", "mul_float", "left: Float, right: Float) -> Float", "left /. right"),
    #("/.", "div_float", "left: Float, right: Float) -> Float", "left *. right"),
  ]
  list.each(cases, fn(entry) {
    let #(operator, name, signature, mutated) = entry
    let text = embedded("fn f(a, b) { a " <> operator <> " b }").source
    assert string.starts_with(
      text,
      "fn f(a, b) { metamon_schema_" <> name <> "(1,a , b) }",
    )
    assert string.contains(
      text,
      "fn metamon_schema_"
        <> name
        <> "(number: Int, "
        <> signature
        <> " {\n  case metamon_schema_active() == number {\n    True -> "
        <> mutated
        <> "\n    False -> left "
        <> operator
        <> " right\n",
    )
  })
}

pub fn the_second_operand_of_and_and_or_stays_lazy_test() {
  assert body("fn f(a, b) { a && b }")
    == "fn f(a, b) { case metamon_schema_and(1,a ) { 0 -> False 1 -> True _ -> b } }"
  assert body("fn f(a, b) { a || b }")
    == "fn f(a, b) { case metamon_schema_or(1,a ) { 0 -> False 1 -> True _ -> b } }"
  let text = embedded("fn f(a, b) { a && b || a }").source
  assert string.contains(
    text,
    "fn metamon_schema_and(number: Int, left: Bool) -> Int {
  case metamon_schema_active() == number {
    True -> case left { True -> 1 False -> 2 }
    False -> case left { True -> 2 False -> 0 }
  }
}",
  )
  assert string.contains(
    text,
    "fn metamon_schema_or(number: Int, left: Bool) -> Int {
  case metamon_schema_active() == number {
    True -> case left { True -> 2 False -> 0 }
    False -> case left { True -> 1 False -> 2 }
  }
}",
  )
}

pub fn negation_and_literals_become_calls_test() {
  assert body("fn f(a) { #(True, False, !a) }")
    == "fn f(a) { #(metamon_schema_bool(1,True), metamon_schema_bool(2,False), metamon_schema_not(3,a)) }"
  let text = embedded("fn f(a) { #(True, !a) }").source
  assert string.contains(text, "True -> !value\n    False -> value\n")
  assert string.contains(text, "True -> value\n    False -> !value\n")
}

pub fn nested_mutants_keep_their_own_numbers_test() {
  assert body("fn f(a, b, c) { a + b * c == 0 }")
    == "fn f(a, b, c) { metamon_schema_eq(3,metamon_schema_add(1,a , metamon_schema_mul(2,b , c)) , 0) }"
}

pub fn only_the_chosen_mutants_are_built_in_test() {
  let source = "fn f(a, b, c) { a + b * c }"
  let assert [_, #(_, second)] = numbered(source)
  let assert Ok(embedded) = schema.embed(source:, mutants: [#(7, second)])
  assert string.starts_with(
    embedded.source,
    "fn f(a, b, c) { a + metamon_schema_mul(7,b , c) }",
  )
  assert embedded.offsets == [second.offset]
}

pub fn a_module_without_a_chosen_mutant_is_unchanged_test() {
  let source = "fn f(a, b) { a + b }\n"
  assert schema.embed(source:, mutants: [])
    == Ok(schema.Embedded(source:, offsets: []))
  let assert Error(Nil) = schema.embed(source: "fn f( {", mutants: [])
}

pub fn comments_and_line_breaks_between_operands_stay_test() {
  let source =
    "fn f(a, b) {
  a
  // a + b
  + b
  && // why
  a
}"
  assert body(source) == "fn f(a, b) {
  case metamon_schema_and(2,metamon_schema_add(1,a
  // a + b
  , b)
  ) { 0 -> False 1 -> True _ -> // why
  a }
}"
}

// Guards ----------------------------------------------------------------------

pub fn a_guard_tests_the_number_of_each_of_its_mutants_test() {
  let source =
    "fn f(a) {
  case a {
    [x, ..] if x > 0 && True -> a == []
    _ -> False
  }
}"
  assert left_out(source) == []
  assert body(source) == "fn f(a) {
  { let metamon_schema_number = metamon_schema_active() case a {
    [x, ..] if metamon_schema_number == 1 && { x >= 0 && True } || metamon_schema_number == 2 && { x > 0 || True } || metamon_schema_number == 3 && { x > 0 && False } || metamon_schema_number != 1 && metamon_schema_number != 2 && metamon_schema_number != 3 && { x > 0 && True } -> metamon_schema_eq(4,a , [])
    _ -> metamon_schema_bool(5,False)
  } }
}"
}

pub fn a_guard_over_several_lines_keeps_the_lines_after_it_test() {
  let source =
    "fn f(a, b) {
  case a {
    _ if a > 0
      && b -> 1
    _ -> 2
  }
}"
  assert body(source) == "fn f(a, b) {
  { let metamon_schema_number = metamon_schema_active() case a {
    _ if metamon_schema_number == 1 && { a >= 0       && b } || metamon_schema_number == 2 && { a > 0       || b } || metamon_schema_number != 1 && metamon_schema_number != 2 && { a > 0       && b }
 -> 1
    _ -> 2
  } }
}"
}

pub fn a_case_without_a_mutant_in_a_guard_gets_no_block_test() {
  let source = "fn f(a) { case a { x if x -> 1 + 1 _ -> 2 } }"
  assert body(source)
    == "fn f(a) { case a { x if x -> metamon_schema_add(1,1 , 1) _ -> 2 } }"
}

// What is left out ------------------------------------------------------------

pub fn a_guard_with_a_comment_is_left_as_it_is_test() {
  let source =
    "fn f(a) {
  case a {
    [x, ..] if x > 0
      // and not too large
      && x < 9 -> a == []
    _ -> False
  }
}"
  assert left_out(source) == ["> -> >=", "&& -> ||", "< -> <="]
  assert string.contains(body(source), "      && x < 9 -> metamon_schema_eq(")
}

pub fn a_guard_with_a_string_over_two_lines_is_left_as_it_is_test() {
  let source =
    "fn f(a, b) {
  case a {
    _ if a == \"one
two\" && b > 0 -> True
    _ -> False
  }
}"
  assert left_out(source) == ["== -> !=", "&& -> ||", "> -> >="]
}

pub fn a_guard_with_too_many_mutants_is_left_as_it_is_test() {
  let guard = fn(count) {
    "fn f(a) { case a { _ if "
    <> string.join(list.repeat("a > 1", count), " || ")
    <> " -> 1 _ -> 2 } }"
  }
  // Six comparisons and five `||` make eleven mutants, seven make thirteen.
  assert left_out(guard(6)) == []
  assert list.length(left_out(guard(7))) == 13
}

pub fn a_guard_with_twelve_mutants_is_built_in_test() {
  // Six comparisons and six `||`.
  let source =
    "fn f(a, b) { case a { _ if "
    <> string.join(list.repeat("a > 1", 6), " || ")
    <> " || b -> 1 _ -> 2 } }"
  assert list.length(numbered(source)) == 12
  assert left_out(source) == []
}

/// The mutant of the first `&&` of a chain moves an operand, also when the
/// chain is the expression of an `assert` or the second operand of an `&&`
/// in a block.
pub fn the_first_and_of_a_chain_is_left_as_it_is_test() {
  assert left_out("fn f(a, b, c) { assert a && b && c }")
    == ["&& -> ||", "&& -> ||"]
  assert left_out("fn f(a, b, c) { assert a && { b && c } }") == ["&& -> ||"]
  assert left_out("fn f(a, b, c) { g(a && b && c) }") == ["&& -> ||"]
  assert left_out("fn f(a, b, c) { g(a && { b && c }) }") == []
  assert left_out("fn f(a, b, c) { !{ a && b } && c }") == []
}

/// An `assert` in a block or in an anonymous function reports its operands
/// like one at the top of a function.
pub fn an_assert_inside_a_block_is_left_as_it_is_test() {
  assert left_out("fn f(a, b) { { assert a == b } }") == ["== -> !="]
  assert left_out("fn f(a, b) { fn() { assert g(a > b, True) } }")
    == ["True -> False"]
  assert left_out(
      "fn f(a, b) { case a { 1 -> { assert a + 1 == b } _ -> Nil } }",
    )
    == ["== -> !="]
  assert left_out("fn f(a, b) { use <- g() assert a == b }") == ["== -> !="]
}

/// Before Gleam 1.18 a division ran its second operand first, and a call
/// runs the first one first.
pub fn a_division_with_a_first_operand_that_runs_code_is_left_as_it_is_test() {
  assert left_out("fn f(a, b) { g(a) / b }") == ["/ -> *"]
  assert left_out("fn f(a, b) { g(a) % b }") == ["% -> *"]
  assert left_out("fn f(a, b) { g(a) * b }") == ["* -> /"]
  assert left_out("fn f(a, b) { g(a) /. b }") == ["/. -> *."]
  assert left_out("fn f(a, b) { g(a) *. b }") == ["*. -> /."]
  assert left_out("fn f(a, b) { { a |> g } / b }") == ["/ -> *"]
  assert left_out("fn f(a, b) { { g(a) + b } / b }") == ["/ -> *"]
  assert left_out("fn f(a, b) { { a + g(b) } / b }") == ["/ -> *"]
  // Arithmetic on floats can overflow, which ends the process.
  assert left_out("fn f(a, b) { { a -. a } /. b }") == ["/. -> *."]
  assert left_out("fn f(a, b) { { a *. 2.0 } /. b }") == ["/. -> *."]
  assert left_out("fn f(a, b) { -a.0 /. b *. { a - 1 } }") == ["*. -> /."]
  // The second operand may run code, and so may the first one of another
  // operator.
  assert left_out("fn f(a, b) { a / g(b) + g(a) - b }") == []
  assert left_out("fn f(a, b) { { a + b.size - 1 } / -a.0 * 2 % 3 }") == []
}

pub fn an_operator_without_a_space_on_each_side_is_left_as_it_is_test() {
  assert left_out("fn f(a, b) { a <=-b }") == ["<= -> <"]
  assert left_out("fn f(a, b) { a+ b }") == ["+ -> -"]
  assert left_out("fn f(a, b) { a +b }") == ["+ -> -"]
  assert left_out("fn f(a, b) { a\n+\tb }") == []
  // The operators inside are still built in.
  assert left_out("fn f(a, b) { { a + 1 }*{ b - 1 } }") == ["* -> /"]
}

/// A comment may name the added functions.
pub fn a_comment_with_an_added_name_changes_nothing_test() {
  let source =
    "// Not metamon_schema_number.\nfn f(a, b) { a + b } // metamon_schema_"
  assert left_out(source) == []
}

/// A guard is written out once for each mutant, so its operators need no
/// space around them.
pub fn an_operator_of_a_guard_needs_no_space_test() {
  assert left_out("fn f(a) { case a { n if n<0 -> 1 _ -> 0 } }") == []
}

pub fn a_module_that_uses_an_added_name_is_left_as_it_is_test() {
  let source = "fn f(metamon_schema_number, b) { metamon_schema_number + b }"
  assert schema.embed(source:, mutants: numbered(source)) == Error(Nil)
  let plan =
    schema.plan(numbered(source), dict.from_list([#("src/m.gleam", source)]))
  assert plan == schema.Plan(built: set.new(), sources: plan.sources)
  assert dict.get(plan.sources, "src/m.gleam") == Ok(source)
}

pub fn the_whole_expression_of_an_assert_is_left_as_it_is_test() {
  let source =
    "fn f(a, b) {
  assert a + 1 == b
  assert !g(a > b)
  assert True
  assert g(False) == h(a, True)
  assert g(a, True)
  let assert True = a == b
}"
  assert left_out(source)
    == ["== -> !=", "drop !", "True -> False", "== -> !=", "True -> False"]
  assert body(source) == "fn f(a, b) {
  assert metamon_schema_add(1,a , 1) == b
  assert !g(metamon_schema_gt(4,a , b))
  assert True
  assert g(metamon_schema_bool(6,False)) == h(a, metamon_schema_bool(8,True))
  assert g(a, True)
  let assert True = metamon_schema_eq(10,a , b)
}"
}

// Real modules ----------------------------------------------------------------

fn modules() -> List(String) {
  let assert Ok(files) = simplifile.get_files("src")
  ["fixtures/schema/fixture.gleam", ..files]
  |> list.filter(string.ends_with(_, ".gleam"))
}

fn function_lines(source: String) -> List(#(String, Int)) {
  let assert Ok(parsed) = glance.module(source)
  let before = fn(offset) {
    let assert Ok(head) =
      bit_array.slice(bit_array.from_string(source), 0, offset)
    let assert Ok(text) = bit_array.to_string(head)
    list.length(string.split(text, "\n"))
  }
  list.map(parsed.functions, fn(definition) {
    #(definition.definition.name, before(definition.definition.location.start))
  })
}

/// Every module of this repository still parses with its mutants built in
/// and keeps each function on its line. A module that uses an added name is
/// not built: the module that adds them, and every module that a mutation
/// run of this repository has built already. Erlang only, as glance gives
/// byte offsets there.
pub fn real_modules_keep_their_lines_test() {
  use <- on_erlang
  list.each(modules(), fn(file) {
    let assert Ok(source) = simplifile.read(file)
    case schema.embed(source:, mutants: numbered(source)) {
      Error(Nil) -> {
        assert string.contains(source, "metamon_schema_")
      }
      Ok(embedded) -> keeps_its_lines(source, embedded)
    }
  })
}

fn keeps_its_lines(source: String, embedded: schema.Embedded) -> Nil {
  let own =
    list.filter(function_lines(embedded.source), fn(function) {
      !string.starts_with(function.0, "metamon_schema_")
    })
  assert own == function_lines(source)
  let found = list.length(numbered(source))
  assert list.length(embedded.offsets) <= found
  assert list.unique(embedded.offsets) == embedded.offsets
}

// The same behaviour ----------------------------------------------------------

const project: String = "build/schema-test"

/// Writes a module of the project unless it holds `text` already, so that a
/// second run compiles nothing.
fn write(path: String, text: String) -> Nil {
  let path = project <> "/src/" <> path
  case simplifile.read(path) == Ok(text) {
    True -> Nil
    False -> {
      let assert Ok(Nil) = simplifile.write(path, text)
      Nil
    }
  }
}

/// Compiles the fixture three ways in one project without dependencies: as
/// it is, once per mutant with that mutant applied to the source, and once
/// with every mutant built in. `schema_driver` then runs the probes of the
/// fixture in each module and compares the values, the errors with their
/// lines, and the order in which the operands ran.
pub fn a_built_in_mutant_acts_like_the_mutant_applied_alone_test() {
  use <- on_erlang
  let assert Ok(source) = simplifile.read("fixtures/schema/fixture.gleam")
  let assert Ok(driver) = simplifile.read("fixtures/schema/schema_driver.erl")
  let mutants = numbered(source)
  let embedded = embedded(source)
  let built =
    list.filter(mutants, fn(pair) {
      list.contains(embedded.offsets, { pair.1 }.offset)
    })
  let assert Ok(Nil) = simplifile.create_directory_all(project <> "/src")
  // Modules of an earlier run with more mutants.
  let assert Ok(files) = simplifile.read_directory(project <> "/src")
  list.each(files, fn(file) {
    let known =
      list.any(mutants, fn(pair) {
        file == "variant_" <> int.to_string(pair.0) <> ".gleam"
      })
    case string.starts_with(file, "variant_") && !known {
      True -> simplifile.delete(project <> "/src/" <> file)
      False -> Ok(Nil)
    }
  })
  write("../gleam.toml", "name = \"schema_fixture\"\nversion = \"1.0.0\"\n")
  write("fixture.gleam", source)
  write("fixture_schema.gleam", embedded.source)
  write("schema_driver.erl", driver)
  write("metamon_schema_ffi.erl", schema.ffi_source)
  list.each(mutants, fn(pair) {
    let assert Ok(mutated) = mutant.apply(source:, mutant: pair.1)
    write("variant_" <> int.to_string(pair.0) <> ".gleam", mutated)
  })
  let assert Ok(#(0, _)) =
    run_command("gleam", ["build", "--target", "erlang"], in: project, with: [])
  let erl = fn(arguments, environment) {
    run_command(
      "erl",
      list.flatten([
        ["-noshell", "-pa", "build/dev/erlang/schema_fixture/ebin"],
        ["-eval", "schema_driver:main().", "-extra", ..arguments],
      ]),
      in: project,
      with: environment,
    )
  }
  let numbers = list.map(built, fn(pair) { int.to_string(pair.0) })
  // No line means that every built-in mutant acts like its variant, that a
  // probe notices every one of them, and that the others change nothing.
  assert erl(["all", int.to_string(list.length(mutants)), ..numbers], [])
    == Ok(#(0, ""))
  // The number also arrives through the environment, as in a mutation run.
  let assert [first, ..] = numbers
  assert erl(["one", first], [#(schema.variable, first)]) == Ok(#(0, ""))
  // The mutants of the fixture that are not built in: an `&&` and an `||`
  // whose mutant moves an operand, a multiplication whose first operand is
  // a call, and the expression, a literal argument and the expression again
  // of the three `assert`s.
  assert list.filter(mutants, fn(pair) { !list.contains(built, pair) })
    |> list.map(fn(pair) { { pair.1 }.mutator })
    == ["&& -> ||", "|| -> &&", "* -> /", "<= -> <", "True -> False", "drop !"]
}

// Choosing the mutants --------------------------------------------------------

pub fn a_plan_builds_the_candidates_into_their_modules_test() {
  let source = "fn f(a, b) { a + b }\n"
  let assert Ok([found]) = mutant.find(file: "src/a.gleam", source:)
  let sources =
    dict.from_list([#("src/a.gleam", source), #("src/b.gleam", "fn g() { 1 }")])
  let plan = schema.plan([#(4, found)], sources)
  assert plan.built == set.from_list([4])
  assert dict.get(plan.sources, "src/b.gleam") == Ok("fn g() { 1 }")
  let assert Ok(text) = dict.get(plan.sources, "src/a.gleam")
  assert string.starts_with(text, "fn f(a, b) { metamon_schema_add(4,a , b) }")
  // Without a candidate every module stays as it was.
  assert schema.plan([], sources)
    == schema.Plan(built: set.new(), sources: sources)
}

/// Erlang only. Parsing a function this long needs more stack than
/// JavaScript has.
pub fn a_module_holds_a_limited_number_of_mutants_test() {
  use <- on_erlang
  let source =
    "fn f(a) { "
    <> string.join(list.repeat("a + 1", schema.module_limit + 2), "\n ")
    <> " }"
  let assert Ok(found) = mutant.find(file: "src/a.gleam", source:)
  let candidates =
    list.index_map(found, fn(found, index) { #(index + 1, found) })
  let plan = schema.plan(candidates, dict.from_list([#("src/a.gleam", source)]))
  assert list.length(candidates) == schema.module_limit + 2
  assert set.size(plan.built) == schema.module_limit
  assert !set.contains(plan.built, schema.module_limit + 1)
}

/// A compiler that rejects the first line that still holds a mutant until
/// `accepted` mutants are left.
fn rejecting(accepted: Int) -> fn(schema.Plan) -> Result(schema.Build, Nil) {
  fn(plan: schema.Plan) {
    let lines =
      list.filter([1, 2, 3, 4], fn(line) { set.contains(plan.built, line) })
    let left = list.length(lines)
    case lines {
      [line, ..] if left > accepted ->
        Ok(schema.Rejected(
          "error: Type mismatch\n  ┌─ /w/src/a.gleam:"
          <> int.to_string(line)
          <> ":5\n",
        ))
      _ -> Ok(schema.Compiled)
    }
  }
}

/// Four mutants, number `n` on line `n` of one module.
fn four_lines() -> #(List(#(Int, Mutant)), Dict(String, String)) {
  let source = "fn f(a) { a + 1\n + 2\n + 3\n + 4 }"
  let assert Ok(found) = mutant.find(file: "src/a.gleam", source:)
  #(
    list.index_map(found, fn(found, index) { #(index + 1, found) }),
    dict.from_list([#("src/a.gleam", source)]),
  )
}

pub fn the_mutants_the_compiler_names_are_left_out_test() {
  let #(candidates, sources) = four_lines()
  assert list.map(candidates, fn(pair) { { pair.1 }.line }) == [1, 2, 3, 4]
  let assert Ok(plan) = schema.settle(candidates, sources, 8, rejecting(4))
  assert set.to_list(plan.built) |> list.sort(int.compare) == [1, 2, 3, 4]
  let assert Ok(plan) = schema.settle(candidates, sources, 8, rejecting(2))
  assert set.to_list(plan.built) |> list.sort(int.compare) == [3, 4]
  assert dict.get(plan.sources, "src/a.gleam")
    != dict.get(sources, "src/a.gleam")
}

pub fn the_compiler_runs_again_a_limited_number_of_times_test() {
  let #(candidates, sources) = four_lines()
  // Two more runs leave out two lines. A third line needs a third run.
  let assert Ok(plan) = schema.settle(candidates, sources, 2, rejecting(2))
  assert set.size(plan.built) == 2
  let assert Ok(plan) = schema.settle(candidates, sources, 2, rejecting(1))
  assert plan == schema.Plan(built: set.new(), sources:)
}

pub fn a_compiler_that_stops_or_fails_builds_nothing_in_test() {
  let #(candidates, sources) = four_lines()
  assert schema.settle(candidates, sources, 8, fn(_) { Ok(schema.Stopped) })
    == Ok(schema.Plan(built: set.new(), sources:))
  assert schema.settle(candidates, sources, 8, fn(_) { Error("disk") })
    == Error("disk")
  assert schema.settle(candidates, sources, 8, fn(_) {
      Ok(schema.Rejected("error: no place"))
    })
    == Ok(schema.Plan(built: set.new(), sources:))
  // Without a candidate the compiler does not run.
  assert schema.settle([], sources, 8, fn(_) { Error("ran") })
    == Ok(schema.Plan(built: set.new(), sources:))
}

const compiler_output: String =
  "  Compiling multipartkit
error: Type mismatch
   ┌─ /work/w0/src/a.gleam:3:5
   │
 3 │     a + b
   │     ^

Expected type:

    Int

error: Unknown variable
    ┌─ /work/w0/src/pkg/b.gleam:12:10
"

pub fn the_places_of_a_failed_build_are_read_test() {
  assert schema.failed_lines(compiler_output)
    == [#("/work/w0/src/a.gleam", 3), #("/work/w0/src/pkg/b.gleam", 12)]
  assert schema.failed_lines("error: no place\n") == []
}

fn candidate(number: Int, file: String, line: Int) -> #(Int, Mutant) {
  let source = string.repeat("\n", line - 1) <> "fn f(a, b) { a + b }\n"
  let assert Ok([found]) = mutant.find(file:, source:)
  #(number, found)
}

pub fn the_mutants_on_a_failed_line_are_left_out_test() {
  let on_line = candidate(1, "src/a.gleam", 3)
  let other_line = candidate(2, "src/a.gleam", 4)
  let other_module = candidate(3, "src/c.gleam", 3)
  // src/pkg/b.gleam fails on a line without a mutant, but a mutant of
  // src/a.gleam is on a failed line, so only that one goes.
  assert schema.without_failed(
      [on_line, other_line, other_module, candidate(4, "src/pkg/b.gleam", 1)],
      compiler_output,
    )
    == [other_line, other_module, candidate(4, "src/pkg/b.gleam", 1)]
}

pub fn without_a_mutant_on_a_failed_line_the_module_is_left_out_test() {
  let named = candidate(1, "src/a.gleam", 9)
  let other = candidate(2, "src/c.gleam", 3)
  assert schema.without_failed([named, other], compiler_output) == [other]
  // A module that only ends like a named one is another module.
  let longer = candidate(3, "src/aa.gleam", 3)
  assert schema.without_failed([longer, named], compiler_output) == [longer]
}

pub fn a_failure_that_names_no_candidate_leaves_none_test() {
  let other = candidate(2, "src/c.gleam", 3)
  assert schema.without_failed([other], compiler_output) == []
  assert schema.without_failed([other], "error: out of memory\n") == []
}

@external(erlang, "mutation_test_ffi", "on_erlang")
fn on_erlang(run: fn() -> Nil) -> Nil {
  let _ = run
  Nil
}

@external(erlang, "metamon_ffi", "run_command")
fn run_command(
  executable: String,
  arguments: List(String),
  in directory: String,
  with environment: List(#(String, String)),
) -> Result(#(Int, String), Nil) {
  let _ = #(executable, arguments, directory, environment)
  Error(Nil)
}

pub fn a_run_gets_no_active_mutant_unless_it_names_one_test() {
  assert schema.with_number([#("A", "1")])
    == [#("METAMON_SCHEMA_ACTIVE", "0"), #("A", "1")]
  assert schema.with_number([#("A", "1"), #("METAMON_SCHEMA_ACTIVE", "7")])
    == [#("A", "1"), #("METAMON_SCHEMA_ACTIVE", "7")]
}
