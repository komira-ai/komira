"""`komira.cut`: a number column sorted into bins given by their edges.

The answer is one CASE over the Series, a condition per bin holding that
bin's label (a string) or number (an int64), and NULL for a value in no bin
and for NULL. It runs nothing.
"""

from __future__ import annotations

from typing import TYPE_CHECKING

from . import _ops
from ._errors import UnsupportedOperation

if TYPE_CHECKING:
    from ._series import Series

__all__ = ["cut"]

_NUMBER_TYPES = frozenset(
    {"int8", "int16", "int32", "int64", "uint8", "uint16", "uint32", "uint64", "float16", "float32", "float64"}
)
# The most edges: the plan's CASE takes at most 255 conditions.
_MAX_EDGES = 256


def _edges_of(bins: object) -> tuple[int | float, ...]:
    if not isinstance(bins, (list, tuple)):
        raise TypeError(f"cut() takes bins as a list of edges, not a {type(bins).__name__}")
    for edge in bins:
        if isinstance(edge, bool) or not isinstance(edge, (int, float)):
            raise TypeError(f"cut() takes the edges in bins as numbers, not a {type(edge).__name__}")
    edges = tuple(bins)
    if len(edges) < 2:
        raise ValueError("cut() needs at least 2 bin edges")
    if not all(a < b for a, b in zip(edges, edges[1:])):
        raise ValueError("bins must increase monotonically.")
    return edges


def cut(
    x: Series,
    bins: list[int | float] | tuple[int | float, ...],
    right: bool = True,
    labels: list[str] | tuple[str, ...] | bool | None = None,
    retbins: bool = False,
    precision: int = 3,
    include_lowest: bool = False,
    duplicates: str = "raise",
    ordered: bool = True,
) -> Series:
    """The number Series `x` sorted into the bins between the edges `bins`
    (a list of 2 to 256 numbers that increase, `float("inf")` allowed): a
    Series of the same frame holding the label of the bin the value is in,
    from `labels` (a list of str, one per bin), or the bin's number from 0 for
    `labels=False`; NULL for a NULL and for a value in no bin. A bin is open
    at its lower edge and closed at its upper one, or the other way round for
    `right=False`; `include_lowest=True` closes the first bin's lower edge
    when `right=True`. `precision` and `ordered` shape pandas' interval labels
    and categorical order, which string labels do not have, and change
    nothing. Refused by name: `bins` as a count, `labels=None`,
    `retbins=True`, `duplicates` other than "raise", and a column that is not
    a number."""
    from ._series import Series

    if isinstance(bins, int) and not isinstance(bins, bool):
        raise UnsupportedOperation(
            f"cut(bins={bins!r}) finds the edges from the column's least and greatest values, which needs a "
            "query: pass the edges as a list"
        )
    if labels is None:
        raise UnsupportedOperation(
            "cut(labels=None) labels each bin with a pandas Interval, which komira has no type for: "
            "pass labels=[...] or labels=False"
        )
    if retbins:
        raise UnsupportedOperation("cut(retbins=True) returns the edges beside the Series: leave retbins=False")
    if duplicates != "raise":
        raise UnsupportedOperation(f"cut(duplicates={duplicates!r}) is not supported: pass edges that differ")
    if not isinstance(x, Series):
        raise TypeError(f"cut() takes a Series, not a {type(x).__name__}")
    x._check_current()
    column = x._node.name if isinstance(x._node, _ops.ColRef) else "<expression>"
    if x._type not in _NUMBER_TYPES:
        raise UnsupportedOperation(f"cut() needs a numeric column, and the column {column!r} is {x._type}")
    if x._type == "uint64":
        raise UnsupportedOperation(
            f"cut() of the uint64 column {column!r} is not supported: it compares in int64, "
            "which holds no value above 2**63 - 1; cast the column to float64 or a smaller integer type"
        )
    edges = _edges_of(bins)
    count = len(edges) - 1
    if len(edges) > _MAX_EDGES:
        raise UnsupportedOperation(
            f"cut() of {count} bins is not supported: the plan's CASE takes at most 255"
        )
    if labels is False:
        results: list[_ops.Node] = [_ops.Lit(i) for i in range(count)]
        default: _ops.Node = _ops.Lit(None)
    else:
        if not isinstance(labels, (list, tuple)):
            raise TypeError("cut() takes labels as a list of str, or False")
        if len(labels) != count:
            raise ValueError("Bin labels must be one fewer than the number of bin edges")
        if not all(isinstance(label, str) for label in labels):
            raise TypeError("cut() takes labels as a list of str, or False")
        results = [_ops.Lit(label) for label in labels]
        default = _ops.Cast(_ops.Lit(None), None, arrow="string")
    floats = x._type in ("float16", "float32", "float64") or any(isinstance(e, float) for e in edges)
    work = "float64" if floats else "int64"
    value = x._node if x._type == work else _ops.Cast(x._node, work)
    literals = [_ops.Lit(float(e) if floats else e) for e in edges]
    cases = []
    for i, result in enumerate(results):
        low, high = literals[i], literals[i + 1]
        if right:
            closed = include_lowest and i == 0
            lower = _ops.Compare("ge" if closed else "gt", value, low)
            upper = _ops.Compare("le", value, high)
        else:
            lower = _ops.Compare("ge", value, low)
            upper = _ops.Compare("lt", value, high)
        cases.append((_ops.BoolOp("and", lower, upper), result))
    return x._derive(_ops.When(tuple(cases), default))
