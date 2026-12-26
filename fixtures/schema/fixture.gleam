//// Every kind of mutant in the places it can stand. test/schema_test.gleam
//// compiles this module once with each mutant applied and once with all of
//// them built in, and compares what `probes` gives. It imports nothing, so
//// it compiles without a dependency.

/// Records `label` and returns `value`, so that the order in which operands
/// run, and whether they run, is part of the result.
@external(erlang, "schema_driver", "note")
fn note(label: String, value: a) -> a

pub type Out {
  I(Int)
  F(Float)
  B(Bool)
  T(String)
  Many(List(Out))
}

type Pair {
  Pair(left: Int, right: Int)
}

const limit: Int = 3

const yes: Bool = True

const no: Bool = False

pub fn probes() -> List(fn() -> Out) {
  [
    fn() { integers(7, 2) },
    fn() { integers(7, 0) },
    fn() { integers(-7, 2) },
    fn() { floats(7.0, 2.0) },
    fn() { floats(7.0, 0.0) },
    fn() { compare_integers(1, 2) },
    fn() { compare_integers(2, 2) },
    fn() { compare_integers(3, 2) },
    fn() { compare_floats(1.0, 2.0) },
    fn() { compare_floats(2.0, 2.0) },
    fn() { compare_floats(3.0, 2.0) },
    fn() { equal([1, 2], [1, 2], "a", "b") },
    fn() { equal([1], [2], "a", "a") },
    fn() { both(yes, yes) },
    fn() { both(yes, no) },
    fn() { both(no, yes) },
    fn() { both(no, no) },
    fn() { either(yes, yes) },
    fn() { either(yes, no) },
    fn() { either(no, yes) },
    fn() { either(no, no) },
    fn() { chain(yes, no, yes) },
    fn() { chain(no, yes, no) },
    fn() { chain(no, no, yes) },
    fn() { chain(yes, yes, no) },
    fn() { mixed(7, 3, 2) },
    fn() { mixed(1, 2, 3) },
    fn() { mixed(1, 1, 5) },
    fn() { mixed(-1, 4, 4) },
    fn() { mixed(0, 0, 0) },
    fn() { mixed(0, 0, 1) },
    fn() { mixed(0, 1, 0) },
    fn() { mixed(1, 0, 0) },
    fn() { order(5, 3) },
    fn() { order(3, 3) },
    fn() { negate(yes, no) },
    fn() { negate(no, yes) },
    fn() { literals(yes) },
    fn() { literals(no) },
    fn() { pipes(4, 3) },
    fn() { pipes(6, 3) },
    fn() { uses(4) },
    fn() { cases(0, 3) },
    fn() { cases(2, 3) },
    fn() { cases(-2, 4) },
    fn() { cases(5, 5) },
    fn() { cases(-1, 4) },
    fn() { cases(4, 4) },
    fn() { guards(Pair(left: 1, right: 2), "one") },
    fn() { guards(Pair(left: 2, right: 2), "one") },
    fn() { guards(Pair(left: 3, right: 2), "two") },
    fn() { guards(Pair(left: 0, right: 0), "two") },
    fn() { guards(Pair(left: -1, right: 0), "none") },
    fn() { guards(Pair(left: 0, right: 5), "none") },
    fn() { guards(Pair(left: 9, right: 5), "none") },
    fn() { guards(Pair(left: 9, right: 9), "none") },
    fn() { guards(Pair(left: 1, right: 0), "one") },
    fn() { guards(Pair(left: 8, right: 9), "none") },
    fn() { guards(Pair(left: 9, right: 8), "none") },
    fn() { guards(Pair(left: 0, right: 9), "none") },
    fn() { guards(Pair(left: 0, right: 4), "none") },
    fn() { lines(4, 6) },
    fn() { lines(6, 6) },
    fn() { lines(7, 6) },
    fn() { lines(-1, 0) },
    fn() { asserts(2, 2) },
    fn() { asserts(2, 3) },
    fn() { asserts(3, 1) },
    fn() { checked(1, 1) },
    fn() { checked(1, 2) },
    fn() { checked(4, 2) },
    fn() { I(total([1, 2, 3], 0)) },
    fn() { I(count_down(3, 0)) },
    fn() { I(count_down(20, 0)) },
    fn() { records(Pair(left: 3, right: 4), #(9, 2)) },
    fn() { bits(3, 5) },
    fn() { closures(3, [1, 2]) },
    fn() { signs(3, 2) },
    fn() { text(1, 2) },
    fn() { text(2, 1) },
    fn() { text(2, 2) },
  ]
}

fn integers(a: Int, b: Int) -> Out {
  Many([I(a + b), I(a - b), I(a * b), I(a / b), I(a % b)])
}

fn floats(a: Float, b: Float) -> Out {
  Many([F(a +. b), F(a -. b), F(a *. b), F(a /. b)])
}

fn compare_integers(a: Int, b: Int) -> Out {
  Many([B(a < b), B(a <= b), B(a > b), B(a >= b), B(a == b), B(a != b)])
}

fn compare_floats(a: Float, b: Float) -> Out {
  Many([B(a <. b), B(a <=. b), B(a >. b), B(a >=. b)])
}

fn equal(a: List(Int), b: List(Int), c: String, d: String) -> Out {
  Many([B(a == b), B(c != d), B(#(a, c) == #(b, d))])
}

fn both(a: Bool, b: Bool) -> Out {
  B(note("left", a) && note("right", b))
}

fn either(a: Bool, b: Bool) -> Out {
  B(note("left", a) || note("right", b))
}

fn chain(a: Bool, b: Bool, c: Bool) -> Out {
  Many([
    B(note("a", a) && note("b", b) || note("c", c)),
    B(note("a", a) || note("b", b) && note("c", c)),
    B(note("a", a) && { note("b", b) || note("c", c) }),
    B(note("a", a) && note("b", b) && note("c", c)),
  ])
}

fn mixed(a: Int, b: Int, c: Int) -> Out {
  Many([
    I(a - b - c + a),
    I(a * b / c % 5 * 2),
    B(a < b == { b < c }),
    B(a + 1 > b * 2 != { c - 1 <= a }),
    B(note("a", a > 0) || note("b", b > 0) || note("c", c > 0)),
  ])
}

fn order(a: Int, b: Int) -> Out {
  Many([
    I(note("left", a) + note("right", b)),
    B(note("left", a) < note("right", b)),
    I(note("a", a) - note("b", b) * note("c", 2)),
  ])
}

fn negate(a: Bool, b: Bool) -> Out {
  Many([B(!note("a", a)), B(a), B(!{ a && b }), B(!a || !b)])
}

fn literals(a: Bool) -> Out {
  let chosen = case a {
    True -> False
    False -> True
  }
  Many([B(True), B(False), B(same(a, True)), B(chosen), B(a && True)])
}

fn same(a: Bool, b: Bool) -> Bool {
  a == b
}

fn pipes(a: Int, b: Int) -> Out {
  let double = fn(x) { x * 2 }
  Many([
    I(a + b |> double),
    I(a |> subtract(b * 2)),
    I(a |> subtract(b + 1)),
    I(a |> fn(x) { x - 1 }),
    B(a |> double == b),
    B(a > b |> double),
  ])
}

fn subtract(a: Int, b: Int) -> Int {
  a - b
}

fn apply(value: Int, next: fn(Int) -> Out) -> Out {
  next(value + 1)
}

fn uses(a: Int) -> Out {
  use x <- apply(a + 1)
  use y <- apply(x * 2)
  I(y - a)
}

fn cases(a: Int, b: Int) -> Out {
  let first = case a + 1, b {
    1, _ -> I(b - 1)
    x, y if x > 0 && y != limit -> I(x * y + 7)
    x, _ if x + 1 == 0 || False -> I(0 - x)
    x, _ -> I(x)
  }
  let second = case a == b {
    True ->
      case a > 4 {
        True -> T("high")
        False -> T("low")
      }
    False -> B(a < b - 1)
  }
  Many([first, second])
}

fn guards(pair: Pair, name: String) -> Out {
  let first = case pair, name {
    Pair(left:, right:), "one"
    | Pair(right: left, left: right), "two"
      if left < right
    -> I(left + 1)
    Pair(left:, ..), _ if !{ left >= 0 } || name == "two" && pair.right == 0 ->
      I(0)
    _, _ if pair.left > 8 && pair.right > 8 -> I(pair.left - pair.right)
    _, _ -> T(name)
  }
  let second = case pair.left {
    0 if yes ->
      case pair.right {
        x if x > 0 && x - 1 <= 4 || False -> I(x * 2)
        _ -> B(False)
      }
    _ -> B(pair.left == pair.right)
  }
  Many([first, second])
}

fn lines(a: Int, b: Int) -> Out {
  let sum =
    a
    // a + b is not the operator
    + b
    - 1
  let ordered =
    a < b
    // the second operand runs
    && b > 0
  Many([I(sum), B(ordered)])
}

fn asserts(a: Int, b: Int) -> Out {
  let assert True = a == b + 1 || a > b
  let assert [first, second] = [a + b, a - b]
  Many([I(first), I(second)])
}

fn checked(a: Int, b: Int) -> Out {
  assert a <= b
  assert same(a == b, True) as "the operands differ"
  assert !{ a > b }
  I(a)
}

fn total(items: List(Int), sum: Int) -> Int {
  case items {
    [] -> sum
    [first, ..rest] -> total(rest, sum + first)
  }
}

fn count_down(from: Int, steps: Int) -> Int {
  case from <= 0 || steps >= 10 {
    True -> steps
    False -> count_down(from - 1, steps + 1)
  }
}

fn records(pair: Pair, numbers: #(Int, Int)) -> Out {
  let moved = Pair(..pair, left: pair.left + 1)
  let swapped = Pair(..moved, right: numbers.0 % 4)
  let rest = [I(pair.right - 1)]
  Many([
    I(moved.left * moved.right),
    I(numbers.0 - numbers.1),
    I(swapped.right),
    Many([I(pair.left + 1), ..rest]),
  ])
}

fn bits(a: Int, b: Int) -> Out {
  let packed = <<{ a + b }, { a * b }:size(16)>>
  case packed {
    <<first, second:size(16)>> -> Many([I(first), I(second)])
    _ -> I(0)
  }
}

fn closures(a: Int, items: List(Int)) -> Out {
  let add = fn(x) { x + a }
  let scale = multiply(_, a - 1)
  let more = [a * 2, ..items]
  Many([I(add(1)), I(scale(3)), I(total(more, 0)), B(more != items)])
}

fn multiply(a: Int, b: Int) -> Int {
  a * b
}

fn signs(a: Int, b: Int) -> Out {
  Many([I(a - -b), I(-a + b), F(1.5 -. -0.5), I(-{ a * b })])
}

fn text(a: Int, b: Int) -> Out {
  T(
    "a is "
    <> case a > b {
      True -> "more"
      False -> "not more"
    }
    <> " than b",
  )
}
