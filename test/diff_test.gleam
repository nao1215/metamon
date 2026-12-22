import gleam/string
import metamon/internal/diff

pub fn equal_values_collapse_to_same_test() {
  assert rendered(42, 42) == "= 42"
}

pub fn unequal_atoms_render_as_differ_test() {
  assert rendered(1, 2) == "- 1\n+ 2"
}

pub fn list_of_ints_diffs_per_index_test() {
  assert rendered([1, 2, 3], [1, 9, 3])
    == "[#0]\n  = 1\n[#1]\n  - 2\n  + 9\n[#2]\n  = 3"
}

pub fn list_length_mismatch_shows_padding_test() {
  assert rendered([1], [1, 2, 3])
    == "[#0]\n  = 1\n[#1]\n  - ·\n  + 2\n[#2]\n  - ·\n  + 3"
  assert rendered([1, 2, 3], [1])
    == "[#0]\n  = 1\n[#1]\n  - 2\n  + ·\n[#2]\n  - 3\n  + ·"
}

pub fn tuple_diff_per_position_test() {
  assert rendered(#(1, "two", 3), #(1, "two", 9))
    == "#.0\n  = 1\n#.1\n  = \"two\"\n#.2\n  - 3\n  + 9"
}

pub fn tuple_diff_equal_collapses_test() {
  assert rendered(#("a", 1), #("a", 1)) == "= #(\"a\", 1)"
}

pub fn a_list_and_a_tuple_differ_as_a_whole_test() {
  assert diff.render("[1]", "#(1)") == "- [1]\n+ #(1)"
  assert diff.render("#(1)", "[1]") == "- #(1)\n+ [1]"
}

fn rendered(left: a, right: a) -> String {
  diff.render(string.inspect(left), string.inspect(right))
}
