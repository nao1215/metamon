//// Builds the mutants of a module into its source, so that one compiled copy
//// of a project holds them all. Each mutated expression becomes a call to a
//// function added at the end of the module, which runs the mutant whose
//// number is active and the original code otherwise. Every expression stays
//// on its line, so the lines of the compiled module are those of the
//// original. The one exception is a guard over several lines, which is
//// written on its first line.
////
//// This text is only ever written into the copies of a project that a
//// mutation run makes. Nothing here runs in a package that uses metamon.

import glance
import gleam/bit_array
import gleam/bool
import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/option
import gleam/result
import gleam/set.{type Set}
import gleam/string
import metamon/internal/mutant.{type Mutant}

/// The environment variable that gives a test run the number of its mutant.
pub const variable: String = "METAMON_SCHEMA_ACTIVE"

/// Where the Erlang module that reads the number goes in a copy.
pub const ffi_path: String = "src/metamon_schema_ffi.erl"

/// The Erlang module that reads the number. It reads the variable once and
/// keeps the number in a persistent term, which every process reads without
/// copying. `metamon_tests` leaves a read of this term out of what makes a
/// test open.
pub const ffi_source: String =
  "-module(metamon_schema_ffi).
-export([active/0, added_by_metamon/0]).

added_by_metamon() -> true.

active() ->
    case persistent_term:get(metamon_schema_active, undefined) of
        undefined ->
            Number = try list_to_integer(os:getenv(\"METAMON_SCHEMA_ACTIVE\", \"0\"))
                     catch _:_ -> 0
                     end,
            persistent_term:put(metamon_schema_active, Number),
            Number;
        Number ->
            Number
    end.
"

/// `environment` with `variable` set to 0, no active mutant, unless it sets
/// the variable itself. A run must not take the number from the process
/// that starts it, which can be a test of a mutation run.
pub fn with_number(
  environment: List(#(String, String)),
) -> List(#(String, String)) {
  case list.key_find(environment, variable) {
    Ok(_) -> environment
    Error(Nil) -> [#(variable, "0"), ..environment]
  }
}

const prefix: String = "metamon_schema_"

/// A module with mutants built in, and the byte offsets, in the original
/// source, of the mutants it holds.
pub type Embedded {
  Embedded(source: String, offsets: List(Int))
}

/// A part of the source to replace, the offsets of the mutants in the new
/// text and the operators whose functions it calls, each with what its
/// mutant puts in its place.
type Patch {
  Patch(
    start: Int,
    end: Int,
    text: String,
    offsets: List(Int),
    operators: List(#(String, String)),
  )
}

/// Where an expression stands. `FirstOfAnd` is the first operand of an `&&`.
type Place {
  FirstOfAnd
  Elsewhere
}

/// The source and the mutants to build in, each with its number, by offset.
type Context {
  Context(source: BitArray, mutants: Dict(Int, #(Int, Mutant)))
}

/// `source` with `mutants`, which were found in it, built in, each under its
/// number. Some mutants are left out, and `Embedded.offsets` holds the
/// others. A mutant that changes the whole expression of an `assert`, or a
/// literal directly inside it, would change what a failed `assert` reports.
/// An `&&` or `||` outside a guard whose mutant changes which operands
/// belong together is not a change of one operator. `reorders` and
/// `operator_patch` say which other operators stay as they are, and
/// `guard_patch` which guards. A module that has the prefix of the added
/// names outside a comment is not built at all.
pub fn embed(
  source source: String,
  mutants mutants: List(#(Int, Mutant)),
) -> Result(Embedded, Nil) {
  // A module that uses a name with the prefix of the added ones could clash
  // with them.
  use <- bool.guard(names_added(source), Error(Nil))
  use parsed <- result.try(glance.module(source) |> result.replace_error(Nil))
  let bytes = bit_array.from_string(source)
  let context =
    Context(
      source: bytes,
      mutants: list.map(mutants, fn(pair) { #({ pair.1 }.offset, pair) })
        |> dict.from_list,
    )
  let patches =
    parsed.functions
    |> list.flat_map(fn(definition) { definition.definition.body })
    |> list.flat_map(statement_patches(_, context))
    |> list.sort(fn(left, right) { int.compare(left.start, right.start) })
  let size = bit_array.byte_size(bytes)
  use body <- result.map(splice(bytes, 0, size, patches))
  let operators = list.flat_map(patches, fn(patch) { patch.operators })
  Embedded(
    source: body <> definitions(list.unique(operators)),
    offsets: list.flat_map(patches, fn(patch) { patch.offsets }),
  )
}

/// Whether `source` has the prefix of the added names outside a comment.
fn names_added(source: String) -> Bool {
  string.split(source, "\n")
  |> list.any(fn(line) {
    case string.split_once(line, "//") {
      Ok(#(code, _)) -> string.contains(code, prefix)
      Error(Nil) -> string.contains(line, prefix)
    }
  })
}

fn statement_patches(
  statement: glance.Statement,
  context: Context,
) -> List(Patch) {
  statement_operands(statement)
  |> list.flat_map(fn(operand) { patches(operand.0, context, operand.1) })
}

/// The expressions of a statement that can hold a built-in mutant. A failed
/// `assert` reports its operands or arguments and says which of them are
/// literals, so its expression and a literal directly inside it stay as
/// they are.
fn statement_operands(
  statement: glance.Statement,
) -> List(#(glance.Expression, Place)) {
  let expression = mutant.statement_expression(statement)
  case statement {
    glance.Assert(..) ->
      operands(expression)
      |> list.filter(fn(operand) { !is_literal(operand.0) })
    _ -> [#(expression, Elsewhere)]
  }
}

fn is_literal(expression: glance.Expression) -> Bool {
  case expression {
    glance.Variable(name: "True", ..) | glance.Variable(name: "False", ..) ->
      True
    _ -> False
  }
}

/// The patch that builds in the mutant of `expression` and those inside it,
/// or the patches of those inside it when it has none.
fn patches(
  expression: glance.Expression,
  context: Context,
  place: Place,
) -> List(Patch) {
  case own_patch(expression, context, place) {
    Ok(patch) -> [patch]
    Error(Nil) ->
      list.flat_map(operands(expression), fn(operand) {
        patches(operand.0, context, operand.1)
      })
  }
}

/// The expressions directly inside `expression` that can hold a built-in
/// mutant, each with its place. The guard of a `case` clause is not among
/// them.
fn operands(
  expression: glance.Expression,
) -> List(#(glance.Expression, Place)) {
  case expression {
    glance.BinaryOperator(name: glance.And, left:, right:, ..) -> [
      #(left, FirstOfAnd),
      #(right, Elsewhere),
    ]
    glance.Block(statements:, ..) | glance.Fn(body: statements, ..) ->
      list.flat_map(statements, statement_operands)
    _ ->
      mutant.parts(expression)
      |> list.filter(fn(part) { !part.guard })
      |> list.map(fn(part) { #(part.expression, Elsewhere) })
  }
}

/// Whether the mutant of this operator changes how the source around it is
/// read. `||` binds less tightly than `&&`, so `a && b && c` with the first
/// operator changed is `a || { b && c }`, and `a || b || c` with the second
/// one changed is `a || { b && c }` too. No other mutant moves an operand.
fn regroups(
  operator: glance.BinaryOperator,
  left: glance.Expression,
  place: Place,
) -> Bool {
  case operator, left, place {
    glance.And, _, FirstOfAnd -> True
    glance.Or, glance.BinaryOperator(name: glance.Or, ..), _ -> True
    _, _, _ -> False
  }
}

/// Whether the mutant of this operator can change the order in which the
/// operands run. Before Gleam 1.18 a division or a remainder ran its second
/// operand first and, when that was zero, never ran the first one. A call
/// runs the first operand first, so a division, a remainder and a
/// multiplication, whose mutant is a division, are built in only when the
/// first operand does nothing but give a value.
fn reorders(operator: glance.BinaryOperator, left: glance.Expression) -> Bool {
  case operator {
    glance.MultInt
    | glance.DivInt
    | glance.RemainderInt
    | glance.MultFloat
    | glance.DivFloat -> !inert(left)
    _ -> False
  }
}

/// Whether running `expression` cannot fail, end the process or be noticed
/// in another way than by its value: a variable, a number or a string, a
/// field of such a value, or arithmetic and comparisons of such values.
fn inert(expression: glance.Expression) -> Bool {
  case expression {
    glance.Variable(..)
    | glance.Int(..)
    | glance.Float(..)
    | glance.String(..) -> True
    glance.FieldAccess(container: inner, ..)
    | glance.TupleIndex(tuple: inner, ..)
    | glance.NegateInt(value: inner, ..)
    | glance.NegateBool(value: inner, ..) -> inert(inner)
    glance.Block(statements: [glance.Expression(inner)], ..) -> inert(inner)
    glance.BinaryOperator(name:, left:, right:, ..) ->
      case name {
        // Arithmetic on floats ends the process when it overflows.
        glance.Pipe
        | glance.Concatenate
        | glance.AddFloat
        | glance.SubFloat
        | glance.MultFloat
        | glance.DivFloat -> False
        _ -> inert(left) && inert(right)
      }
    _ -> False
  }
}

fn own_patch(
  expression: glance.Expression,
  context: Context,
  place: Place,
) -> Result(Patch, Nil) {
  case expression {
    glance.Variable(location:, name: "True" as name)
    | glance.Variable(location:, name: "False" as name) -> {
      use number <- result.map(number_at(context, location.start))
      Patch(
        start: location.start,
        end: location.start + string.byte_size(name),
        text: call("bool", number, [name]),
        offsets: [location.start],
        operators: [#("bool", "")],
      )
    }
    glance.NegateBool(location:, value:) -> {
      use number <- result.try(number_at(context, location.start))
      let end = mutant.location(value).end
      use inner <- result.map(
        render(context, location.start + 1, end, [#(value, Elsewhere)]),
      )
      Patch(
        start: location.start,
        end:,
        text: call("!", number, [inner.text]),
        offsets: [location.start, ..inner.offsets],
        operators: [#("!", ""), ..inner.operators],
      )
    }
    glance.BinaryOperator(name:, left:, right:, ..) ->
      case regroups(name, left, place) || reorders(name, left) {
        True -> Error(Nil)
        False -> operator_patch(name, left, right, context)
      }
    glance.Case(location:, clauses:, ..) ->
      case_patch(expression, location, clauses, context)
    _ -> Error(Nil)
  }
}

fn number_at(context: Context, offset: Int) -> Result(Int, Nil) {
  dict.get(context.mutants, offset) |> result.map(fn(pair) { pair.0 })
}

/// The variable that holds the number of the active mutant in the guards of
/// one `case`.
const number_name: String = "metamon_schema_number"

/// A guard cannot call a function, so a `case` with a mutant in a guard goes
/// into a block that reads the number of the active mutant first, and its
/// guards compare with that variable.
fn case_patch(
  expression: glance.Expression,
  location: glance.Span,
  clauses: List(glance.Clause),
  context: Context,
) -> Result(Patch, Nil) {
  let guards =
    list.filter_map(clauses, fn(clause) {
      option.to_result(clause.guard, Nil)
      |> result.try(guard_patch(_, context))
    })
  use <- bool.guard(guards == [], Error(Nil))
  let inner =
    list.flat_map(operands(expression), fn(operand) {
      patches(operand.0, context, operand.1)
    })
    |> list.append(guards)
    |> list.sort(fn(left, right) { int.compare(left.start, right.start) })
  use text <- result.map(splice(
    context.source,
    location.start,
    location.end,
    inner,
  ))
  Patch(
    start: location.start,
    end: location.end,
    text: "{ let "
      <> number_name
      <> " = "
      <> prefix
      <> "active() "
      <> text
      <> " }",
    offsets: list.flat_map(inner, fn(patch) { patch.offsets }),
    operators: [
      #("case", ""),
      ..list.flat_map(inner, fn(patch) { patch.operators })
    ],
  )
}

/// The most mutants one guard holds. The guard is written once for each.
const guard_limit: Int = 12

/// A guard that is true when the guard with the active mutant applied is
/// true: one copy of the guard for each of its mutants and one without a
/// mutant, each behind a test of the number. The copies stand on one line,
/// and the line breaks of the guard follow them.
fn guard_patch(
  guard: glance.Expression,
  context: Context,
) -> Result(Patch, Nil) {
  let glance.Span(start:, end:) = mutant.location(guard)
  use text <- result.try(slice(context.source, start, end))
  let inside =
    mutant.offsets(guard, context.source)
    |> list.filter_map(dict.get(context.mutants, _))
    |> list.sort(fn(left, right) { int.compare(left.0, right.0) })
  let lines = list.length(string.split(text, "\n")) - 1
  let fits =
    inside != []
    && list.length(inside) <= guard_limit
    && !string.contains(text, "//")
    && { lines == 0 || !string.contains(text, "\"") }
  use <- bool.guard(!fits, Error(Nil))
  let on_one_line = fn(text) { "{ " <> string.replace(text, "\n", " ") <> " }" }
  use copies <- result.map(
    list.try_map(inside, fn(pair) {
      let #(number, found) = pair
      let relative = mutant.Mutant(..found, offset: found.offset - start)
      use mutated <- result.map(mutant.apply(source: text, mutant: relative))
      number_name
      <> " == "
      <> int.to_string(number)
      <> " && "
      <> on_one_line(mutated)
    }),
  )
  let unmutated =
    list.map(inside, fn(pair) { number_name <> " != " <> int.to_string(pair.0) })
    |> list.append([on_one_line(text)])
    |> string.join(" && ")
  Patch(
    start:,
    end:,
    text: string.join(list.append(copies, [unmutated]), " || ")
      <> string.repeat("\n", lines),
    offsets: list.map(inside, fn(pair) { { pair.1 }.offset }),
    operators: [],
  )
}

fn operator_patch(
  operator: glance.BinaryOperator,
  left: glance.Expression,
  right: glance.Expression,
  context: Context,
) -> Result(Patch, Nil) {
  use site <- result.try(mutant.operator_site(
    operator,
    left,
    right,
    context.source,
  ))
  use number <- result.try(number_at(context, site.offset))
  // Without a space on each side the replacement could join a neighbour
  // into another token, as in `a <=-b`.
  let spaced = fn(at) {
    case slice(context.source, at, at + 1) {
      Ok(" ") | Ok("\n") | Ok("\t") | Ok("\r") -> Ok(Nil)
      _ -> Error(Nil)
    }
  }
  use _ <- result.try(spaced(site.offset - 1))
  use _ <- result.try(spaced(site.offset + string.byte_size(site.text)))
  let start = mutant.location(left).start
  let end = mutant.location(right).end
  // The text between an operand and the operator can hold a comment, and its
  // line breaks keep the later lines in place.
  let first = case operator {
    glance.And -> #(left, FirstOfAnd)
    _ -> #(left, Elsewhere)
  }
  use before <- result.try(render(context, start, site.offset, [first]))
  use after <- result.map(
    render(context, site.offset + string.byte_size(site.text), end, [
      #(right, Elsewhere),
    ]),
  )
  let text = case site.text {
    // The second operand runs only when the first one does not decide.
    "&&" | "||" ->
      "case "
      <> call(site.text, number, [before.text])
      <> " { 0 -> False 1 -> True _ ->"
      <> after.text
      <> " }"
    _ -> call(site.text, number, [before.text, after.text])
  }
  Patch(
    start:,
    end:,
    text:,
    offsets: [site.offset, ..list.append(before.offsets, after.offsets)],
    operators: [
      #(site.text, site.replacement),
      ..list.append(before.operators, after.operators)
    ],
  )
}

/// The source from `start` to `end` with the mutants of `expressions`, which
/// lie in it, built in. Each expression comes with its place.
fn render(
  context: Context,
  start: Int,
  end: Int,
  expressions: List(#(glance.Expression, Place)),
) -> Result(Patch, Nil) {
  let inner =
    list.flat_map(expressions, fn(operand) {
      patches(operand.0, context, operand.1)
    })
  use text <- result.map(splice(context.source, start, end, inner))
  Patch(
    start:,
    end:,
    text:,
    offsets: list.flat_map(inner, fn(patch) { patch.offsets }),
    operators: list.flat_map(inner, fn(patch) { patch.operators }),
  )
}

/// The bytes of `source` from `start` to `end` with `patches`, which are in
/// source order and do not overlap, put in.
fn splice(
  source: BitArray,
  start: Int,
  end: Int,
  patches: List(Patch),
) -> Result(String, Nil) {
  case patches {
    [] -> slice(source, start, end)
    [patch, ..rest] -> {
      use head <- result.try(slice(source, start, patch.start))
      use tail <- result.map(splice(source, patch.end, end, rest))
      head <> patch.text <> tail
    }
  }
}

fn slice(source: BitArray, start: Int, end: Int) -> Result(String, Nil) {
  bit_array.slice(source, start, end - start)
  |> result.try(bit_array.to_string)
}

fn call(operator: String, number: Int, arguments: List(String)) -> String {
  function_name(operator)
  <> "("
  <> string.join([int.to_string(number), ..arguments], ",")
  <> ")"
}

fn function_name(operator: String) -> String {
  prefix
  <> case operator {
    "bool" -> "bool"
    "!" -> "not"
    "&&" -> "and"
    "||" -> "or"
    "==" -> "eq"
    "!=" -> "ne"
    "<" -> "lt"
    "<=" -> "le"
    ">" -> "gt"
    ">=" -> "ge"
    "<." -> "lt_float"
    "<=." -> "le_float"
    ">." -> "gt_float"
    ">=." -> "ge_float"
    "+" -> "add"
    "-" -> "sub"
    "*" -> "mul"
    "/" -> "div"
    "%" -> "rem"
    "+." -> "add_float"
    "-." -> "sub_float"
    "*." -> "mul_float"
    _ -> "div_float"
  }
}

/// The functions that the calls for `operators` need, as the text to add at
/// the end of a module.
fn definitions(operators: List(#(String, String))) -> String {
  case operators {
    [] -> ""
    _ ->
      "\n@external(erlang, \"metamon_schema_ffi\", \"active\")\nfn "
      <> prefix
      <> "active() -> Int\n"
      <> string.concat(list.map(operators, definition))
  }
}

fn definition(pair: #(String, String)) -> String {
  let #(operator, replacement) = pair
  let name = function_name(operator)
  let choose = fn(parameters, mutated, original) {
    "\nfn "
    <> name
    <> "(number: Int, "
    <> parameters
    <> " {\n  case "
    <> prefix
    <> "active() == number {\n    True -> "
    <> mutated
    <> "\n    False -> "
    <> original
    <> "\n  }\n}\n"
  }
  case operator {
    // A `case` only reads the number.
    "case" -> ""
    "bool" -> choose("value: Bool) -> Bool", "!value", "value")
    "!" -> choose("value: Bool) -> Bool", "value", "!value")
    // 0 is False, 1 is True and 2 is the value of the second operand.
    "&&" -> choose("left: Bool) -> Int", and_or("||"), and_or("&&"))
    "||" -> choose("left: Bool) -> Int", and_or("&&"), and_or("||"))
    _ -> {
      let #(operand, value) = types(operator)
      choose(
        "left: " <> operand <> ", right: " <> operand <> ") -> " <> value,
        "left " <> replacement <> " right",
        "left " <> operator <> " right",
      )
    }
  }
}

fn and_or(operator: String) -> String {
  case operator {
    "&&" -> "case left { True -> 2 False -> 0 }"
    _ -> "case left { True -> 1 False -> 2 }"
  }
}

/// The types of the operands and of the value of `operator`.
fn types(operator: String) -> #(String, String) {
  case operator {
    "==" | "!=" -> #("a", "Bool")
    "<" | "<=" | ">" | ">=" -> #("Int", "Bool")
    "<." | "<=." | ">." | ">=." -> #("Float", "Bool")
    "+" | "-" | "*" | "/" | "%" -> #("Int", "Int")
    _ -> #("Float", "Float")
  }
}

// Choosing the mutants to build in --------------------------------------------

/// The numbers of the mutants built in, and every module, by its path, as it
/// goes into a copy: with mutants built in or as it was.
pub type Plan {
  Plan(built: Set(Int), sources: Dict(String, String))
}

/// The most mutants one module holds. The compiler needs about 50 MiB more
/// for every 1000 of them (scripts/schema_scaling.py measures it), and each
/// copy of the project compiles at the same time.
pub const module_limit: Int = 5000

/// Builds `candidates`, each with its number, into `sources`. A module that
/// cannot hold a mutant stays as it was, and a module holds its first
/// `module_limit` candidates at most.
pub fn plan(
  candidates: List(#(Int, Mutant)),
  sources: Dict(String, String),
) -> Plan {
  dict.fold(sources, Plan(built: set.new(), sources:), fn(plan, file, source) {
    let mutants =
      list.filter(candidates, fn(pair) { { pair.1 }.file == file })
      |> list.take(module_limit)
    case embed(source:, mutants:) {
      Ok(Embedded(offsets: [_, ..] as offsets, source: text)) ->
        Plan(
          built: list.filter(mutants, fn(pair) {
            list.contains(offsets, { pair.1 }.offset)
          })
            |> list.map(fn(pair) { pair.0 })
            |> set.from_list
            |> set.union(plan.built),
          sources: dict.insert(plan.sources, file, text),
        )
      _ -> plan
    }
  })
}

/// What the compiler did with a plan. `Rejected` carries its output, and
/// `Stopped` says that it did not finish.
pub type Build {
  Compiled
  Rejected(output: String)
  Stopped
}

/// The plan for `candidates` that `build` compiles. When `build` rejects a
/// plan, the mutants on the lines its output names are left out and it runs
/// again, at most `rounds` more times. A plan without a mutant comes back
/// when the compiler stops, names no mutant or rejects the last round.
pub fn settle(
  candidates: List(#(Int, Mutant)),
  sources: Dict(String, String),
  rounds: Int,
  build: fn(Plan) -> Result(Build, error),
) -> Result(Plan, error) {
  let plan = plan(candidates, sources)
  let nothing = Plan(built: set.new(), sources:)
  use <- bool.guard(set.is_empty(plan.built), Ok(nothing))
  use built <- result.try(build(plan))
  case built {
    Compiled -> Ok(plan)
    Stopped -> Ok(nothing)
    Rejected(output) -> {
      let kept =
        list.filter(candidates, fn(pair) { set.contains(plan.built, pair.0) })
      case without_failed(kept, output), rounds {
        [], _ | _, 0 -> Ok(nothing)
        fewer, _ -> settle(fewer, sources, rounds - 1, build)
      }
    }
  }
}

/// The path and the line of each place that the output of a failed
/// `gleam build` points at.
pub fn failed_lines(output: String) -> List(#(String, Int)) {
  string.split(output, "\n")
  |> list.filter_map(fn(line) {
    use #(_, place) <- result.try(string.split_once(line, "┌─ "))
    case list.reverse(string.split(string.trim(place), ":")) {
      [_, number, ..path] -> {
        use number <- result.map(int.parse(number))
        #(string.join(list.reverse(path), ":"), number)
      }
      _ -> Error(Nil)
    }
  })
}

/// `candidates` without those that made `gleam build` fail with `output`:
/// the mutants on the lines the compiler points at or, when no mutant is on
/// one of them, every mutant of the modules it names. Empty when that leaves
/// out nothing, since the same build would fail again.
pub fn without_failed(
  candidates: List(#(Int, Mutant)),
  output: String,
) -> List(#(Int, Mutant)) {
  let failed = failed_lines(output)
  let in_file = fn(mutant: Mutant, path: String) {
    path == mutant.file || string.ends_with(path, "/" <> mutant.file)
  }
  let on_line = fn(pair: #(Int, Mutant)) {
    list.any(failed, fn(place) {
      in_file(pair.1, place.0) && place.1 == { pair.1 }.line
    })
  }
  let in_module = fn(pair: #(Int, Mutant)) {
    list.any(failed, fn(place) { in_file(pair.1, place.0) })
  }
  let kept = case list.any(candidates, on_line) {
    True -> list.filter(candidates, fn(pair) { !on_line(pair) })
    False -> list.filter(candidates, fn(pair) { !in_module(pair) })
  }
  case list.length(kept) == list.length(candidates) {
    True -> []
    False -> kept
  }
}
