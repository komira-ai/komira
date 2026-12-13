"""Pivots whose output columns are the values of a column
(docs/design/schema_deciding_breaker.md): `DataFrame.pivot`,
`DataFrame.pivot_table`, `komira.pivot_table` and `komira.crosstab`, and the
cell builder `komira.pl`'s `LazyFrame.pivot` shares (komira/pl/_pivot.py).

`pivot`, `pivot_table` and `crosstab` run a query at the call: the distinct
values of the `columns` column (and, for `pivot`, a check for a cell of two
rows). They return a lazy frame over the same input, which reads the input
again when it runs. The number of distinct values is capped by `PIVOT_LIMIT`.

The plan is one AGGREGATE by the index columns whose measures are, per value
`d` of the columns column, an aggregate over `CASE WHEN columns = d THEN value
END`, and a PROJECT that turns the measures into the cells; `pivot_table` and
`pivot` sort it by the index.
"""

from __future__ import annotations

from typing import TYPE_CHECKING, Any

from . import _ops
from ._errors import UnsupportedOperation
from ._missing import present

if TYPE_CHECKING:
    from ._frame import DataFrame
    from ._series import Series

__all__ = ["PIVOT_LIMIT", "crosstab", "pivot", "pivot_table"]

# The most distinct values of the columns column a pivot makes columns of.
PIVOT_LIMIT = 10_000

# The type the plan's CASE computes a value column in, by the column's type.
WORK_TYPES = {
    "int8": "int64",
    "int16": "int64",
    "int32": "int64",
    "int64": "int64",
    "uint8": "int64",
    "uint16": "int64",
    "uint32": "int64",
    "float16": "float64",
    "float32": "float64",
    "float64": "float64",
    "string": "string",
}
# The column types whose values name a column of the answer.
NAMING_TYPES = frozenset(
    {"int8", "int16", "int32", "int64", "uint8", "uint16", "uint32", "uint64", "string"}
)
_NUMBER_TYPES = frozenset(WORK_TYPES) - {"string"}
_FUNCS = {"sum": "sum", "mean": "mean", "count": "count", "min": "min", "max": "max", len: "len"}
_NO_DEFAULT: Any = object()


# ---- the cell builder both skins use ---------------------------------------


def _cast(node: _ops.Node, target: str) -> _ops.Node:
    if target in _ops.CAST_TARGETS:
        return _ops.Cast(node, target)
    return _ops.Cast(node, None, arrow=target)


def null_of(work: str) -> _ops.Node:
    """The NULL of a CASE of type `work`: a bare NULL for int64 and float64,
    a cast one for string."""
    if work in ("int64", "float64"):
        return _ops.Lit(None)
    return _ops.Cast(_ops.Lit(None), None, arrow=work)


def value_literal(value: object, dtype: str) -> _ops.Node:
    """The literal of the value `value` of a column of type `dtype`, as a
    comparison reads it: an int in the column's integer type."""
    lit = _ops.Lit(value)
    if dtype == "string" or dtype == "int64":
        return lit
    return _ops.Cast(lit, dtype)


def _fill_node(fill: object, work: str) -> _ops.Node:
    if fill is None:
        return null_of(work)
    if work == "int64" and type(fill) is int or work == "float64" and type(fill) is float:
        return _ops.Lit(fill)
    if work == "string" and type(fill) is str:
        return _ops.Lit(fill)
    return _cast(_ops.Lit(fill), work)


def cells_plan(
    child: _ops.Plan,
    keys: tuple[str, ...],
    on: str,
    on_type: str,
    cells: tuple[tuple[str, str, str, object], ...],
    how: str,
    *,
    exist: bool,
    fill: object = None,
) -> _ops.Plan:
    """The pivot of `child`: one row per group of `keys`, the key columns,
    then a column per cell of `cells`, each (output name, value column, the
    column's type, value `d` of `on`). `on_type` is the type of `on`. `how`
    is "sum", "mean", "count", "min", "max" or "len", over the rows where
    `on = d`.

    With `exist`, a cell with no row is NULL (`fill` when given), a sum of
    only NULL values is 0, and `count` and `len` give NULL for no row; without
    it a sum and a `len` of no row are 0 and the rest NULL. The types are the
    sum's int64 or float64, the mean's float64, the count's and len's int64,
    and the value column's own for `min` and `max`."""
    aggs: list[tuple[str, _ops.Agg]] = []
    items: list[tuple[str, _ops.Node]] = [(k, _ops.ColRef(k)) for k in keys]
    for i, (name, column, dtype, d) in enumerate(cells):
        hit = _ops.Compare("eq", _ops.ColRef(on), value_literal(d, on_type))
        work = WORK_TYPES.get(dtype, "int64")
        value = _ops.ColRef(column) if how == "len" or dtype == work else _cast(_ops.ColRef(column), work)
        picked = _ops.When(((hit, value),), null_of(work)) if how != "len" else None
        one = _ops.When(((hit, _ops.Lit(1)),), _ops.Lit(None))
        count, measure = f"__pivot_n{i}", f"__pivot_v{i}"
        if how in ("count", "len") or exist:
            aggs.append((count, _ops.Agg("count", (one,))))
        if how == "len":
            result, out = "int64", _ops.ColRef(count)
            cases = ((_ops.Compare("gt", _ops.ColRef(count), _ops.Lit(0)), out),) if exist else ()
        elif how == "count":
            aggs.append((measure, _ops.Agg("count", (picked,))))
            result = "int64"
            cases = ((_ops.Compare("gt", _ops.ColRef(count), _ops.Lit(0)), _ops.ColRef(measure)),)
        else:
            aggs.append((measure, _ops.Agg(how, (picked,))))
            result = "float64" if how == "mean" else work
            cases = ((_ops.Unary("is_not_null", _ops.ColRef(measure)), _ops.ColRef(measure)),)
            if how == "sum":
                zero = _ops.Lit(0) if work == "int64" else _ops.Lit(0.0)
                if exist:
                    cases += ((_ops.Compare("gt", _ops.ColRef(count), _ops.Lit(0)), zero),)
        default = _fill_node(fill, result)
        if how == "sum" and not exist:
            default = zero
        if how == "len" and not exist:
            cell = _ops.ColRef(count)
        else:
            cell = _ops.When(cases, default)
        if how in ("min", "max") and dtype != work:
            cell = _cast(cell, dtype)
        items.append((name, cell))
    return _ops.Project(_ops.aggregate(child, keys, tuple(aggs)), tuple(items))


def number_check(verb: str, aggfunc: str, column: str, dtype: str) -> None:
    """The refusal of a sum or mean of a column that is not a number."""
    if dtype not in _NUMBER_TYPES:
        raise UnsupportedOperation(
            f"{verb}(aggfunc={aggfunc!r}) needs a number column, and the column {column!r} is {dtype}: "
            "name 'count', 'max', 'min' or len"
        )


def case_check(verb: str, column: str, dtype: str) -> None:
    """The refusal of a value column whose type the plan's CASE cannot give."""
    if dtype not in WORK_TYPES:
        raise UnsupportedOperation(
            f"{verb}(values={column!r}) of a column of type {dtype} is not supported yet: "
            "the plan's CASE gives int64, float64 and string values"
        )


def naming_check(verb: str, columns: str, dtype: str) -> None:
    """The refusal of a column whose values cannot name columns."""
    if dtype not in NAMING_TYPES:
        raise UnsupportedOperation(
            f"{verb}(columns={columns!r}) names columns by the values of a {dtype} column, which is not "
            "supported: cast it to string first"
        )


# ---- running the small plans -----------------------------------------------


def distinct_values(frame: DataFrame, plan: _ops.Plan, column: str) -> list:
    """The distinct values of `column` of `plan` (a plan over `frame`'s
    sources), ascending with NULL last, run now. At most `PIVOT_LIMIT` + 1
    values come back."""
    found = _ops.limit(
        _ops.sort(_ops.distinct(_ops.select(plan, (column,))), (_ops.SortKey(column),)),
        PIVOT_LIMIT + 1,
    )
    return frame._derive(found).materialize().to_arrow().column(0).to_pylist()


def _has_rows(frame: DataFrame, plan: _ops.Plan) -> bool:
    return frame._derive(plan).materialize().to_arrow().num_rows > 0


# ---- argument checks -------------------------------------------------------


def _index_of(index: object, verb: str) -> tuple[str, ...]:
    if index is None:
        raise UnsupportedOperation(
            f"{verb}(index=None) is not supported: komira frames have no index to pivot on; pass index="
        )
    names = (index,) if isinstance(index, str) else tuple(index) if isinstance(index, (list, tuple)) else None
    if not names or not all(isinstance(n, str) for n in names):
        raise TypeError(f"{verb} takes index as a column name or a list of names, not a {type(index).__name__}")
    for name in names:
        if names.count(name) > 1:
            raise ValueError(f"{verb} names the index column {name!r} twice")
    return names


def _check_table_args(
    values: object,
    columns: object,
    aggfunc: object,
    fill_value: object,
    margins: object,
    dropna: object,
    observed: object,
    sort: object,
    kwargs: dict[str, object],
) -> str:
    """The checks of `pivot_table`'s arguments but the columns' existence;
    gives the reduction's name."""
    if isinstance(values, (list, tuple)):
        raise UnsupportedOperation(
            f"pivot_table(values={values!r}) gives a column per pair of value and label, which a komira "
            "frame cannot name: pass one column as a str"
        )
    if values is None:
        raise UnsupportedOperation("pivot_table(values=None) pivots every other column: pass one column as values=")
    if not isinstance(values, str):
        raise TypeError(f"pivot_table takes values as a column name, not a {type(values).__name__}")
    if isinstance(columns, (list, tuple)):
        raise UnsupportedOperation(
            f"pivot_table(columns={columns!r}) of several columns is not supported: pass one column as a str"
        )
    if not isinstance(columns, str):
        if columns is None:
            raise UnsupportedOperation(
                "pivot_table(columns=None) is not supported: a pivot makes a column of each value of one "
                "column; pass columns="
            )
        raise TypeError(f"pivot_table takes columns as a column name, not a {type(columns).__name__}")
    try:
        how = _FUNCS[aggfunc]
    except (KeyError, TypeError):
        raise UnsupportedOperation(
            f"pivot_table(aggfunc={aggfunc!r}) is not supported: name one of 'count', 'max', 'mean', "
            "'min', 'sum' or len"
        ) from None
    if margins:
        raise UnsupportedOperation("pivot_table(margins=True) is not supported: the margins row and column are not built")
    if dropna is False:
        raise UnsupportedOperation(
            "pivot_table(dropna=False) keeps missing keys, and a missing columns value would name a column: "
            "leave dropna=True"
        )
    if observed is False:
        raise UnsupportedOperation(
            "pivot_table(observed=False) acts on categorical keys, which komira does not have: leave observed=True"
        )
    if sort is False:
        raise UnsupportedOperation(
            "pivot_table(sort=False) keeps the order the keys first appear in, which a frame does not have: "
            "leave sort=True"
        )
    if kwargs:
        raise UnsupportedOperation(f"pivot_table({sorted(kwargs)[0]}=...) is not supported")
    if fill_value is not None and (isinstance(fill_value, bool) or not isinstance(fill_value, (int, float, str))):
        raise TypeError(f"pivot_table fill_value must be a number or a str, not a {type(fill_value).__name__}")
    return how


def _names_of(verb: str, columns: str, found: list, keys: tuple[str, ...]) -> list[str]:
    names = [str(d) for d in found]
    for name in names:
        if name in keys:
            raise UnsupportedOperation(f"{verb}: the value {name!r} of {columns!r} is also an index column's name")
    return names


# ---- the verbs -------------------------------------------------------------


def pivot_table(
    frame: DataFrame,
    values: object = None,
    index: object = None,
    columns: object = None,
    aggfunc: object = "mean",
    fill_value: object = None,
    margins: object = False,
    dropna: object = True,
    margins_name: object = "All",
    observed: object = True,
    sort: object = True,
    **kwargs: object,
) -> DataFrame:
    """Runs a query at the call: the distinct values of `columns` (at most
    `PIVOT_LIMIT`). The frame it returns is lazy and reads this frame again
    when it runs: one row per `index` key (sorted ascending), the index
    columns, then a column per value of `columns`, named by the value as text,
    holding `aggfunc` ("sum", "mean", "count", "min", "max" or `len`) of the
    `values` column over the rows of the cell, NULL for a cell with no row
    (`fill_value` replaces it). Rows with a missing key are left out, and for
    mean, min and max so are rows with a missing value. Refused by name: a
    list of `values` or `columns`, `margins`, `dropna=False`,
    `observed=False`, `sort=False`, a column whose values cannot name columns,
    and a value that names an index column."""
    how = _check_table_args(values, columns, aggfunc, fill_value, margins, dropna, observed, sort, kwargs)
    keys = _index_of(index, "pivot_table")
    _ops.require_columns((*keys, values, columns), frame._plan.columns)
    if columns in keys:
        raise UnsupportedOperation(f"pivot_table: {columns!r} is both an index column and the columns column")
    dtypes = frame.dtypes
    if how in ("sum", "mean"):
        number_check("pivot_table", how, values, dtypes[values])
    if how != "len":
        case_check("pivot_table", values, dtypes[values])
    naming_check("pivot_table", columns, dtypes[columns])
    guards = [_ops.Unary("is_not_null", _ops.ColRef(k)) for k in (*keys, columns)]
    if how in ("mean", "min", "max"):
        guards.append(present(_ops.ColRef(values), dtypes[values]))
    plan = _ops.filter_(frame._plan, _ops.and_all(tuple(guards)))
    found = distinct_values(frame, plan, columns)
    if len(found) > PIVOT_LIMIT:
        raise UnsupportedOperation(
            f"pivot_table(columns={columns!r}): {columns!r} has more than {PIVOT_LIMIT} distinct values; "
            "filter the frame first"
        )
    names = _names_of("pivot_table", columns, found, keys)
    if not found:
        return frame._derive(_ops.sort(_ops.select(plan, keys), tuple(_ops.SortKey(k) for k in keys)))
    cells = tuple((n, values, dtypes[values], d) for n, d in zip(names, found))
    built = cells_plan(plan, keys, columns, dtypes[columns], cells, how, exist=True, fill=fill_value)
    return frame._derive(_ops.sort(built, tuple(_ops.SortKey(k) for k in keys)))


def _single(value: object, name: str) -> str:
    if value is _NO_DEFAULT:
        raise UnsupportedOperation(f"pivot() needs {name}=: komira frames have no index to default to")
    if isinstance(value, (list, tuple)):
        raise UnsupportedOperation(
            f"pivot({name}={value!r}) of several columns is not supported: pass one column as a str"
        )
    if not isinstance(value, str):
        raise TypeError(f"pivot takes {name} as a column name, not a {type(value).__name__}")
    return value


def pivot(frame: DataFrame, columns: object, index: object = _NO_DEFAULT, values: object = _NO_DEFAULT) -> DataFrame:
    """Runs two queries at the call: the distinct values of `columns` (at
    most `PIVOT_LIMIT`) and a check that no pair of `index` and `columns` has
    two rows. The frame it returns is lazy and reads this frame again when it
    runs: one row per `index` value (a NULL value its own row, sorted
    ascending with NULL last), the index column, then a column per value of
    `columns`, named by the value as text, holding the one `values` value of
    the cell, NULL where there is no row. A pair with two rows is a
    `ValueError`; a NULL value of `columns`, a list of columns and a missing
    argument are refused by name."""
    columns = _single(columns, "columns")
    key = _single(index, "index")
    value = _single(values, "values")
    _ops.require_columns((key, value, columns), frame._plan.columns)
    if columns == key:
        raise UnsupportedOperation(f"pivot: {columns!r} is both the index and the columns column")
    dtypes = frame.dtypes
    case_check("pivot", value, dtypes[value])
    naming_check("pivot", columns, dtypes[columns])
    found = distinct_values(frame, frame._plan, columns)
    if len(found) > PIVOT_LIMIT:
        raise UnsupportedOperation(
            f"pivot(columns={columns!r}): {columns!r} has more than {PIVOT_LIMIT} distinct values; "
            "filter the frame first"
        )
    if found and found[-1] is None:
        raise UnsupportedOperation(f"pivot(columns={columns!r}): a missing value of {columns!r} would name a column")
    names = _names_of("pivot", columns, found, (key,))
    pairs = _ops.aggregate(frame._plan, (key, columns), (("__pivot_n", _ops.Agg("count")),))
    twice = _ops.limit(_ops.filter_(pairs, _ops.Compare("gt", _ops.ColRef("__pivot_n"), _ops.Lit(1))), 1)
    if _has_rows(frame, twice):
        raise ValueError("Index contains duplicate entries, cannot reshape")
    order = (_ops.SortKey(key),)
    if not found:
        return frame._derive(_ops.sort(_ops.select(frame._plan, (key,)), order))
    cells = tuple((n, value, dtypes[value], d) for n, d in zip(names, found))
    built = cells_plan(frame._plan, (key,), columns, dtypes[columns], cells, "max", exist=False)
    return frame._derive(_ops.sort(built, order))


def _own_column(frame: DataFrame | None, series: object) -> tuple[DataFrame, str]:
    from ._series import Series

    if (
        not isinstance(series, Series)
        or series._windows
        or not isinstance(series._node, _ops.ColRef)
        or (frame is not None and series._frame is not frame)
    ):
        raise UnsupportedOperation(
            'crosstab() takes two columns of one frame, as komira.crosstab(df["a"], df["b"])'
        )
    series._check_current()
    return series._frame, series._node.name


def crosstab(
    index: Series,
    columns: Series,
    values: Series | None = None,
    rownames: object = None,
    colnames: object = None,
    aggfunc: object = None,
    margins: bool = False,
    margins_name: str = "All",
    dropna: bool = True,
    normalize: object = False,
) -> DataFrame:
    """Runs a query at the call, as `pivot_table` does. `index` and `columns`
    are two columns of one frame, `df["a"]` and `df["b"]`. Without `values`
    the frame it returns holds, per value of `index`, the number of rows of
    each value of `columns` (0 for a pair that never occurs, int64). With
    `values`, a column of the same frame, and `aggfunc`, it is
    `pivot_table(values=..., index=..., columns=..., aggfunc=...)`. Refused by
    name: `rownames`, `colnames`, `margins`, `normalize`, `dropna=False`, and
    `values` without `aggfunc` or the other way round."""
    frame, row = _own_column(None, index)
    _, col = _own_column(frame, columns)
    if values is not None and aggfunc is None:
        raise ValueError("values cannot be used without an aggfunc.")
    if aggfunc is not None and values is None:
        raise ValueError("aggfunc cannot be used without values.")
    for name, value in (("rownames", rownames), ("colnames", colnames)):
        if value is not None:
            raise UnsupportedOperation(f"crosstab({name}=...) is not supported")
    if margins:
        raise UnsupportedOperation("crosstab(margins=...) is not supported")
    if normalize is not False:
        if normalize is True:
            raise UnsupportedOperation("crosstab(normalize=True) is not supported: the shares are not built")
        raise UnsupportedOperation("crosstab(normalize=...) is not supported")
    if dropna is False:
        raise UnsupportedOperation("crosstab(dropna=...) is not supported")
    if values is None:
        return pivot_table(frame, values=row, index=row, columns=col, aggfunc=len, fill_value=0)
    _, value = _own_column(frame, values)
    return pivot_table(frame, values=value, index=row, columns=col, aggfunc=aggfunc)
