//// The diff of two outputs in a failure report. It works on the texts
//// `string.inspect` gives, so it needs no formatter per type: two lists or
//// two tuples are compared element by element, anything else as a whole.

import gleam/int
import gleam/list
import gleam/string

/// Render the differences of two values rendered with `string.inspect`:
/// `= ` before a text both sides share, `- ` and `+ ` before the left and
/// the right text otherwise. The elements of two lists come under `[#0]`,
/// `[#1]` and so on, those of two tuples under `#.0`, `#.1` and so on, with
/// `·` for an element only one side has.
pub fn render(left: String, right: String) -> String {
  let both = fn(is_shape) { is_shape(left) && is_shape(right) }
  case left == right, both(is_list_inspect), both(is_tuple_inspect) {
    False, True, _ ->
      render_items(list_items(left), list_items(right), fn(index) {
        "[#" <> index <> "]"
      })
    False, _, True ->
      render_items(tuple_items(left), tuple_items(right), fn(index) {
        "#." <> index
      })
    _, _, _ -> render_pair(left, right, "")
  }
}

fn is_list_inspect(s: String) -> Bool {
  string.starts_with(s, "[") && string.ends_with(s, "]")
}

fn is_tuple_inspect(s: String) -> Bool {
  string.starts_with(s, "#(") && string.ends_with(s, ")")
}

fn list_items(inspected: String) -> List(String) {
  split_top_level(inspected |> string.drop_start(1) |> string.drop_end(1))
}

fn tuple_items(inspected: String) -> List(String) {
  split_top_level(inspected |> string.drop_start(2) |> string.drop_end(1))
}

fn render_items(
  left: List(String),
  right: List(String),
  label: fn(String) -> String,
) -> String {
  pad_and_zip(left, right, [])
  |> list.index_map(fn(pair, index) {
    label(int.to_string(index)) <> "\n" <> render_pair(pair.0, pair.1, "  ")
  })
  |> string.join("\n")
}

/// The elements in pairs, with `·` where one side has run out.
fn pad_and_zip(
  left: List(String),
  right: List(String),
  acc: List(#(String, String)),
) -> List(#(String, String)) {
  case left, right {
    [], [] -> list.reverse(acc)
    [], [r, ..rest] -> pad_and_zip([], rest, [#("·", r), ..acc])
    [l, ..rest], [] -> pad_and_zip(rest, [], [#(l, "·"), ..acc])
    [l, ..left], [r, ..right] -> pad_and_zip(left, right, [#(l, r), ..acc])
  }
}

fn render_pair(left: String, right: String, indent: String) -> String {
  case left == right {
    True -> indent <> "= " <> left
    False -> indent <> "- " <> left <> "\n" <> indent <> "+ " <> right
  }
}

/// The items of the inside of a list or a tuple: its text split at the
/// commas outside nested values and strings.
fn split_top_level(inner: String) -> List(String) {
  walk_and_split(string.to_graphemes(inner), Outside, 0, [], [])
}

/// Where `walk_and_split` is relative to string literals: commas and
/// brackets inside `"..."` do not split, and `\` escapes the next
/// character. Outside strings, `[`, `(` and each `<` of `<<` open a level.
type Scan {
  Outside
  InString
  Escaped
}

/// `acc` holds the current item's graphemes in reverse.
fn walk_and_split(
  graphemes: List(String),
  scan: Scan,
  depth: Int,
  acc: List(String),
  results: List(String),
) -> List(String) {
  case graphemes {
    [] -> finish_split(acc, results)
    [first, ..rest] ->
      case scan, first, depth {
        Escaped, _, _ ->
          walk_and_split(rest, InString, depth, [first, ..acc], results)
        InString, "\\", _ ->
          walk_and_split(rest, Escaped, depth, [first, ..acc], results)
        InString, "\"", _ ->
          walk_and_split(rest, Outside, depth, [first, ..acc], results)
        InString, _, _ ->
          walk_and_split(rest, InString, depth, [first, ..acc], results)
        Outside, "\"", _ ->
          walk_and_split(rest, InString, depth, [first, ..acc], results)
        Outside, "[", _ | Outside, "(", _ | Outside, "<", _ ->
          walk_and_split(rest, Outside, depth + 1, [first, ..acc], results)
        Outside, "]", d | Outside, ")", d | Outside, ">", d if d > 0 ->
          walk_and_split(rest, Outside, d - 1, [first, ..acc], results)
        Outside, ",", 0 ->
          walk_and_split(rest, Outside, 0, [], [item_text(acc), ..results])
        Outside, _, _ ->
          walk_and_split(rest, Outside, depth, [first, ..acc], results)
      }
  }
}

fn item_text(reversed: List(String)) -> String {
  reversed |> list.reverse |> string.concat |> string.trim
}

fn finish_split(acc: List(String), results: List(String)) -> List(String) {
  case item_text(acc) {
    "" -> list.reverse(results)
    trimmed -> list.reverse([trimmed, ..results])
  }
}
