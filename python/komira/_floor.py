"""`Series // other` and `Series % other` of the pandas-shaped skin, with
Python's meaning (komira/_series.py calls `floored`): the quotient is rounded
toward minus infinity and the remainder has the sign of the divisor.

- Over integers the plan's `div` and `mod` truncate toward zero and are NULL
  for a divisor of 0. The quotient is the truncating one less 1 where the
  truncating remainder is not 0 and has the other sign from the divisor, and
  the remainder is the truncating one plus the divisor there. A divisor that is
  a literal has its sign read here, so the plan holds no comparison of two
  columns for it (the literal is kept as it is, also beside a narrower column). The answer has the operands' common integer type, computed
  in int64 for a narrower one and cast back; for unsigned types the truncating
  results already are the floored ones.
- Over floats (either operand a float) the operands are float64: the quotient
  is `floor(a / b)` and the remainder `a - b * floor(a / b)`, so a divisor of
  0.0 gives inf, -inf or NaN for `//` and NaN for `%`, as Python's float does.
  A float32 answer is cast back from float64.

An operand that is not a number column or a number literal is a `TypeError`.
"""

from __future__ import annotations

from . import _ops
from ._errors import UnsupportedOperation
from ._series import _COMPUTED_IN, _FLOATS, _INTEGERS, _UNSIGNED, Series
from ._windows import merged

__all__ = ["floored"]


def _sign_differs(r: _ops.Node, b: _ops.Node) -> _ops.Node | None:
    """The predicate that the remainder `r` of a division by `b` is not 0 and
    has the other sign from `b`, or None when it never holds (`b` the
    literal 0 or NULL)."""
    zero = _ops.Lit(0)
    if isinstance(b, _ops.Lit):
        if b.value is None or b.value == 0:
            return None
        return _ops.Compare("lt" if b.value > 0 else "gt", r, zero)
    return _ops.BoolOp(
        "or",
        _ops.BoolOp("and", _ops.Compare("lt", r, zero), _ops.Compare("gt", b, zero)),
        _ops.BoolOp("and", _ops.Compare("gt", r, zero), _ops.Compare("lt", b, zero)),
    )


def floored(series: Series, op: str, other: object, reflected: bool) -> Series:
    """`series // other` (`op` "floordiv") or `series % other` (`op` "mod");
    `reflected` for `other // series`."""
    verb = "//" if op == "floordiv" else "%"
    right, theirs = series._other(other)
    windows = merged(series._windows, theirs)
    left = series._node
    if reflected:
        left, right = right, left
    for node in (left, right):
        kind = series._type_of(node, windows)
        if kind not in _INTEGERS and kind not in _FLOATS:
            raise TypeError(f"{verb} needs numbers, and an operand is of type {kind}")
    wide_left, wide_right = series._widened(left, right, windows)
    common = series._type_of(wide_left, windows)
    if common != series._type_of(wide_right, windows):
        raise UnsupportedOperation(
            f"{verb} of {common} and {series._type_of(wide_right, windows)} has no common type: "
            "cast one operand to the type of the other first"
        )

    def work(node: _ops.Node, to: str) -> _ops.Node:
        return node if series._type_of(node, windows) == to else _ops.Cast(node, to)

    if common in _FLOATS:
        a, b = work(left, "float64"), work(right, "float64")
        quotient = _ops.MathFn("floor", _ops.Arith("div", a, b))
        out = quotient if op == "floordiv" else _ops.Arith("sub", a, _ops.Arith("mul", b, quotient))
        computed = "float64"
    else:
        computed = _COMPUTED_IN.get(common, common)
        a, b = work(left, computed), work(right, computed)
        r = _ops.Arith("mod", a, b)
        step = None if common in _UNSIGNED else _sign_differs(r, b)
        if op == "floordiv":
            q = _ops.Arith("div", a, b)
            out = q if step is None else _ops.Arith("sub", q, _ops.When(((step, _ops.Lit(1)),), _ops.Lit(0)))
        else:
            out = r if step is None else _ops.Arith("add", r, _ops.When(((step, b),), _ops.Lit(0)))
    if computed != common:
        out = _ops.Cast(out, common)
    return series._derive(out, theirs)
