"""komira's `//`, `%` and `is_between` as a plan, built over a hand-made
Parquet source with no library.

Each wire expression is printed as a tree (`_shape`) and compared in full.

What it holds:
- `a // b` over two integers is the engine's truncating quotient minus a
  CASE of 1 where the truncating remainder is not 0 and has the other sign
  from `b`, else 0; `a % b` is the truncating remainder plus a CASE of `b`
  there, else 0; a positive or a negative literal divisor makes the CASE one
  comparison, and a literal 0 leaves the bare quotient or remainder; the
  answer is a nullable Int64;
- over a Float64 on either side both operands are Float64 (an Int column is
  cast, an Int literal is a Float64 literal): `//` is the floor of the
  quotient and `%` is `a - b * floor(a / b)`, a nullable Float64;
- an Int or Float64 on the left of `//` and `%` is a literal there;
- `is_between` is two comparisons joined by AND, with the comparison each
  `closed` says, over Int, Float64, String and Expr bounds, a nullable
  Boolean that keeps the value's output name;
- `describe` spells each as polars does;
- each refusal with its exact message, code and stage: `//` and `%` of a
  String or a Boolean, and a `closed` that is none of the four, refused
  before the operands are typed.
"""

from std.testing import TestSuite, assert_equal, assert_true

from komira import col, lit
from komira._build import build
from komira._plan import SELECT, Typed, Verb, describe, encode, field, output_name, scalar, verb
from komira.expr import Expr
from komira_error import KomiraError, Stage
from plan_proto.plan import WireExpr, WireField, WireParquetSource, WirePlan, WirePlanEnvelope, WireSchema
from plan_proto.plan_vocabulary import BinaryOp, MathFn1, ScalarKind
from proto_codec import decode_proto


def _fields() -> List[WireField]:
    var f = List[WireField]()
    f.append(field("n", 5, 5, True))
    f.append(field("m", 5, 5, True))
    f.append(field("f", 12, 12, True))
    f.append(field("g", 12, 12, True))
    f.append(field("city", 13, 0, True))
    f.append(field("ok", 1, 1, True))
    return f^


def _source() raises -> WireParquetSource:
    var src = decode_proto[WireParquetSource](List[UInt8]())
    src.paths.append("/data/t.parquet")
    src.schema = WireSchema(_fields(), List[String](), List[String]())
    return src^


def _plan(var verbs: List[Verb]) raises -> WirePlan:
    var env = decode_proto[WirePlanEnvelope](encode(build(_source(), verbs)))
    return env.plan.value().copy()


def _typed(e: Expr) raises -> Typed:
    return scalar(e, _fields())


def _op(op: Int) -> String:
    if op == BinaryOp.BIN_DIV:
        return "div"
    if op == BinaryOp.BIN_MOD:
        return "mod"
    if op == BinaryOp.BIN_SUB:
        return "sub"
    if op == BinaryOp.BIN_ADD:
        return "add"
    if op == BinaryOp.BIN_MUL:
        return "mul"
    if op == BinaryOp.BIN_LT:
        return "lt"
    if op == BinaryOp.BIN_LE:
        return "le"
    if op == BinaryOp.BIN_GT:
        return "gt"
    if op == BinaryOp.BIN_GE:
        return "ge"
    if op == BinaryOp.BIN_AND:
        return "and"
    if op == BinaryOp.BIN_OR:
        return "or"
    return "op" + String(op)


def _shape(e: WireExpr) raises -> String:
    """`e` as text: a column by name, a literal by value, `(a op b)`,
    `case(c then r else d)`, `floor(x)` and `cast(x)`."""
    if e.col_ref:
        return e.col_ref.value().name
    if e.literal:
        var s = e.literal.value().copy()
        if s.kind.value == ScalarKind.SCALAR_KIND_STRING:
            return s.string_val
        if s.dtype_code.value == 12:
            return String(s.float_val)
        return String(s.int_val)
    if len(e.binary_op) > 0:
        ref b = e.binary_op[0]
        return "(" + _shape(b.left[0]) + " " + _op(b.op.value) + " " + _shape(b.right[0]) + ")"
    if len(e.when) > 0:
        ref w = e.when[0]
        return (
            "case(" + _shape(w.cases[0].condition[0]) + " then " + _shape(w.cases[0].result[0])
            + " else " + _shape(w.default_expr[0]) + ")"
        )
    if len(e.math_fn) > 0:
        assert_true(e.math_fn[0].op.value == MathFn1.MATH_FLOOR)
        return "floor(" + _shape(e.math_fn[0].child[0]) + ")"
    if len(e.cast) > 0:
        return "cast(" + _shape(e.cast[0].child[0]) + ")"
    return "?"


def _check(e: Expr, shape: String, arrow: UInt32, nullable: Bool = True) raises:
    var t = _typed(e)
    assert_equal(_shape(t.expr), shape)
    assert_equal(t.field.name, "expr")
    assert_equal(t.field.arrow_type_id, arrow)
    assert_equal(t.field.nullable, nullable)


def _cond(r: String, b: String) -> String:
    return (
        "(((" + r + " lt 0) and (" + b + " gt 0)) or ((" + r + " gt 0) and (" + b + " lt 0)))"
    )


def test_floor_division_of_integers() raises:
    _check(
        col("n") // col("m"),
        "((n div m) sub case(" + _cond("(n mod m)", "m") + " then 1 else 0))",
        5,
    )
    _check(col("n") // 2, "((n div 2) sub case(((n mod 2) lt 0) then 1 else 0))", 5)
    _check(col("n") // -2, "((n div -2) sub case(((n mod -2) gt 0) then 1 else 0))", 5)
    _check(col("n") // 0, "(n div 0)", 5)
    _check(col("n") // lit(3), "((n div 3) sub case(((n mod 3) lt 0) then 1 else 0))", 5)


def test_remainder_of_integers() raises:
    _check(
        col("n") % col("m"),
        "((n mod m) add case(" + _cond("(n mod m)", "m") + " then m else 0))",
        5,
    )
    _check(col("n") % 2, "((n mod 2) add case(((n mod 2) lt 0) then 2 else 0))", 5)
    _check(col("n") % -2, "((n mod -2) add case(((n mod -2) gt 0) then -2 else 0))", 5)
    _check(col("n") % 0, "(n mod 0)", 5)


def test_floats_floor_the_quotient() raises:
    _check(col("f") // 2.0, "floor((f div 2.0))", 12)
    _check(col("f") // col("g"), "floor((f div g))", 12)
    _check(col("n") // col("f"), "floor((cast(n) div f))", 12)
    _check(col("f") // col("n"), "floor((f div cast(n)))", 12)
    _check(col("n") // 2.5, "floor((cast(n) div 2.5))", 12)
    _check(col("f") // 2, "floor((f div 2.0))", 12)
    _check(col("f") // 0.0, "floor((f div 0.0))", 12)
    _check(col("f") % 2.0, "(f sub (2.0 mul floor((f div 2.0))))", 12)
    _check(col("f") % col("g"), "(f sub (g mul floor((f div g))))", 12)
    _check(col("n") % col("f"), "(cast(n) sub (f mul floor((cast(n) div f))))", 12)
    _check(col("f") % 0.0, "(f sub (0.0 mul floor((f div 0.0))))", 12)


def test_a_number_on_the_left_is_a_literal() raises:
    _check(
        7 // col("n"),
        "((7 div n) sub case(" + _cond("(7 mod n)", "n") + " then 1 else 0))",
        5,
    )
    _check(7 % col("n"), "((7 mod n) add case(" + _cond("(7 mod n)", "n") + " then n else 0))", 5)
    _check(3 // col("f"), "floor((3.0 div f))", 12)
    _check(2.5 // col("f"), "floor((2.5 div f))", 12)
    _check(2.5 % col("f"), "(2.5 sub (f mul floor((2.5 div f))))", 12)
    _check(7 % col("f"), "(7.0 sub (f mul floor((7.0 div f))))", 12)


def test_is_between_is_two_comparisons() raises:
    _check(col("n").is_between(1, 5), "((n ge 1) and (n le 5))", 1)
    _check(col("n").is_between(1, 5, closed="both"), "((n ge 1) and (n le 5))", 1)
    _check(col("n").is_between(1, 5, closed="left"), "((n ge 1) and (n lt 5))", 1)
    _check(col("n").is_between(1, 5, closed="right"), "((n gt 1) and (n le 5))", 1)
    _check(col("n").is_between(1, 5, closed="none"), "((n gt 1) and (n lt 5))", 1)
    _check(col("f").is_between(1.5, 2.5), "((f ge 1.5) and (f le 2.5))", 1)
    _check(col("city").is_between("a", "c", closed="right"), "((city gt a) and (city le c))", 1)
    _check(col("n").is_between(col("m"), col("n") + 1), "((n ge m) and (n le (n add 1)))", 1)


def test_output_names_and_spelling() raises:
    assert_equal(output_name(col("n") // col("m")), "n")
    assert_equal(output_name(col("f") % 2.0), "f")
    assert_equal(output_name(7 // col("m")), "literal")
    assert_equal(output_name(col("n").is_between(1, 5)), "n")
    assert_equal(describe(col("n") // col("m")), '(col("n") // col("m"))')
    assert_equal(describe(col("n") % 2), '(col("n") % 2)')
    assert_equal(describe(col("n").is_between(1, 5, closed="left")), 'col("n").is_between(1, 5, closed="left")')
    var verbs = List[Verb]()
    var items = List[Expr]()
    items.append(col("n") // 2)
    items.append((col("f") % 2.0).alias("r"))
    items.append(col("n").is_between(1, 5).alias("in_range"))
    verbs.append(verb(SELECT, items^))
    var plan = _plan(verbs^)
    var names = String("")
    for f in plan.output_schema.value().fields:
        names += f.name + ":" + String(f.arrow_type_id) + " "
    assert_equal(names, "n:5 r:12 in_range:1 ")


def _refusal(e: Expr) -> KomiraError:
    try:
        _ = scalar(e, _fields())
    except err:
        return err^
    return KomiraError(Stage.RUNTIME, "typed")


def _unsupported(e: Expr, message: String) raises:
    var err = _refusal(e)
    assert_equal(err.code.value(), "EXPRESSION_UNSUPPORTED")
    assert_equal(String(err), message)
    assert_true(err.stage == Stage.BIND)


def test_arithmetic_refusals() raises:
    _unsupported(col("city") // 2, '(col("city") // 2): // computes over Int64 and Float64, not String and Int64')
    _unsupported(col("n") % col("ok"), '(col("n") % col("ok")): % computes over Int64 and Float64, not Int64 and Boolean')
    _unsupported(2.5 // col("city"), '(2.5 // col("city")): // computes over Int64 and Float64, not Float64 and String')
    assert_equal(_refusal(col("nope") // 2).code.value(), "COLUMN_NOT_FOUND")


def test_closed_is_one_of_four() raises:
    var message = String("is_between: closed 'inside' is not one of: both, left, right, none")
    var err = _refusal(col("n").is_between(1, 5, closed="inside"))
    assert_equal(err.code.value(), "ARGUMENT_INVALID")
    assert_equal(String(err), message)
    assert_true(err.stage == Stage.SETUP)
    # Refused before the value is typed.
    var early = _refusal(col("nope").is_between(1, 5, closed="inside"))
    assert_equal(early.code.value(), "ARGUMENT_INVALID")
    assert_equal(String(early), message)
    assert_true(early.stage == Stage.SETUP)
    assert_equal(String(_refusal(col("n").is_between(1, 5, closed=""))), "is_between: closed '' is not one of: both, left, right, none")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
