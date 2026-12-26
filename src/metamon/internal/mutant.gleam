//// Finds the mutants of one Gleam module and applies them. A mutant changes
//// one operator, drops one `!`, or flips one boolean literal. The module is
//// parsed with glance, so import paths, patterns, strings and bit array
//// options are never changed.

import glance
import gleam/bit_array
import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string

/// One change to one module. `line` is 1-based. `text` is the trimmed source
/// line and `column` is the byte offset of the change in that trimmed line,
/// so the pair identifies a mutant even after the code moves to another line.
/// `function_lines` is the first and the last line of the function.
pub type Mutant {
  Mutant(
    file: String,
    offset: Int,
    length: Int,
    replacement: String,
    line: Int,
    text: String,
    column: Int,
    function: String,
    function_lines: #(Int, Int),
    mutator: String,
  )
}

/// The byte offset and length of the text to replace, and what replaces it.
type Edit {
  Edit(offset: Int, length: Int, replacement: String)
}

/// Every mutant of `source`, the contents of `file`, in source order.
pub fn find(
  file file: String,
  source source: String,
) -> Result(List(Mutant), glance.Error) {
  use parsed <- result.map(glance.module(source))
  let bytes = bit_array.from_string(source)
  let found =
    list.map(parsed.functions, fn(definition) {
      let function = definition.definition
      #(function, list.flat_map(function.body, statement_edits(_, bytes)))
    })
  // The lines are read once for every offset, not once per mutant.
  let lines =
    list.flat_map(found, fn(pair) {
      let #(function, edits) = pair
      [
        function.location.start,
        function.location.end,
        ..list.map(edits, fn(edit) { edit.offset })
      ]
    })
    |> lines_at(source, _)
  let number = fn(offset) {
    dict.get(lines, offset)
    |> result.map(fn(line) { line.number })
    |> result.unwrap(0)
  }
  list.flat_map(found, fn(pair) {
    let #(function, edits) = pair
    let function_lines = #(
      number(function.location.start),
      number(function.location.end),
    )
    list.filter_map(edits, fn(edit) {
      use line <- result.try(dict.get(lines, edit.offset))
      to_mutant(edit, file, function.name, function_lines, line, bytes)
    })
  })
  |> list.sort(fn(left, right) { int.compare(left.offset, right.offset) })
}

/// One line of a module: its 1-based number, the byte offset of its start
/// and its text without the line break.
type Line {
  Line(number: Int, start: Int, text: String)
}

/// The line that holds the byte at each of `offsets`, by offset. The byte of
/// a line break belongs to the line it ends.
fn lines_at(source: String, offsets: List(Int)) -> Dict(Int, Line) {
  let #(_, lines) =
    string.split(source, "\n")
    |> list.index_fold(#(0, []), fn(state, text, index) {
      let #(start, lines) = state
      #(start + string.byte_size(text) + 1, [
        Line(number: index + 1, start:, text:),
        ..lines
      ])
    })
  sweep(list.reverse(lines), list.sort(offsets, int.compare), dict.new())
}

/// Walks the lines and the sorted offsets together.
fn sweep(
  lines: List(Line),
  offsets: List(Int),
  found: Dict(Int, Line),
) -> Dict(Int, Line) {
  case lines, offsets {
    [line, ..later], [offset, ..rest] ->
      case offset <= line.start + string.byte_size(line.text) {
        True -> sweep(lines, rest, dict.insert(found, offset, line))
        False -> sweep(later, offsets, found)
      }
    _, _ -> found
  }
}

/// `source` with `mutant` applied. Fails only when the mutant was found in a
/// different source.
pub fn apply(
  source source: String,
  mutant mutant: Mutant,
) -> Result(String, Nil) {
  let bytes = bit_array.from_string(source)
  let end = mutant.offset + mutant.length
  use head <- result.try(bit_array.slice(bytes, 0, mutant.offset))
  use tail <- result.try(bit_array.slice(
    bytes,
    end,
    bit_array.byte_size(bytes) - end,
  ))
  bit_array.concat([head, bit_array.from_string(mutant.replacement), tail])
  |> bit_array.to_string
}

/// The mutant that `edit`, which is on `line`, makes. `text` is the trimmed
/// line and `column` the bytes between its first character and the edit.
fn to_mutant(
  edit: Edit,
  file: String,
  function: String,
  function_lines: #(Int, Int),
  line: Line,
  source: BitArray,
) -> Result(Mutant, Nil) {
  use original <- result.try(slice_text(source, edit.offset, edit.length))
  use before <- result.map(slice_text(
    bit_array.from_string(line.text),
    0,
    edit.offset - line.start,
  ))
  let mutator = case edit.replacement {
    "" -> "drop " <> original
    replacement -> original <> " -> " <> replacement
  }
  Mutant(
    file:,
    offset: edit.offset,
    length: edit.length,
    replacement: edit.replacement,
    line: line.number,
    text: string.trim(line.text),
    column: string.byte_size(string.trim_start(before)),
    function:,
    function_lines:,
    mutator:,
  )
}

fn slice_text(
  source: BitArray,
  offset: Int,
  length: Int,
) -> Result(String, Nil) {
  bit_array.slice(source, offset, length)
  |> result.try(bit_array.to_string)
}

fn statement_edits(
  statement: glance.Statement,
  source: BitArray,
) -> List(Edit) {
  edits(statement_expression(statement), source)
}

/// The expression of `statement` that is searched for mutants.
pub fn statement_expression(statement: glance.Statement) -> glance.Expression {
  case statement {
    glance.Use(function:, ..) -> function
    glance.Assignment(value:, ..) -> value
    glance.Assert(expression:, ..) -> expression
    glance.Expression(expression) -> expression
  }
}

/// The byte offsets of the mutants of `expression` and of those inside it.
pub fn offsets(expression: glance.Expression, source: BitArray) -> List(Int) {
  edits(expression, source) |> list.map(fn(edit) { edit.offset })
}

fn edits(expression: glance.Expression, source: BitArray) -> List(Edit) {
  list.append(
    own_edits(expression, source),
    list.flat_map(parts(expression), fn(part) { edits(part.expression, source) }),
  )
}

/// The mutant of `expression` itself, without those inside it.
fn own_edits(expression: glance.Expression, source: BitArray) -> List(Edit) {
  case expression {
    glance.Variable(location:, name: "True") -> [
      Edit(offset: location.start, length: 4, replacement: "False"),
    ]
    glance.Variable(location:, name: "False") -> [
      Edit(offset: location.start, length: 5, replacement: "True"),
    ]
    glance.NegateBool(location:, ..) -> [
      Edit(offset: location.start, length: 1, replacement: ""),
    ]
    glance.BinaryOperator(name:, left:, right:, ..) ->
      case operator_site(name, left, right, source) {
        Ok(Site(offset:, text:, replacement:)) -> [
          Edit(offset:, length: string.byte_size(text), replacement:),
        ]
        Error(Nil) -> []
      }
    _ -> []
  }
}

/// An expression directly inside another one. `guard` marks the guard of a
/// `case` clause, where a function cannot be called.
pub type Part {
  Part(expression: glance.Expression, guard: Bool)
}

/// The expressions directly inside `expression` that are searched for
/// mutants, in source order within each kind.
pub fn parts(expression: glance.Expression) -> List(Part) {
  case expression {
    glance.Case(subjects:, clauses:, ..) ->
      list.append(
        plain(subjects),
        list.flat_map(clauses, fn(clause) {
          list.append(
            option.values([clause.guard])
              |> list.map(Part(expression: _, guard: True)),
            plain([clause.body]),
          )
        }),
      )
    _ -> plain(plain_parts(expression))
  }
}

fn plain(expressions: List(glance.Expression)) -> List(Part) {
  list.map(expressions, Part(expression: _, guard: False))
}

fn plain_parts(expression: glance.Expression) -> List(glance.Expression) {
  case expression {
    glance.NegateBool(value:, ..) | glance.NegateInt(value:, ..) -> [value]
    glance.BinaryOperator(left:, right:, ..) -> [left, right]
    glance.Block(statements:, ..) -> list.map(statements, statement_expression)
    glance.Fn(body:, ..) -> list.map(body, statement_expression)
    glance.Tuple(elements:, ..) -> elements
    glance.List(elements:, rest:, ..) ->
      list.append(elements, option.values([rest]))
    glance.RecordUpdate(record:, fields:, ..) -> [
      record,
      ..option.values(list.map(fields, fn(field) { field.item }))
    ]
    glance.FieldAccess(container:, ..) -> [container]
    glance.Call(function:, arguments:, ..) -> [
      function,
      ..field_items(arguments)
    ]
    glance.TupleIndex(tuple:, ..) -> [tuple]
    glance.FnCapture(function:, arguments_before:, arguments_after:, ..) -> [
      function,
      ..list.append(field_items(arguments_before), field_items(arguments_after))
    ]
    glance.BitString(segments:, ..) ->
      list.map(segments, fn(segment) { segment.0 })
    glance.Case(..)
    | glance.Int(..)
    | glance.Float(..)
    | glance.String(..)
    | glance.Variable(..)
    | glance.Panic(..)
    | glance.Todo(..)
    | glance.Echo(..) -> []
  }
}

fn field_items(
  fields: List(glance.Field(glance.Expression)),
) -> List(glance.Expression) {
  list.filter_map(fields, fn(field) {
    case field {
      glance.LabelledField(item:, ..) | glance.UnlabelledField(item:) ->
        Ok(item)
      glance.ShorthandField(..) -> Error(Nil)
    }
  })
}

/// The replacements, in the style of gremlins and Stryker. Pipes and string
/// concatenation are left alone.
fn replacement(operator: glance.BinaryOperator) -> Option(#(String, String)) {
  case operator {
    glance.And -> Some(#("&&", "||"))
    glance.Or -> Some(#("||", "&&"))
    glance.Eq -> Some(#("==", "!="))
    glance.NotEq -> Some(#("!=", "=="))
    glance.LtInt -> Some(#("<", "<="))
    glance.LtEqInt -> Some(#("<=", "<"))
    glance.GtInt -> Some(#(">", ">="))
    glance.GtEqInt -> Some(#(">=", ">"))
    glance.LtFloat -> Some(#("<.", "<=."))
    glance.LtEqFloat -> Some(#("<=.", "<."))
    glance.GtFloat -> Some(#(">.", ">=."))
    glance.GtEqFloat -> Some(#(">=.", ">."))
    glance.AddInt -> Some(#("+", "-"))
    glance.SubInt -> Some(#("-", "+"))
    glance.MultInt -> Some(#("*", "/"))
    glance.DivInt -> Some(#("/", "*"))
    glance.RemainderInt -> Some(#("%", "*"))
    glance.AddFloat -> Some(#("+.", "-."))
    glance.SubFloat -> Some(#("-.", "+."))
    glance.MultFloat -> Some(#("*.", "/."))
    glance.DivFloat -> Some(#("/.", "*."))
    glance.Pipe | glance.Concatenate -> None
  }
}

/// Where the operator of a binary expression is, its text and what a mutant
/// puts in its place.
pub type Site {
  Site(offset: Int, text: String, replacement: String)
}

/// The operator between `left` and `right`, when it has a mutant. glance
/// records where the operands are, not the operator, so the operator is the
/// first occurrence of its text between them outside a comment.
pub fn operator_site(
  operator: glance.BinaryOperator,
  left: glance.Expression,
  right: glance.Expression,
  source: BitArray,
) -> Result(Site, Nil) {
  let start = location(left).end
  use #(text, with) <- result.try(option.to_result(replacement(operator), Nil))
  use gap <- result.try(slice_text(source, start, location(right).start - start))
  use at <- result.map(find_operator(gap, text, 0))
  Site(offset: start + at, text:, replacement: with)
}

fn find_operator(gap: String, text: String, at: Int) -> Result(Int, Nil) {
  case gap {
    "" -> Error(Nil)
    "//" <> _ -> {
      use #(comment, rest) <- result.try(string.split_once(gap, "\n"))
      find_operator(rest, text, at + string.byte_size(comment) + 1)
    }
    _ ->
      case string.starts_with(gap, text) {
        True -> Ok(at)
        False -> {
          use #(first, rest) <- result.try(string.pop_grapheme(gap))
          find_operator(rest, text, at + string.byte_size(first))
        }
      }
  }
}

/// Where `expression` is in the source.
pub fn location(expression: glance.Expression) -> glance.Span {
  case expression {
    glance.Int(location:, ..)
    | glance.Float(location:, ..)
    | glance.String(location:, ..)
    | glance.Variable(location:, ..)
    | glance.NegateInt(location:, ..)
    | glance.NegateBool(location:, ..)
    | glance.Block(location:, ..)
    | glance.Panic(location:, ..)
    | glance.Todo(location:, ..)
    | glance.Tuple(location:, ..)
    | glance.List(location:, ..)
    | glance.Fn(location:, ..)
    | glance.RecordUpdate(location:, ..)
    | glance.FieldAccess(location:, ..)
    | glance.Call(location:, ..)
    | glance.TupleIndex(location:, ..)
    | glance.FnCapture(location:, ..)
    | glance.BitString(location:, ..)
    | glance.Case(location:, ..)
    | glance.BinaryOperator(location:, ..)
    | glance.Echo(location:, ..) -> location
  }
}
