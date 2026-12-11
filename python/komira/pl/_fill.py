"""komira.pl's `forward_fill`, `backward_fill`, `interpolate` and the two
strategies of `fill_null` as windows in layers.

A window's argument, partition keys and order keys are columns, so a window
over another window's column sits one layer above it (komira/pl/_window.py
`windowed`). Each answer is built from two layers, in the scope's order (the
frame's sort or `over(order_by=...)`) and per partition of `over(keys)`:

- `forward_fill`: layer one counts the column's values that are not null from
  the first row to the current one; rows with the same count are a value and
  the nulls after it, so layer two reads the first value of each such group
  (the count 0 group is all null). `backward_fill` counts from the current
  row to the last and reads the group's last value;
- `interpolate`: layer one numbers the rows, and counts the values that are
  not null before (with) the row and after (with) it; layer two reads, per
  group of one count, the nearest value and its row number on each side. A
  null between two values lies on the line through them by row number; a
  null before the first value or after the last one stays null.
"""

from __future__ import annotations

from komira._errors import UnsupportedOperation
from komira._ops import Arith, Cast, ColRef, Compare, Frame, Lit, Unary, When

from ._window import _SHIFTS

__all__ = ["fill", "interpolate", "strategy"]

_FORWARD = Frame("rows", "unbounded_preceding", "current_row")
_BACKWARD = Frame("rows", "current_row", "unbounded_following")
_WHOLE = Frame("rows", "unbounded_preceding", "unbounded_following")

_INTERPOLATED = frozenset({"int8", "int16", "int32", "int64", "float32", "float64"})


def _expr():
    from . import _expr

    return _expr


def fill(inner, verb: str, limit):
    """`inner.forward_fill(limit)` for `verb` "forward_fill", and
    `inner.backward_fill(limit)` for "backward_fill"."""
    E = _expr()
    if limit is not None:
        raise UnsupportedOperation(f"{verb}: limit= is not supported; every null is filled")
    inner._no_agg(verb)
    forward = verb == "forward_fill"
    what = f"{verb}()"

    def lower(scope):
        arg = inner._lower(scope)
        order = scope.order(what)
        found = scope.arrow_type(arg)
        if found not in _SHIFTS:
            raise UnsupportedOperation(
                f"{scope._verb}: {verb} of a column of type {found} is not supported yet; "
                "cast it to int64, float64 or string"
            )
        read = _SHIFTS[found]
        column = scope.named(arg if read is None else Cast(arg, read), what)
        group = scope.window_by("count", column, what, order=order, frame=_FORWARD if forward else _BACKWARD)
        value = scope.window_by(
            "first_value" if forward else "last_value", column, what, extra=(group.name,), order=order, frame=_WHOLE
        )
        return value if read is None else Cast(value, found)

    return E.Expr(lower, inner._name, False)


def strategy(inner, how):
    """`inner.fill_null(strategy=how)`."""
    if how == "forward":
        return inner.forward_fill()
    if how == "backward":
        return inner.backward_fill()
    if how in ("min", "max", "mean", "zero", "one"):
        raise UnsupportedOperation(
            f"fill_null: strategy={how!r} is not supported; 'forward' and 'backward' are, "
            "or fill with a value: fill_null(value)"
        )
    raise ValueError(
        "fill_null: strategy must be one of 'forward', 'backward', 'min', 'max', 'mean', "
        f"'zero' or 'one', not {how!r}"
    )


def interpolate(inner, method):
    """`inner.interpolate(method)`."""
    E = _expr()
    if method == "nearest":
        raise UnsupportedOperation("interpolate: method='nearest' is not supported; only method='linear' is")
    if method != "linear":
        raise ValueError(f"interpolate: method must be 'linear' or 'nearest', not {method!r}")
    inner._no_agg("interpolate")
    what = "interpolate()"

    def lower(scope):
        arg = inner._lower(scope)
        order = scope.order(what)
        found = scope.arrow_type(arg)
        if found not in _INTERPOLATED:
            raise UnsupportedOperation(
                f"{scope._verb}: interpolate of a column of type {found} is not supported yet; "
                "cast it to int64 or float64"
            )
        value = arg if found == "float64" else Cast(arg, "float64")
        column = scope.named(value, what)
        here = ColRef(column)
        rows = scope.window("row_number", None, what, order=order)
        before = scope.window_by("count", column, what, order=order, frame=_FORWARD)
        after = scope.window_by("count", column, what, order=order, frame=_BACKWARD)
        rn = rows.name
        gf, gb = (before.name,), (after.name,)
        last = scope.window_by("max", column, what, extra=gf)
        last_row = scope.window_by("min", rn, what, extra=gf)
        next_ = scope.window_by("max", column, what, extra=gb)
        next_row = scope.window_by("max", rn, what, extra=gb)

        def span(top, bottom):
            return Cast(Arith("sub", top, bottom), "float64")

        line = Arith(
            "add",
            last,
            Arith("div", Arith("mul", Arith("sub", next_, last), span(rows, last_row)), span(next_row, last_row)),
        )
        out = When(
            (
                (Unary("is_not_null", here), here),
                (Compare("eq", before, Lit(0)), Lit(None)),
                (Compare("eq", after, Lit(0)), Lit(None)),
            ),
            line,
        )
        return out if found != "float32" else Cast(out, "float32")

    return E.Expr(lower, inner._name, False)

