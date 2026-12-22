//// The failure report's diff block compares the outputs element by
//// element, and string literals are split correctly.

import gleam/int
import gleam/list
import gleam/string
import metamon
import metamon/generator
import metamon/internal/diff
import test_helpers

fn failure_text(thunk: fn() -> Nil) -> String {
  let #(panicked, message) = test_helpers.capture_panic(thunk)
  assert panicked
  message
}

fn plus_one_mr() -> metamon.Morph(Int, a) {
  metamon.Morph(
    name: "invariant_under_plus_one",
    transform: metamon.Transform("+1", fn(n) { n + 1 }),
    relation: metamon.equal(),
  )
}

pub fn report_diffs_list_outputs_per_index_test() {
  let text =
    failure_text(fn() {
      metamon.forall_morph(generator.return(3), [plus_one_mr()], fn(n) {
        [1, 2, n]
      })
    })
  assert string.contains(text, "    [#2]\n      - 3\n      + 4")
  assert string.contains(text, "    [#0]\n      = 1")
}

pub fn report_diffs_tuple_outputs_per_index_test() {
  let text =
    failure_text(fn() {
      metamon.forall_morph(generator.return(3), [plus_one_mr()], fn(n) {
        #("x", n)
      })
    })
  assert string.contains(text, "    #.1\n      - 3\n      + 4")
}

pub fn report_diff_escapes_strings_once_test() {
  let text =
    failure_text(fn() {
      metamon.forall_morph(generator.return(3), [plus_one_mr()], fn(n) {
        string.repeat("\"", n)
      })
    })
  assert string.contains(
    text,
    "    - \"\\\"\\\"\\\"\"\n    + \"\\\"\\\"\\\"\\\"\"",
  )
}

pub fn string_elements_with_separators_stay_whole_test() {
  assert rendered(["a,b", "]"], ["a,c", "]"])
    == "[#0]\n  - \"a,b\"\n  + \"a,c\"\n[#1]\n  = \"]\""
  assert rendered(#("(", "\"x,"), #("(", "\"y,"))
    == "#.0\n  = \"(\"\n#.1\n  - \"\\\"x,\"\n  + \"\\\"y,\""
}

pub fn list_diff_has_one_item_per_element_test() {
  metamon.forall(
    generator.tuple2(
      generator.list_of(
        generator.string(of: generator.Ascii, length: generator.range(0, 4)),
        generator.range(0, 4),
      ),
      generator.list_of(
        generator.string(of: generator.Ascii, length: generator.range(0, 4)),
        generator.range(0, 4),
      ),
    ),
    fn(pair) {
      let #(left, right) = pair
      let labels =
        string.split(rendered(left, right), "\n")
        |> list.filter(string.starts_with(_, "[#"))
      let expected = case left == right {
        True -> 0
        False -> int.max(list.length(left), list.length(right))
      }
      assert labels
        == list.repeat(Nil, expected)
        |> list.index_map(fn(_, index) { "[#" <> int.to_string(index) <> "]" })
    },
  )
}

pub fn bit_array_elements_stay_whole_test() {
  // Bytes that are not UTF-8, so both targets render `<<...>>`.
  assert rendered([<<255, 2>>, <<200>>], [<<255, 2>>, <<201>>])
    == "[#0]\n  = <<255, 2>>\n[#1]\n  - <<200>>\n  + <<201>>"
}

fn rendered(left: a, right: a) -> String {
  diff.render(string.inspect(left), string.inspect(right))
}
