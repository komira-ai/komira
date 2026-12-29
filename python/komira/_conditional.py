"""`Series.where`, `Series.mask`, `Series.case_when` and `Series.between` of the
pandas-shaped skin (komira/_series.py calls these).

`where(cond, other)` is `CASE WHEN cond THEN s ELSE other END`, `mask(cond,
other)` is `CASE WHEN cond THEN other ELSE s END` and `case_when([(c1, r1),
...])` is `CASE WHEN c1 THEN r1 ... ELSE s END`, the first condition that holds
winning. A condition is a boolean Series of the same frame (a comparison, or a
bool column read as `column = true`), or a function called with the Series
that gives one; a replacement is None (a NULL), a literal, a Series of the same
frame, or a function called with the Series. A NULL condition is not true, as
in SQL: `where` gives `other` there, `mask` keeps the value and `case_when`
falls through to the next case.

The plan's CASE gives int64, float64 and string values and every branch has
that one type, so the Series is computed in the work type of its own: int64 for
int8, int16, int32, uint8, uint16, uint32 and int64, float64 for float16,
float32 and float64, string for string, and the answer is cast back to the
Series' type. A replacement is converted to the work type, and refused (a
`TypeError`) where pandas would change the column's type instead: a str into a
number column, a number into a string column, a bool, a float with a fraction
into an int column, an int out of the column's range. Any other type is
refused by name.

`between(left, right, inclusive)` is the pair of comparisons the bounds
`inclusive` names (`"both"`, `"neither"`, `"left"` or `"right"`), each widened
as a comparison is; a NULL value or bound gives NULL.
"""

from __future__ import annotations

import math

from . import _ops
from ._errors import UnsupportedOperation
from ._series import _COMPUTED_IN, _FLOATS, _INTEGERS, Series, _fits, _predicate_of
from ._windows import Windows, _null, merged

__all__ = ["between", "case_when", "check_args", "where"]

_WORK_TYPES = frozenset({"int64", "float64", "string"})
_BOUNDS = {
    "both": ("ge", "le"),
    "left": ("ge", "lt"),
    "neither": ("gt", "lt"),
    "right": ("gt", "le"),
}


def check_args(verb: str, inplace: object, axis: object, level: object = None, *, has_level: bool = True) -> None:
    """The refusals of `inplace=True`, of an `axis` other than None or 0 and,
    for a verb that takes `level=` (`has_level`), of a `level`."""
    if inplace is not False:
        raise UnsupportedOperation(
            f"{verb}(inplace=True) changes the Series in place, and a komira Series is part of a plan: "
            f"assign the result, as df.assign(x=s.{verb}(cond))"
        )
    if isinstance(axis, bool) or axis not in (None, 0):
        raise UnsupportedOperation(f"{verb}(axis=...) is not supported: a Series has one axis and no index levels")
    if has_level and level is not None:
        raise UnsupportedOperation(f"{verb}(level=...) is not supported: a Series has one axis and no index levels")


def _cannot(verb: str, other: object, dtype: str) -> TypeError:
    return TypeError(f"{verb}() cannot put a {type(other).__name__} into the {dtype} column")


def _work_type(series: Series, verb: str) -> tuple[str, str]:
    """The Series' type and the type the CASE computes it in."""
    dtype = series._type
    work = _COMPUTED_IN.get(dtype, dtype)
    if work not in _WORK_TYPES:
        raise UnsupportedOperation(
            f"{verb}() of a column of type {dtype} is not supported yet: "
            "the plan's CASE gives int64, float64 and string values"
        )
    return dtype, work


def _condition(series: Series, cond: object, verb: str) -> tuple[_ops.Node, Windows]:
    """The predicate node of `cond` and the windows it reads."""
    if callable(cond):
        cond = cond(series)
    if not isinstance(cond, Series):
        raise TypeError(
            f"{verb}() takes a condition that is a boolean Series of the same frame, or a function that gives one, "
            f"not a {type(cond).__name__}"
        )
    _, windows = cond._bound(series._frame)
    return _predicate_of(cond), windows


def _literal(value: object, verb: str, dtype: str, work: str) -> _ops.Node:
    """The literal `value` as a node of the work type, or the `TypeError`."""
    if isinstance(value, bool):
        raise _cannot(verb, value, dtype)
    if isinstance(value, str) and work == "string":
        return _ops.Lit(value)
    if isinstance(value, int) and work != "string":
        if work == "float64":
            return _ops.Lit(float(value))
        if _fits(value, dtype):
            return _ops.Lit(value)
    if isinstance(value, float) and work == "float64":
        return _ops.Lit(value)
    if isinstance(value, float) and work == "int64" and math.isfinite(value) and value == int(value):
        if _fits(int(value), dtype):
            return _ops.Lit(int(value))
    raise _cannot(verb, value, dtype)


def _replacement(series: Series, other: object, verb: str, dtype: str, work: str) -> tuple[_ops.Node, Windows]:
    """The node of a replacement (`other` of `where`, a case's result) of the
    work type, and the windows it reads."""
    if callable(other):
        other = other(series)
    if other is None:
        return _null(work), ()
    if not isinstance(other, Series):
        return _literal(other, verb, dtype, work), ()
    node, windows = other._bound(series._frame)
    kind = other._type
    allowed = {"string": {"string"}, "int64": _INTEGERS, "float64": _INTEGERS | _FLOATS}[work]
    if kind not in allowed:
        raise _cannot(verb, other, dtype)
    return (node if kind == work else _ops.Cast(node, work)), windows


def where(series: Series, cond: object, other: object, mask: bool) -> Series:
    """`s.where(cond, other)`, or `s.mask(cond, other)` for `mask`."""
    verb = "mask" if mask else "where"
    series._check_current()
    dtype, work = _work_type(series, verb)
    test, read = _condition(series, cond, verb)
    value, got = _replacement(series, other, verb, dtype, work)
    base = series._node if dtype == work else _ops.Cast(series._node, work)
    node: _ops.Node = _ops.When(((test, value),), base) if mask else _ops.When(((test, base),), value)
    if dtype != work:
        node = _ops.Cast(node, dtype)
    return series._derive(node, merged(read, got))


def case_when(series: Series, caselist: object) -> Series:
    """`s.case_when(caselist)`."""
    series._check_current()
    if not isinstance(caselist, list):
        raise TypeError(f"The caselist argument should be a list; instead got {type(caselist)}")
    if not caselist:
        raise ValueError("provide at least one boolean condition, with a corresponding replacement.")
    for i, item in enumerate(caselist):
        if not isinstance(item, tuple):
            raise TypeError(f"Argument {i} must be a tuple; instead got {type(item)}.")
        if len(item) != 2:
            raise ValueError(f"Argument {i} must have length 2; a condition and replacement; instead got length {len(item)}.")
    dtype, work = _work_type(series, "case_when")
    base = series._node if dtype == work else _ops.Cast(series._node, work)
    whens: list[tuple[_ops.Node, _ops.Node]] = []
    windows: Windows = ()
    for cond, other in caselist:
        test, read = _condition(series, cond, "case_when")
        value, got = _replacement(series, other, "case_when", dtype, work)
        windows = merged(windows, read, got)
        whens.append((test, value))
    node: _ops.Node = _ops.When(tuple(whens), base)
    if dtype != work:
        node = _ops.Cast(node, dtype)
    return series._derive(node, windows)


def between(series: Series, left: object, right: object, inclusive: object) -> Series:
    """`s.between(left, right, inclusive)`."""
    if not isinstance(inclusive, str) or inclusive not in _BOUNDS:
        raise ValueError("Inclusive has to be either string of 'both','left', 'right', or 'neither'.")
    low, high = _BOUNDS[inclusive]
    lower, mine = series._other(left)
    upper, theirs = series._other(right)
    windows = merged(series._windows, mine, theirs)
    node, lower = series._widened(series._node, lower, windows)
    node_high, upper = series._widened(series._node, upper, windows)
    both = _ops.BoolOp("and", _ops.Compare(low, node, lower), _ops.Compare(high, node_high, upper))
    return series._derive(both, merged(mine, theirs))
