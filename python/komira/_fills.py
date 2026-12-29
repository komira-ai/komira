"""`Series.ffill`, `Series.bfill` and `Series.interpolate` of the pandas-shaped
skin (komira/_series.py calls these), built over layered windows
(komira/_windows.py) in the frame's sort order. The frame must be sorted, and
the Series is a column of it.

- `ffill()`: a first window counts the column's values from the first row to
  this one (ROWS UNBOUNDED PRECEDING .. CURRENT ROW), so a value and the
  missing rows after it share one count; a second window gives the first value
  of the rows that share the row's count, over the whole partition. Rows before
  the first value have count 0 and stay missing. `bfill()` counts from this row
  to the last (ROWS CURRENT ROW .. UNBOUNDED FOLLOWING) and gives the last
  value of the rows that share the count. The column keeps its type: int64,
  float64 or string.
- `interpolate()`: float64. A value stays; a missing value between two values
  is on the straight line between them by row position; missing values before
  the first value stay missing and those after the last take the last value, as
  pandas' default `limit_direction="forward"` gives. The first layer numbers
  the rows and counts the values forward and backward; the second reads, for
  each count, the value and the row number of the value that closes the run (a
  maximum over the rows that share it).

A window reads the values of the column, missing as NULL, and respects them
(there is no IGNORE NULLS). A float NaN is a value.
"""

from __future__ import annotations

from typing import TYPE_CHECKING

from . import _ops
from ._errors import UnsupportedOperation
from ._windows import _RUNNING, _SHIFTED, Windows, _Built, _order, _placeholder

if TYPE_CHECKING:
    from ._frame import DataFrame

__all__ = ["check_limits", "fill", "interpolate"]

_TO_END = _ops.Frame("rows", "current_row", "unbounded_following")
_WHOLE = _ops.Frame("rows", "unbounded_preceding", "unbounded_following")
_INTERPOLATED = frozenset({"int8", "int16", "int32", "int64", "float32", "float64"})


def check_limits(name: str, limit: object, limit_area: object) -> None:
    """The refusals of `limit=` and `limit_area=` of `ffill` and `bfill`
    (`name`)."""
    if limit is not None:
        raise UnsupportedOperation(f"{name}(limit={limit!r}) is not supported: fill every missing value, leave limit=None")
    if limit_area is not None:
        raise UnsupportedOperation(f"{name}(limit_area={limit_area!r}) is not supported: leave limit_area=None")


def _entries(*wins: object) -> Windows:
    return tuple((_placeholder(w), w) for w in wins)


def fill(frame: DataFrame, column: str, forward: bool) -> _Built:
    """`ffill()` (`forward`) or `bfill()` of `column`."""
    verb = "ffill()" if forward else "bfill()"
    dtype = frame.dtypes[column]
    if dtype not in _SHIFTED:
        raise UnsupportedOperation(
            f"{verb} reads the column {column!r} of type {dtype}, and the window reads int64, float64 and "
            f'string columns: assign it as one of those first, as df.assign({column}=df["{column}"].astype("int64"))'
        )
    order = _order(frame, verb)
    count = _ops.WindowExpr("count", column, order_by=order, frame=_RUNNING if forward else _TO_END)
    counted = _placeholder(count)
    pick = _ops.WindowExpr(
        "first_value" if forward else "last_value", column, partition_by=(counted,), order_by=order, frame=_WHOLE
    )
    windows = _entries(count) + _entries(pick)
    return _Built(_ops.ColRef(windows[1][0]), windows)


def interpolate(frame: DataFrame, column: str) -> _Built:
    """`interpolate()` of `column`, a number column of the frame, as float64."""
    dtype = frame.dtypes[column]
    if dtype not in _INTERPOLATED:
        raise UnsupportedOperation(f"interpolate() needs a numeric column, and the column {column!r} is {dtype}")
    order = _order(frame, "interpolate()")
    windows: Windows = ()
    x = column
    if dtype != "float64":
        windows = _entries(_ops.Cast(_ops.ColRef(column), "float64"))
        x = windows[0][0]
    rows = _ops.WindowExpr("row_number", None, order_by=order)
    forward = _ops.WindowExpr("count", x, order_by=order, frame=_RUNNING)
    backward = _ops.WindowExpr("count", x, order_by=order, frame=_TO_END)
    first = _entries(rows, forward, backward)
    rn, gf, gb = (name for name, _ in first)
    before = _ops.WindowExpr("max", x, partition_by=(gf,))
    before_row = _ops.WindowExpr("min", rn, partition_by=(gf,))
    after = _ops.WindowExpr("max", x, partition_by=(gb,))
    after_row = _ops.WindowExpr("max", rn, partition_by=(gb,))
    second = _entries(before, before_row, after, after_row)
    windows = windows + first + second
    pv, pp, nv, np_ = (name for name, _ in second)

    def ref(name: str) -> _ops.Node:
        return _ops.ColRef(name)

    def as_float(name: str) -> _ops.Node:
        return _ops.Cast(ref(name), "float64")

    line = _ops.Arith(
        "add",
        ref(pv),
        _ops.Arith(
            "div",
            _ops.Arith("mul", _ops.Arith("sub", ref(nv), ref(pv)), _ops.Arith("sub", as_float(rn), as_float(pp))),
            _ops.Arith("sub", as_float(np_), as_float(pp)),
        ),
    )
    node = _ops.When(
        (
            (_ops.Unary("is_not_null", ref(x)), ref(x)),
            (_ops.Compare("eq", ref(gf), _ops.Lit(0)), _ops.Lit(None)),
            (_ops.Compare("eq", ref(gb), _ops.Lit(0)), ref(pv)),
        ),
        line,
    )
    return _Built(node, windows)
