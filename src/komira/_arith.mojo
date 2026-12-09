"""The plan of `//`, `%` and `is_between` of an Expr, as komira's Python
frames build them (python/komira/pl/_expr.py), with their refusals.

- `a // b` and `a % b` floor as Python's do. Over two integers, computed as
  Int64: `//` is the engine's truncating quotient minus 1 where the
  truncating remainder is not 0 and has the other sign from `b`; `%` is the
  truncating remainder plus `b` where it has the other sign from `b`; both
  are NULL where `b` is 0, as the engine's division is. A literal divisor's
  sign is read when the plan is built, so the correction is left out for a
  literal 0 and is a single comparison for any other literal. When either
  side is a Float64, both are computed as Float64: `//` is the floor of the
  true quotient and `%` is `a - b * floor(a / b)`, so a divisor of 0.0 gives
  inf, -inf or NaN for `//` and NaN for `%`.
- `a.is_between(lower, upper, closed)` is `a >= lower AND a <= upper` for
  `closed="both"`, with `>` for the lower bound of "right" and "none" and `<`
  for the upper bound of "left" and "none"; a Boolean, nullable.

Refused by name: `//` and `%` over an operand that is not an Int64 or a
Float64 (EXPRESSION_UNSUPPORTED, at stage BIND); an `is_between` whose
`closed` is not "both", "left", "right" or "none" (ARGUMENT_INVALID, at stage
SETUP), before its operands are typed.
"""

from komira_error import KomiraError
from plan_proto.plan import WireExpr, WireField, WireMathFn, WireWhen, WireWhenCase
from plan_proto.plan_vocabulary import BinaryOp, DTypeCode, MathFn1, ScalarKind

from ._plan import Typed, _binary, _expr, _is_number, _literal, _scalar, cast_to, describe, field, scalar
from ._types import ARROW_BOOL, ARROW_FLOAT64, ARROW_INT64, invalid, type_name, unsupported
from .expr import Expr, _BETWEEN, _FLOORDIV, _INT, _MODULO


def is_arith(e: Expr) -> Bool:
    """Whether `e` is a `//`, a `%` or an `is_between`."""
    return e._kind == _FLOORDIV or e._kind == _MODULO or e._kind == _BETWEEN


def spelled(e: Expr) -> String:
    """`e` in polars' spelling, for a refusal."""
    if e._kind == _BETWEEN:
        return (
            describe(e._args[0]) + ".is_between(" + describe(e._args[1]) + ", " + describe(e._args[2])
            + ', closed="' + e._text + '")'
        )
    var op = " // " if e._kind == _FLOORDIV else " % "
    return "(" + describe(e._args[0]) + op + describe(e._args[1]) + ")"


def _int(value: Int) -> WireExpr:
    return _literal(_scalar(ScalarKind.SCALAR_KIND_DTYPE, DTypeCode._DT_INT64, Int64(value), 0, "", False))


def _float(value: Float64) -> WireExpr:
    return _literal(_scalar(ScalarKind.SCALAR_KIND_DTYPE, DTypeCode._DT_FLOAT64, 0, value, "", False))


def _case(var condition: WireExpr, var then: WireExpr, var otherwise: WireExpr) -> WireExpr:
    """`then` where `condition` holds, else `otherwise`."""
    var cond = List[WireExpr]()
    cond.append(condition^)
    var result = List[WireExpr]()
    result.append(then^)
    var cases = List[WireWhenCase]()
    cases.append(WireWhenCase(cond^, result^))
    var default = List[WireExpr]()
    default.append(otherwise^)
    var e = _expr(10)
    e.when.append(WireWhen(cases^, default^))
    return e^


def _floor(var child: WireExpr) -> WireExpr:
    var e = _expr(13)
    var c = List[WireExpr]()
    c.append(child^)
    e.math_fn.append(WireMathFn(MathFn1(MathFn1.MATH_FLOOR), c^))
    return e^


def _differs(r: WireExpr, divisor: Expr, b: WireExpr) -> Optional[WireExpr]:
    """The predicate that the remainder `r` of a division by `b` (the
    expression `divisor`) is not 0 and has the other sign from `b`, or None
    when it never holds (a literal divisor 0)."""
    if divisor._kind == _INT:
        if divisor._int > 0:
            return _binary(BinaryOp.BIN_LT, r.copy(), _int(0))
        if divisor._int < 0:
            return _binary(BinaryOp.BIN_GT, r.copy(), _int(0))
        return None
    var below = _binary(
        BinaryOp.BIN_AND, _binary(BinaryOp.BIN_LT, r.copy(), _int(0)), _binary(BinaryOp.BIN_GT, b.copy(), _int(0))
    )
    var above = _binary(
        BinaryOp.BIN_AND, _binary(BinaryOp.BIN_GT, r.copy(), _int(0)), _binary(BinaryOp.BIN_LT, b.copy(), _int(0))
    )
    return _binary(BinaryOp.BIN_OR, below^, above^)


def _as_float64(e: Expr, t: Typed) -> WireExpr:
    """The operand `e`, typed `t`, as a Float64 value: an Int literal as a
    Float64 literal, an Int64 column cast."""
    if t.field.arrow_type_id == ARROW_FLOAT64:
        return t.expr.copy()
    if e._kind == _INT:
        return _float(Float64(e._int))
    return cast_to(t.expr.copy(), ARROW_FLOAT64)


def _integers(e: Expr, a: Typed, b: Typed) -> WireExpr:
    var floor_div = e._kind == _FLOORDIV
    var q = _binary(BinaryOp.BIN_DIV, a.expr.copy(), b.expr.copy())
    var r = _binary(BinaryOp.BIN_MOD, a.expr.copy(), b.expr.copy())
    var differs = _differs(r, e._args[1], b.expr)
    if floor_div:
        if not differs:
            return q^
        return _binary(BinaryOp.BIN_SUB, q^, _case(differs.value().copy(), _int(1), _int(0)))
    if not differs:
        return r^
    return _binary(BinaryOp.BIN_ADD, r^, _case(differs.value().copy(), b.expr.copy(), _int(0)))


def _floats(e: Expr, a: Typed, b: Typed) -> WireExpr:
    var af = _as_float64(e._args[0], a)
    var bf = _as_float64(e._args[1], b)
    var floored = _floor(_binary(BinaryOp.BIN_DIV, af.copy(), bf.copy()))
    if e._kind == _FLOORDIV:
        return floored^
    return _binary(BinaryOp.BIN_SUB, af^, _binary(BinaryOp.BIN_MUL, bf^, floored^))


def _between(e: Expr, fields: List[WireField]) raises KomiraError -> Typed:
    var closed = e._text
    var low = BinaryOp.BIN_GE if closed == "both" or closed == "left" else BinaryOp.BIN_GT
    var high = BinaryOp.BIN_LE if closed == "both" or closed == "right" else BinaryOp.BIN_LT
    if closed != "both" and closed != "left" and closed != "right" and closed != "none":
        raise invalid("is_between: closed '" + closed + "' is not one of: both, left, right, none")
    var value = scalar(e._args[0], fields)
    var lower = scalar(e._args[1], fields)
    var upper = scalar(e._args[2], fields)
    var out = _binary(
        BinaryOp.BIN_AND,
        _binary(low, value.expr.copy(), lower.expr.copy()),
        _binary(high, value.expr.copy(), upper.expr.copy()),
    )
    return Typed(out^, field("expr", ARROW_BOOL, DTypeCode._DT_BOOL, True))


def arith(e: Expr, fields: List[WireField]) raises KomiraError -> Typed:
    """The `//`, `%` or `is_between` `e` over the columns `fields`."""
    if e._kind == _BETWEEN:
        return _between(e, fields)
    var a = scalar(e._args[0], fields)
    var b = scalar(e._args[1], fields)
    if not _is_number(a.field) or not _is_number(b.field):
        var op = "//" if e._kind == _FLOORDIV else "%"
        raise unsupported(
            spelled(e) + ": " + op + " computes over Int64 and Float64, not " + type_name(a.field) + " and " + type_name(b.field)
        )
    if a.field.arrow_type_id == ARROW_FLOAT64 or b.field.arrow_type_id == ARROW_FLOAT64:
        return Typed(_floats(e, a, b), field("expr", ARROW_FLOAT64, DTypeCode._DT_FLOAT64, True))
    return Typed(_integers(e, a, b), field("expr", ARROW_INT64, DTypeCode._DT_INT64, True))
