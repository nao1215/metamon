//// Regression file format: a small TOML-flavoured human-readable
//// log of past failures, recorded as `(seed, run_index, size,
//// edge_index)` reproduction keys (no values are serialised).
////
//// Files are append-only from the runner's perspective; the user
//// can manually delete or edit them.
////
//// Schema (current version: 2):
////
//// ```
//// schema_version = 2
//// # optional comment lines and blank lines tolerated above [[failures]]
//// [[failures]]
//// mr          = "<test name or relation name>"
//// config_seed = <integer (canonical 32-bit PRNG state)>
//// run_index   = <integer>
//// size        = <integer>
//// max_size    = <integer (version 2; read as 99 when absent)>
//// edge_index  = none | <integer>
//// note        = "<rendered failing input, optional>"
//// recorded    = "<microsecond timestamp>"
//// ```
////
//// Multiple `[[failures]]` blocks accumulate one per failure across
//// runs. `schema_version` may be omitted on legacy v0 files; the
//// parser accepts v0, v1 and v2, and reads no entries from a later one.

import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string

/// Highest schema version this build can read and write.
const current_schema_version: Int = 2

/// `max_size` of entries written before it was recorded (the default).
const legacy_max_size: Int = 99

/// One regression entry. The runner re-runs each entry at the start
/// of the next session before falling back to fresh random inputs.
pub type Entry {
  Entry(
    mr_name: String,
    config_seed: Int,
    run_index: Int,
    size: Int,
    /// The run's `max_size`; the same seed and size generate a
    /// different value under another `max_size`.
    max_size: Int,
    edge_index: Option(Int),
    note: Option(String),
    recorded: String,
  )
}

/// Render an entry as a TOML `[[failures]]` block.
pub fn render(entry: Entry) -> String {
  let edge_part = case entry.edge_index {
    None -> "edge_index = none"
    Some(i) -> "edge_index = " <> int.to_string(i)
  }
  let note_part = case entry.note {
    None -> ""
    Some(text) -> "\nnote        = " <> escape_string(text)
  }
  string.concat([
    "[[failures]]\n",
    "mr          = ",
    escape_string(entry.mr_name),
    "\n",
    "config_seed = ",
    int.to_string(entry.config_seed),
    "\n",
    "run_index   = ",
    int.to_string(entry.run_index),
    "\n",
    "size        = ",
    int.to_string(entry.size),
    "\n",
    "max_size    = ",
    int.to_string(entry.max_size),
    "\n",
    edge_part,
    note_part,
    "\nrecorded    = ",
    escape_string(entry.recorded),
    "\n",
  ])
}

/// Parse the contents of a regression file into a list of entries.
/// Malformed `[[failures]]` blocks are skipped, since the file is also
/// human-edited.
///
/// A file whose `schema_version` is malformed or unknown (written by a
/// newer metamon) gives no entries: misreading a later format is worse than
/// skipping the replay. A v0 file has no `schema_version` line.
pub fn parse(contents: String) -> List(Entry) {
  case is_readable_version(contents) {
    True ->
      string.split(contents, "[[failures]]")
      |> list.filter_map(parse_block)
    False -> []
  }
}

/// Header line emitted as the first line of a freshly-written
/// regression file. Existing v0 files (no header) are left alone by
/// the runner — only newly created files carry the version line.
pub fn version_header() -> String {
  "schema_version = " <> int.to_string(current_schema_version)
}

fn is_readable_version(contents: String) -> Bool {
  let first_line = case string.split_once(contents, "\n") {
    Ok(#(first, _)) -> first
    Error(Nil) -> contents
  }
  case parse_pair(first_line) {
    Ok(#("schema_version", version)) ->
      case int.parse(version) {
        Ok(version) -> version >= 1 && version <= current_schema_version
        Error(Nil) -> False
      }
    Ok(_) | Error(Nil) -> True
  }
}

fn parse_block(raw: String) -> Result(Entry, Nil) {
  let pairs = parse_lines(raw)
  let integer = fn(name) { list.key_find(pairs, name) |> result.try(int.parse) }
  use mr_name <- result.try(list.key_find(pairs, "mr"))
  use config_seed <- result.try(integer("config_seed"))
  use run_index <- result.try(integer("run_index"))
  use size <- result.try(integer("size"))
  use edge_index <- result.try(
    list.key_find(pairs, "edge_index") |> result.try(parse_edge),
  )
  use recorded <- result.map(list.key_find(pairs, "recorded"))
  Entry(
    mr_name: strip_quotes(mr_name),
    config_seed:,
    run_index:,
    size:,
    max_size: lookup_max_size(pairs),
    edge_index:,
    note: lookup_note(pairs),
    recorded: strip_quotes(recorded),
  )
}

fn lookup_max_size(pairs: List(#(String, String))) -> Int {
  case list.key_find(pairs, "max_size") |> result.try(int.parse) {
    Ok(n) if n > 0 -> n
    _ -> legacy_max_size
  }
}

fn lookup_note(pairs: List(#(String, String))) -> Option(String) {
  list.key_find(pairs, "note")
  |> result.map(strip_quotes)
  |> option.from_result
}

fn parse_lines(block: String) -> List(#(String, String)) {
  string.split(block, "\n")
  |> list.filter_map(parse_pair)
}

fn parse_pair(line: String) -> Result(#(String, String), Nil) {
  case string.split_once(line, "=") {
    Ok(#(left, right)) -> Ok(#(string.trim(left), string.trim(right)))
    Error(_) -> Error(Nil)
  }
}

fn parse_edge(value: String) -> Result(Option(Int), Nil) {
  case value {
    "none" -> Ok(None)
    _ -> int.parse(value) |> result.map(Some)
  }
}

/// The text of a quoted value, with `\\` and `\"` read back. Any other
/// backslash is kept, so files written before backslashes were escaped
/// still read the same.
fn strip_quotes(value: String) -> String {
  case string.starts_with(value, "\""), string.ends_with(value, "\"") {
    True, True ->
      value
      |> string.drop_start(1)
      |> string.drop_end(1)
      |> string.to_graphemes
      |> unescape([])
    _, _ -> value
  }
}

fn unescape(graphemes: List(String), acc: List(String)) -> String {
  case graphemes {
    [] -> string.concat(list.reverse(acc))
    ["\\", "\\", ..rest] -> unescape(rest, ["\\", ..acc])
    ["\\", "\"", ..rest] -> unescape(rest, ["\"", ..acc])
    [first, ..rest] -> unescape(rest, [first, ..acc])
  }
}

/// A TOML basic string: quotes around the value, with backslashes and
/// quotes escaped.
fn escape_string(value: String) -> String {
  let escaped =
    value
    |> string.replace("\\", "\\\\")
    |> string.replace("\"", "\\\"")
  "\"" <> escaped <> "\""
}
