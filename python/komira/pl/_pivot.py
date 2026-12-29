"""`LazyFrame.pivot`: the frame from long to wide, built as one AGGREGATE by the
index columns whose measures read `CASE WHEN on = value THEN column END` for
each value of `on_columns`, and a PROJECT above it that names the cells
(komira/_pivot.py builds both). The values of the new columns are given, so
nothing runs when it is called.
"""

from __future__ import annotations

from komira._errors import UnsupportedOperation
from komira._ops import Sort, require_columns
from komira._pivot import NAMING_TYPES, WORK_TYPES, cells_plan

__all__ = ["pivot_frame"]

_HOWS = ("len", "max", "mean", "min", "sum")
_NUMBERS = frozenset(WORK_TYPES) - {"string"}
_NAMED = "name one of 'len', 'max', 'mean', 'min', 'sum'"


def _names(what: str, value: object) -> list[str]:
    items = [value] if isinstance(value, str) else list(value) if isinstance(value, (list, tuple)) else None
    if items is None or not all(isinstance(item, str) for item in items):
        raise TypeError(f"pivot: {what} must be a str or a list of str, not {type(value).__name__}")
    return items


def _check_args(aggregate_function: object, maintain_order: object, column_naming: object) -> str:
    if aggregate_function is None:
        raise UnsupportedOperation(
            "pivot: aggregate_function=None takes a cell's one value and fails at collect when a cell has "
            f"two, which a plan cannot check: {_NAMED}"
        )
    if not isinstance(aggregate_function, str) or aggregate_function not in _HOWS:
        raise UnsupportedOperation(
            f"pivot: aggregate_function={aggregate_function!r} is not supported; {_NAMED}"
        )
    if maintain_order:
        raise UnsupportedOperation(
            "pivot: maintain_order=True keeps the order the index values first appear in, which a plan does "
            "not have: sort(...) the result"
        )
    if column_naming != "auto":
        raise UnsupportedOperation(f"pivot: column_naming={column_naming!r} is not supported; 'auto' is")
    return aggregate_function


def _on_values(on: str, dtype: str, on_columns: object) -> list:
    if not isinstance(on_columns, (list, tuple)):
        raise TypeError(f"pivot: on_columns must be a list or tuple of values, not a {type(on_columns).__name__}")
    if dtype not in NAMING_TYPES or dtype == "uint64":
        raise UnsupportedOperation(
            f"pivot: the column {on!r} is {dtype}, and pivot names columns by the values of a string or "
            "integer column"
        )
    for item in on_columns:
        right = isinstance(item, str) if dtype == "string" else isinstance(item, int) and not isinstance(item, bool)
        if not right:
            raise TypeError(
                f"pivot: on_columns holds the {type(item).__name__} {item!r}, and the column {on!r} is {dtype}"
            )
    if len(set(on_columns)) != len(on_columns):
        raise ValueError("pivot: on_columns names a value twice")
    return list(on_columns)


def pivot_frame(
    frame,
    on: object,
    on_columns: object,
    index: object,
    values: object,
    aggregate_function: object,
    maintain_order: object,
    separator: object,
    column_naming: object,
):
    """The frame `frame.pivot(...)` returns (see `LazyFrame.pivot`)."""
    how = _check_args(aggregate_function, maintain_order, column_naming)
    names = _names("on", on)
    if len(names) != 1:
        raise UnsupportedOperation("pivot: on of several columns is not supported; name one column")
    (on,) = names
    if not isinstance(separator, str):
        raise TypeError(f"pivot: separator must be a str, not {type(separator).__name__}")
    columns = frame.columns
    require_columns((on,), tuple(columns))
    keys = None if index is None else _names("index", index)
    picked = None if values is None else _names("values", values)
    if keys is None and picked is None:
        raise ValueError("pivot: index and values cannot both be None")
    require_columns((*(keys or ()), *(picked or ())), tuple(columns))
    if keys is None:
        keys = [c for c in columns if c != on and c not in picked]
    if picked is None:
        picked = [c for c in columns if c != on and c not in keys]
    for what, items in (("index", keys), ("values", picked)):
        if on in items:
            raise UnsupportedOperation(f"pivot: the column '{on}' is in both on and {what}; name another column")
    twice = sorted({n for n in (*keys, *picked) if (*keys, *picked).count(n) > 1})
    if twice:
        raise UnsupportedOperation(f"pivot: the column '{twice[0]}' is in both index and values; name it once")
    if not picked:
        raise UnsupportedOperation("pivot: values names no column; name at least one column")
    dtypes = {f.name: _type_name(f) for f in frame._wire_fields()}
    found = _on_values(on, dtypes[on], on_columns)
    if not found:
        raise UnsupportedOperation("pivot: on_columns is empty, and the frame would have no column for the values")
    for value in picked:
        if how == "len":
            continue
        if how in ("sum", "mean") and dtypes[value] not in _NUMBERS:
            raise UnsupportedOperation(
                f"pivot: aggregate_function={how!r} needs a number column, and the column '{value}' is "
                f"{dtypes[value]}; name 'len', 'max' or 'min'"
            )
        if dtypes[value] not in WORK_TYPES:
            raise UnsupportedOperation(
                f"pivot: the column '{value}' is {dtypes[value]}, and the plan's CASE gives int64, float64 "
                "and string values"
            )
    cells = []
    for value in picked:
        for item in found:
            name = str(item) if len(picked) == 1 else f"{value}{separator}{item}"
            cells.append((name, value, dtypes[value], item))
    out = [*keys, *(c[0] for c in cells)]
    for name in out:
        if out.count(name) > 1:
            raise ValueError(
                f"pivot: the output name '{name}' is produced by more than one column; "
                "rename the index columns or pick another separator"
            )
    child = frame._plan.child if isinstance(frame._plan, Sort) else frame._plan
    plan = cells_plan(child, tuple(keys), on, dtypes[on], tuple(cells), how, exist=False)
    return frame._with(plan, None)


def _type_name(field) -> str:
    from komira._plan._wire import arrow_name

    return arrow_name(field.arrow_type_id)
