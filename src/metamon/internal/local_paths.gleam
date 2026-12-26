//// The dependencies that a project takes from a directory next to it. A copy
//// of the project is somewhere else, so a path relative to the project has
//// to be written from the root of the file system there.

import gleam/dict.{type Dict}
import gleam/list
import gleam/result
import gleam/string
import tom.{type Toml}

/// The text of a `gleam.toml` or a `manifest.toml` with the relative path of
/// every local dependency made absolute from `root`, the directory of the
/// project. A dependency is local when it has a `path` and no `git`, and a
/// package of the manifest when its source is `local`. Everything else, a
/// file that is not TOML included, stays as it is.
pub fn absolute(text: String, root: String) -> String {
  case tom.parse(text) {
    Error(_) -> text
    Ok(parsed) ->
      local(parsed)
      |> list.filter(fn(path) { !is_absolute(path) })
      |> list.unique
      |> list.fold(text, fn(text, path) {
        string.split(text, "\n")
        |> list.map(rewrite_line(_, path, root))
        |> string.join("\n")
      })
  }
}

/// The path of every local dependency of a parsed file.
fn local(parsed: Dict(String, Toml)) -> List(String) {
  let dependencies =
    ["dependencies", "dev-dependencies", "dev_dependencies", "requirements"]
    |> list.flat_map(fn(name) {
      tom.get_table(parsed, [name])
      |> result.map(dict.values)
      |> result.unwrap([])
    })
    |> list.filter_map(tom.as_table)
    |> list.filter(fn(entry) { !dict.has_key(entry, "git") })
  let packages =
    tom.get_array(parsed, ["packages"])
    |> result.unwrap([])
    |> list.filter_map(tom.as_table)
    |> list.filter(fn(entry) {
      tom.get_string(entry, ["source"]) == Ok("local")
    })
  list.append(dependencies, packages)
  |> list.filter_map(tom.get_string(_, ["path"]))
}

/// Whether `path` starts at the root of a file system or of a drive.
fn is_absolute(path: String) -> Bool {
  case string.to_graphemes(path) {
    ["/", ..] | ["\\", ..] | [_, ":", ..] -> True
    _ -> False
  }
}

/// `line` with each `path = "PATH"` or `path = 'PATH'` given the absolute
/// path. A line with a `git` key belongs to a dependency from a repository,
/// whose path is inside that repository.
fn rewrite_line(line: String, path: String, root: String) -> String {
  let absolute = quote(root <> "/" <> path)
  case has_key(line, "git") {
    True -> line
    False ->
      line
      |> rewrite_literal("\"" <> path <> "\"", absolute)
      |> rewrite_literal("'" <> path <> "'", absolute)
  }
}

fn rewrite_literal(line: String, literal: String, absolute: String) -> String {
  case string.split(line, literal) {
    [first, ..rest] ->
      list.fold(rest, #(first, first), fn(state, piece) {
        let #(written, before) = state
        // Both files give a local dependency as an inline table.
        let value = case
          string.contains(before, "{") && assigns(before, "path")
        {
          True -> absolute
          False -> literal
        }
        #(written <> value <> piece, before <> literal <> piece)
      }).0
    [] -> line
  }
}

/// Whether `line` gives a value to `key`.
fn has_key(line: String, key: String) -> Bool {
  // What stands before each equals sign of the line, the sign included.
  string.split(line, "=")
  |> list.reverse
  |> list.drop(1)
  |> list.reverse
  |> list.scan("", fn(before, piece) { before <> piece <> "=" })
  |> list.any(assigns(_, key))
}

/// Whether `before` ends with `key`, an equals sign and nothing else but
/// spaces: the start of an assignment to `key`.
fn assigns(before: String, key: String) -> Bool {
  let before = string.trim_end(before)
  let name = string.trim_end(string.drop_end(before, 1))
  let rest = string.drop_end(name, string.length(key))
  // A key at the start of the line has nothing before it.
  let previous = string.last(rest) |> result.unwrap(" ")
  string.ends_with(before, "=")
  && string.ends_with(name, key)
  && !string.contains(name_characters, previous)
}

const name_characters: String =
  "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"

/// `text` as a TOML string.
fn quote(text: String) -> String {
  "\""
  <> text |> string.replace("\\", "\\\\") |> string.replace("\"", "\\\"")
  <> "\""
}
