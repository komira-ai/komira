"""Window functions of the pandas-shaped DataFrame (docs/design/dataframe_surface.md,
section 7; docs/design/dataframe_surface_verbs.md, the `window` section).

A window gives one value per row, computed over other rows. In the plan it is
a `WindowExpr` item of a projection (komira/_ops), which the encoder sends as a
partition-by node (komira/_plan/_window.py). A Series that reads windows holds
each one, under a placeholder name, beside its expression, and the expression
reads the window as a column of that name; so a window combines with columns,
literals and other windows as any column does:
`df["v"] - df.groupby("k")["v"].transform("mean")`.

The verbs that take a Series compute its windows first. `assign` (and
`df["x"] = ...`) builds a projection that keeps the frame's columns and
appends one column per window, `_w0`, `_w1`, ... (an underscore is prepended
until the name is not one of the frame's), and over it the projection of the
frame's columns and the assigned ones, each placeholder read as its window's
column. A filter builds the same window projection, over it a projection of
the frame's columns and the predicate as an int64 column (`_keep`, 1 where
the predicate holds and 0 elsewhere, underscores prepended as above; the
engine's filter takes no CASE, and a window's value often is one), the
filter `_keep = 1` and a projection back to the frame's columns. Over a sort that the verb keeps (an
assign that replaces no sort key, any filter) both go under the sort, as
`with_columns` and `filter_` place a projection and a filter.

The verbs, each of one column but the last, and what each builds:

- `df.groupby(keys)["c"].transform(func)`, func one of "sum", "mean", "min",
  "max", "count": the aggregate over the row's group (its partition, no
  order, the whole partition). A sum of a group with no values is 0, as in
  pandas' `min_count=0` (`CASE WHEN w IS NOT NULL THEN w ELSE 0 END`).
- `cumsum()`, `cummin()`, `cummax()` of a column, or of `groupby(keys)["c"]`:
  the aggregate over the rows from the first of the partition to this one
  (ROWS UNBOUNDED PRECEDING .. CURRENT ROW), in the order of the frame's sort,
  each key with its direction and its NULL placement.
  A frame that is not sorted has no row order, so they are refused there
  (section 7). A missing value stays missing (`skipna=True`).
- `rolling(window, min_periods=None)` of a column, then `sum()`, `mean()`,
  `min()` or `max()`: the aggregate over this row and the `window - 1` rows
  before it in the frame's sort order (ROWS n - 1 PRECEDING .. CURRENT ROW),
  missing when fewer than `min_periods` (by default `window`) of those rows
  hold a value: a second window counts them. The answer is float64, as
  pandas gives it.
- `rank(method, ascending=True, na_option="keep", pct=False)` of a column or
  of `groupby(keys)["c"]`, as float64, as pandas gives it; a missing value has
  a missing rank (`na_option="keep"`), or ranks after every value (`"bottom"`)
  or before every value (`"top"`). `"min"` is RANK and `"dense"` DENSE_RANK,
  ordered by the column itself. `"max"` is the minimum rank plus the rows of
  an equal value (NULLs equal to NULLs) less 1, taken from a RANK in the
  reverse order and a count of the partition's rows; `"average"` is
  `(min + max) / 2`; `"first"` is ROW_NUMBER ordered by the column and then by
  the frame's sort, so a frame that is not sorted is refused. `pct=True`
  divides each rank by a count: the values that are not missing for
  `na_option="keep"` and every row for `"top"` and `"bottom"`; for
  `"dense"` by the number of distinct values (two DENSE_RANKs, in the two
  orders, less 1). The frame's sort is no order of `"min"`, `"max"`,
  `"average"` or `"dense"`.
- `shift(periods=1)` of a column, or of `groupby(keys)["c"]` (within each
  group): the value `periods` rows before this one in the frame's sort order
  (LAG), or `-periods` rows after it when `periods` is negative (LEAD), the
  column itself for 0; missing where there is no such row. The column keeps
  its type. LAG and LEAD read int64, float64, string and timestamp columns
  (of any unit); another type is refused.
- `diff(periods=1)` of a number column, or of `groupby(keys)["c"]`: the
  column less its `shift(periods)`, computed in the column's type and given
  as float64, as pandas gives it. Of a timestamp column the difference is a
  duration of the column's unit (`duration_us` for `timestamp` and
  `timestamp_us`), with no cast.
- `pct_change(periods=1)` of a number column: the column over its
  `shift(periods)`, less 1, as float64. Over a previous value of 0 the answer
  is pandas' division by zero: inf for a positive value, -inf for a negative
  one and NaN for 0 or NaN (the engine's division answers NULL there, so a
  CASE gives these). A previous value of -0.0 is taken as 0, where pandas'
  division by -0.0 flips the sign of the infinity.
- `df.duplicated(subset, keep)`: `ROW_NUMBER() > 1` over the rows of each
  value of the subset (keep "first" or "last"; the row numbered 1 is any one
  of them, as a plan has no row order), or `COUNT(*) > 1` (keep=False), the
  count reading a column of the literal 1 projected below the windows (`_one`,
  underscores prepended as above). `df.drop_duplicates(subset, keep)` over
  fewer than every column keeps the rows whose window is 1, with the plan of
  polars' `unique(subset)`: the windows, a filter on the window's column and
  a projection back to the frame's columns.

Under `groupby(dropna=True)`, pandas' default, a row whose key is missing
belongs to no group, and its value is missing.

A window may read the column of an earlier window of the same Series: its
argument, a partition key or an order key may be that window's placeholder,
and so may a plain expression entry (a `Node` beside the windows, projected as
a column of its layer). Each entry has a layer, 1 more than the greatest layer
of the entries it reads (plain columns are layer 0), and `_computed` builds one
projection per layer, each keeping every column below it. Windows that read no
other window are all of layer 1 and give one projection, as they always have.
"""

from __future__ import annotations

import hashlib
from typing import TYPE_CHECKING

from . import _dates, _ops
from ._errors import UnsupportedOperation
from ._missing import not_nan

if TYPE_CHECKING:
    from ._frame import DataFrame
    from ._series import Series

__all__ = [
    "Rolling",
    "Windows",
    "check_shift_arguments",
    "cumulative",
    "diff",
    "duplicates",
    "filter_plan",
    "merged",
    "project_plan",
    "pct_change",
    "rank",
    "shift",
    "transform",
    "unique_rows",
]

# The windows a Series reads: (placeholder, entry) pairs, in the order they
# first appear, an entry being a WindowExpr or a plain expression node. An
# entry that reads the placeholder of another comes after it.
Windows = tuple[tuple[str, object], ...]

_PLACEHOLDER = "__komira_window_"
_RUNNING = _ops.Frame("rows", "unbounded_preceding", "current_row")
_TRANSFORMS = {"sum": "sum", "mean": "avg", "min": "min", "max": "max", "count": "count"}
_TRANSFORM_NAMES = ", ".join(sorted(_TRANSFORMS))
_RANKS = {"min": "rank", "max": "rank", "average": "rank", "first": "row_number", "dense": "dense_rank"}
_RANK_METHODS = "'average', 'min', 'max', 'first' or 'dense'"
_NUMBERS = frozenset(
    {"int8", "int16", "int32", "int64", "uint8", "uint16", "uint32", "uint64", "float16", "float32", "float64"}
)
_CASE_NULLS = frozenset({"int64", "float64"})
_TIMESTAMPS = frozenset({"timestamp", "timestamp_s", "timestamp_ms", "timestamp_us", "timestamp_ns"})
# The types the engine's LAG and LEAD read.
_SHIFTED = frozenset({"int64", "float64", "string"}) | _TIMESTAMPS
# The argument of a count window that counts every row of its partition, NULLs
# and all: `_computed` reads it from a column of the literal 1.
_EVERY_ROW = "__komira_every_row"


# ---- the windows of a Series ---------------------------------------------------


def _placeholder(win: object) -> str:
    """The name a Series reads `win` (a window, or an expression node held
    beside the windows) by: the same for equal entries, so one read twice is
    computed once."""
    return _PLACEHOLDER + hashlib.sha256(repr(win).encode("utf-8")).hexdigest()[:20]


def merged(*groups: Windows) -> Windows:
    """The windows of `groups`, each once, in the order they first appear."""
    out: dict[str, object] = {}
    for group in groups:
        for name, win in group:
            out.setdefault(name, win)
    return tuple(out.items())


# ---- the plans of the verbs that take a Series -------------------------------


def _counting(win: _ops.WindowExpr, column: str) -> _ops.WindowExpr:
    """`win`, a count of every row, as a count of the column `column`."""
    return _ops.WindowExpr(win.func, column, win.offset, win.partition_by, win.order_by, win.frame)


def _reads(entry: object) -> tuple[str, ...]:
    """The columns `entry`, a window or an expression node, reads."""
    if isinstance(entry, _ops.WindowExpr):
        names = (entry.arg,) if entry.arg else ()
        return names + entry.partition_by + tuple(key.column for key in entry.order_by)
    return tuple(sorted(_ops.referenced_columns(entry)))


def _renamed(win: _ops.WindowExpr, names: dict[str, str]) -> _ops.WindowExpr:
    """`win` reading the columns `names` gives for the placeholders it names."""
    return _ops.WindowExpr(
        win.func,
        names.get(win.arg, win.arg) if win.arg else win.arg,
        win.offset,
        tuple(names.get(c, c) for c in win.partition_by),
        tuple(_ops.SortKey(names.get(k.column, k.column), k.descending, k.nulls_first) for k in win.order_by),
        win.frame,
    )


def _computed(plan: _ops.Plan, windows: Windows) -> tuple[_ops.Plan, dict[str, _ops.Node]]:
    """The projections of `plan`'s columns and one column per window entry, and
    the reference that replaces each placeholder: one projection per layer (see
    the module docstring), the entries of a layer after the ones they read. A
    count of every row (its argument `_EVERY_ROW`) reads a column of the
    literal 1, `_one`, projected below the windows."""
    taken = set(plan.columns)

    def free(name: str) -> str:
        while name in taken:
            name = "_" + name
        taken.add(name)
        return name

    if any(isinstance(win, _ops.WindowExpr) and win.arg == _EVERY_ROW for _, win in windows):
        one = free("_one")
        plan = _ops.Project(plan, tuple((c, _ops.ColRef(c)) for c in plan.columns) + ((one, _ops.Lit(1)),))
        windows = tuple(
            (placeholder, _counting(win, one) if isinstance(win, _ops.WindowExpr) and win.arg == _EVERY_ROW else win)
            for placeholder, win in windows
        )
    columns = {placeholder: free(f"_w{i}") for i, (placeholder, _) in enumerate(windows)}
    subs: dict[str, _ops.Node] = {placeholder: _ops.ColRef(name) for placeholder, name in columns.items()}
    layer: dict[str, int] = {}
    for placeholder, entry in windows:
        layer[placeholder] = 1 + max((layer[n] for n in _reads(entry) if n in layer), default=0)
    for depth in range(1, max(layer.values(), default=0) + 1):
        items: list[tuple[str, object]] = [(c, _ops.ColRef(c)) for c in plan.columns]
        for placeholder, entry in windows:
            if layer[placeholder] != depth:
                continue
            if isinstance(entry, _ops.WindowExpr):
                items.append((columns[placeholder], _renamed(entry, columns)))
            else:
                items.append((columns[placeholder], _ops.substitute(entry, subs)))
        plan = _ops.Project(plan, tuple(items))
    return plan, subs


def project_plan(plan: _ops.Plan, items: tuple[tuple[str, _ops.Node], ...], windows: Windows) -> _ops.Plan:
    """`plan` with each item's column set, as `with_columns` sets it, where the
    items read the windows `windows`."""
    if not windows:
        return _ops.with_columns(plan, items)
    by_name = dict(items)
    if isinstance(plan, _ops.Sort) and all(
        by_name.get(k.column, _ops.ColRef(k.column)) == _ops.ColRef(k.column) for k in plan.keys
    ):
        return _ops.Sort(project_plan(plan.child, items, windows), plan.keys)
    below, subs = _computed(plan, windows)
    out = [(c, _ops.substitute(by_name[c], subs) if c in by_name else _ops.ColRef(c)) for c in plan.columns]
    out.extend((name, _ops.substitute(node, subs)) for name, node in items if name not in plan.columns)
    return _ops.Project(below, tuple(out))


def filter_plan(plan: _ops.Plan, predicate: _ops.Node, windows: Windows) -> _ops.Plan:
    """The rows of `plan` where `predicate`, which reads the windows
    `windows`, is true."""
    if not windows:
        return _ops.filter_(plan, predicate)
    if isinstance(plan, _ops.Sort):
        return _ops.Sort(filter_plan(plan.child, predicate, windows), plan.keys)
    below, subs = _computed(plan, windows)
    # The predicate is a column of its own, 1 where it holds and 0 elsewhere
    # (where it is false or missing), and the filter reads that column: a
    # window's value is a CASE (the masks above), and the engine's filter takes
    # no CASE in its predicate.
    name = "_keep"
    while name in below.columns:
        name = "_" + name
    flag = _ops.When(((_ops.substitute(predicate, subs), _ops.Lit(1)),), _ops.Lit(0))
    kept = _ops.Project(below, tuple((c, _ops.ColRef(c)) for c in plan.columns) + ((name, flag),))
    test = _ops.Compare("eq", _ops.ColRef(name), _ops.Lit(1))
    return _ops.select(_ops.Filter(kept, test), plan.columns)


# ---- the verbs -----------------------------------------------------------------


def _present(names: tuple[str, ...]) -> _ops.Node:
    return _ops.and_all(tuple(_ops.Unary("is_not_null", _ops.ColRef(n)) for n in names))


def _null(dtype: str) -> _ops.Node:
    """A NULL of the type `dtype`, the default of a CASE of that type."""
    if dtype in _CASE_NULLS:
        return _ops.Lit(None)
    return _ops.Cast(_ops.Lit(None), None, arrow=dtype)


def _need_number(frame: DataFrame, column: str, verb: str) -> None:
    dtype = frame.dtypes[column]
    if dtype not in _NUMBERS:
        raise UnsupportedOperation(f"{verb} needs a numeric column, and the column {column!r} is {dtype}")


def _order(frame: DataFrame, verb: str) -> tuple[_ops.SortKey, ...]:
    keys = frame._order()
    if keys is None:
        raise UnsupportedOperation(
            f"{verb} runs in row order, and this frame is not sorted, so its rows have no order: "
            'sort it first, as df.sort_values("column")'
        )
    return keys


class _Built:
    """A window verb's answer before it is a Series: the expression and the
    windows it reads."""

    __slots__ = ("node", "windows")

    def __init__(self, node: _ops.Node, windows: Windows) -> None:
        self.node = node
        self.windows = windows


def _build(
    frame: DataFrame,
    wins: tuple[_ops.WindowExpr, ...],
    value: object,
    keys: tuple[str, ...],
    dropna: bool,
) -> _Built:
    """The expression `value(*refs)`, each ref reading one of `wins`; under
    `groupby(dropna=True)` missing where a key is."""
    windows = tuple((_placeholder(w), w) for w in wins)
    node = value(*(_ops.ColRef(name) for name, _ in windows))
    if keys and dropna:
        dtype = frame._type_name(frame._field_of(node, windows))
        node = _ops.When(((_present(keys), node),), _null(dtype))
    return _Built(node, windows)


def _masked(frame: DataFrame, column: str, node: _ops.Node, windows: Windows) -> _ops.Node:
    """`node`, missing where `column` is (skipna)."""
    dtype = frame._type_name(frame._field_of(node, windows))
    return _ops.When(((_present((column,)), node),), _null(dtype))


def transform(frame: DataFrame, column: str, keys: tuple[str, ...], dropna: bool, func: object) -> _Built:
    """`groupby(keys)[column].transform(func)`."""
    if callable(func):
        raise UnsupportedOperation(
            "transform() with a Python function runs it once per group, a user function that this release "
            f"does not run: name one of {_TRANSFORM_NAMES}"
        )
    if not isinstance(func, str):
        raise TypeError(f"transform() takes the name of a reduction, a str, not a {type(func).__name__}")
    if func not in _TRANSFORMS:
        raise UnsupportedOperation(f"transform({func!r}) is not supported: name one of {_TRANSFORM_NAMES}")
    if func in ("sum", "mean"):
        _need_number(frame, column, f"transform({func!r})")
    win = _ops.WindowExpr(_TRANSFORMS[func], column, partition_by=keys)
    if func == "sum":
        def value(w):
            return _ops.When(((_ops.Unary("is_not_null", w), w),), _ops.Lit(0))
    else:
        def value(w):
            return w
    return _build(frame, (win,), value, keys, dropna)


def cumulative(frame: DataFrame, column: str, keys: tuple[str, ...], dropna: bool, how: str, skipna: object) -> _Built:
    """`cumsum`, `cummin` and `cummax` (`how` sum, min, max) of `column`."""
    verb = f"cum{how}()"
    if not isinstance(skipna, bool):
        raise TypeError(f"cum{how} skipna must be a bool, not {type(skipna).__name__}")
    if not skipna:
        raise UnsupportedOperation(
            f"cum{how}(skipna=False) is missing from the first missing value on, which this release does not "
            "build: use skipna=True"
        )
    if how == "sum":
        _need_number(frame, column, verb)
    order = _order(frame, verb)
    win = _ops.WindowExpr(how, column, partition_by=keys, order_by=order, frame=_RUNNING)
    placeholder = _placeholder(win)

    def value(w):
        return _masked(frame, column, w, ((placeholder, win),))

    return _build(frame, (win,), value, keys, dropna)


def rank(
    frame: DataFrame,
    column: str,
    keys: tuple[str, ...],
    dropna: bool,
    method: object,
    ascending: object,
    na_option: object,
    pct: object,
) -> _Built:
    """`rank(method, ascending, na_option, pct)` of `column`.

    Every window is partitioned by `keys`. `min` is RANK and `dense` is
    DENSE_RANK, ordered by the column (its direction and its NULL placement);
    `first` is ROW_NUMBER ordered by the column and then by the frame's sort,
    so ties are numbered in the frame's order. `max` is the number of rows of
    the partition less the RANK in the reverse order, plus 1, which is the
    minimum rank plus the rows of an equal value less 1; `average` is
    `(min + max) / 2`. With `pct` each rank is divided by the count of the
    values (the rows, for `na_option` "top" and "bottom"); for `dense` by the
    number of distinct values, the sum of the DENSE_RANKs in the two orders
    less 1."""
    if method not in _RANKS:
        raise ValueError(f"method must be one of {_RANK_METHODS}")
    if not isinstance(ascending, bool):
        raise TypeError(f"rank ascending must be a bool, not {type(ascending).__name__}")
    if na_option not in ("keep", "top", "bottom"):
        raise ValueError("na_option must be one of 'keep', 'top', or 'bottom'")
    if not isinstance(pct, bool):
        raise TypeError(f"rank pct must be a bool, not {type(pct).__name__}")
    value_key = _ops.SortKey(column, descending=not ascending, nulls_first=na_option == "top")
    if method == "first":
        order = (value_key,) + _order(frame, 'rank(method="first")')
    else:
        order = (value_key,)
    wins = [_ops.WindowExpr(_RANKS[method], None, partition_by=keys, order_by=order)]
    if method in ("max", "average"):
        # The rows at or before a row in the reverse order are the rows at or
        # after it in this one.
        reverse = _ops.SortKey(column, descending=ascending, nulls_first=not value_key.nulls_first)
        wins.append(_ops.WindowExpr("rank", None, partition_by=keys, order_by=(reverse,)))
        wins.append(_ops.WindowExpr("count", _EVERY_ROW, partition_by=keys))
    if pct and method == "dense":
        # Under "keep" the NULLs of both orders come last, so neither counts them.
        reverse = _ops.SortKey(column, descending=ascending, nulls_first=na_option == "bottom")
        wins.append(_ops.WindowExpr("dense_rank", None, partition_by=keys, order_by=(reverse,)))
    elif pct and na_option == "keep":
        wins.append(_ops.WindowExpr("count", column, partition_by=keys))
    elif pct and method not in ("max", "average"):
        wins.append(_ops.WindowExpr("count", _EVERY_ROW, partition_by=keys))

    def value(*refs):
        smallest = refs[0]
        if method in ("max", "average"):
            _, behind, rows = refs[:3]
            largest = _ops.Arith("add", _ops.Arith("sub", rows, behind), _ops.Lit(1))
            if method == "max":
                number = _ops.Cast(largest, "float64")
            else:
                both = _ops.Cast(_ops.Arith("add", smallest, largest), "float64")
                number = _ops.Arith("div", both, _ops.Lit(2.0))
        else:
            number = _ops.Cast(smallest, "float64")
        if pct:
            if method == "dense":
                count = _ops.Arith("sub", _ops.Arith("add", smallest, refs[1]), _ops.Lit(1))
            else:
                count = refs[-1]
            number = _ops.Arith("div", number, _ops.Cast(count, "float64"))
        if na_option == "keep":
            number = _ops.When(((_present((column,)), number),), _ops.Lit(None))
        return number

    return _build(frame, tuple(wins), value, keys, dropna)


def _periods(periods: object, verb: str) -> int:
    if isinstance(periods, bool) or not isinstance(periods, int):
        raise TypeError(f"{verb} periods must be an int, the number of rows, not a {type(periods).__name__}")
    return periods


def check_shift_arguments(axis: object, freq: object, fill_value: object, suffix: object) -> None:
    """Refuse the arguments of `shift` that komira does not build: an axis
    but 0, and a `freq`, `fill_value` or `suffix`."""
    if axis not in (None, 0, "index") or isinstance(axis, bool):
        raise UnsupportedOperation(f"shift(axis={axis!r}) runs along a row, and a Series has one column: use axis=0")
    if freq is not None:
        raise UnsupportedOperation(
            f"shift(freq={freq!r}) moves a time index, which komira frames do not have: leave freq=None"
        )
    if fill_value is not None:
        raise UnsupportedOperation(
            f"shift(fill_value={fill_value!r}) is not supported: a row with no row to read is missing, "
            "leave fill_value at its default"
        )
    if suffix is not None:
        raise UnsupportedOperation(
            f"shift(suffix={suffix!r}) names the columns of a frame shifted by several periods; "
            "a Series shifts once: leave suffix=None"
        )


def _shifted(
    frame: DataFrame,
    column: str,
    periods: int,
    verb: str,
    keys: tuple[str, ...],
    dropna: bool,
    use: object,
) -> _Built:
    """`use(before)`, where `before` is the value of `column` `periods` rows
    before each row of its partition `keys` in the frame's sort order (after
    it when `periods` is negative), missing where there is no such row; under
    `groupby(dropna=True)` missing where a key is."""
    dtype = frame.dtypes[column]
    if dtype not in _SHIFTED:
        raise UnsupportedOperation(
            f"{verb} reads the column {column!r} of type {dtype}, and the window reads int64, float64, string "
            f'and timestamp columns: assign it as one of those first, as df.assign({column}=df["{column}"].astype("int64"))'
        )
    order = _order(frame, verb)
    if periods == 0:
        return _build(frame, (), lambda: use(_ops.ColRef(column)), keys, dropna)
    func = "lag" if periods > 0 else "lead"
    win = _ops.WindowExpr(func, column, offset=abs(periods), partition_by=keys, order_by=order)
    return _build(frame, (win,), lambda w: use(w), keys, dropna)


def _previous(frame: DataFrame, column: str, periods: int, verb: str) -> tuple[_ops.Node, Windows]:
    """The value of `column` `periods` rows before each row in the frame's
    sort order (after it when `periods` is negative), missing where there is
    no such row, and the windows it reads."""
    built = _shifted(frame, column, periods, verb, (), False, lambda before: before)
    return built.node, built.windows


def shift(
    frame: DataFrame, column: str, periods: object, keys: tuple[str, ...] = (), dropna: bool = False
) -> _Built:
    """`shift(periods)` of `column`, within each partition `keys`."""
    n = _periods(periods, "shift()")
    return _shifted(frame, column, n, f"shift({n})", keys, dropna, lambda before: before)


def _as_float(frame: DataFrame, column: str, verb: str) -> bool:
    """Whether `column`, a number column `verb` reads, is cast to float64."""
    _need_number(frame, column, verb)
    return frame.dtypes[column] != "float64"


def diff(
    frame: DataFrame, column: str, periods: object, keys: tuple[str, ...] = (), dropna: bool = False
) -> _Built:
    """`diff(periods)` of `column`, within each partition `keys`: pandas
    subtracts in the column's type and stores the answer as float64; a
    timestamp column's answer is a duration of its unit, the node a timestamp
    less a timestamp gives (komira/_series_dates.py), so `s.diff()` is
    `s - s.shift()`."""
    n = _periods(periods, "diff()")
    verb = f"diff({n})"
    dtype = frame.dtypes[column]
    if dtype in _TIMESTAMPS:
        unit = _dates.timestamp_unit(dtype)

        def timestamp_use(before: _ops.Node) -> _ops.Node:
            ticks = _ops.Arith(
                "sub", _dates.ticks(_ops.ColRef(column), dtype, unit), _dates.ticks(before, dtype, unit)
            )
            return _dates.as_duration(ticks, unit)

        return _shifted(frame, column, n, verb, keys, dropna, timestamp_use)
    cast = _as_float(frame, column, verb)

    def use(before: _ops.Node) -> _ops.Node:
        node = _ops.Arith("sub", _ops.ColRef(column), before)
        return _ops.Cast(node, "float64") if cast else node

    return _shifted(frame, column, n, verb, keys, dropna, use)


def pct_change(frame: DataFrame, column: str, periods: object) -> _Built:
    """`pct_change(periods)` of `column`: `x / x.shift(periods) - 1` as
    float64, with pandas' answer where the previous value is 0."""
    n = _periods(periods, "pct_change()")
    verb = f"pct_change({n})"
    cast = _as_float(frame, column, verb)
    before, windows = _previous(frame, column, n, verb)
    x = _ops.ColRef(column)
    if cast:
        x, before = _ops.Cast(x, "float64"), _ops.Cast(before, "float64")
    zero = _ops.Lit(0.0)
    at_zero = _ops.Compare("eq", before, zero)
    ratio = _ops.Arith("sub", _ops.Arith("div", x, before), _ops.Lit(1.0))
    # The engine may order NaN above every value, as DuckDB does, so `x > 0`
    # is checked with `x` not NaN (komira/_missing.py); `x < 0` does not hold
    # for a NaN in either order, and a NaN over 0 is NaN.
    positive = _ops.and_all((at_zero, not_nan(x, "float64"), _ops.Compare("gt", x, zero)))
    negative = _ops.and_all((at_zero, _ops.Compare("lt", x, zero)))
    other = _ops.and_all((at_zero, _ops.Unary("is_not_null", x)))
    node = _ops.When(
        (
            (positive, _ops.Lit(float("inf"))),
            (negative, _ops.Lit(float("-inf"))),
            (other, _ops.Lit(float("nan"))),
        ),
        ratio,
    )
    return _Built(node, windows)


def duplicates(names: tuple[str, ...], keep: object) -> _Built:
    """`df.duplicated(subset, keep)` over the columns `names`: true where the
    row's window is over 1. For `keep` "first" or "last" the window is
    ROW_NUMBER over the rows of each value of `names`, so every row of a value
    is true but the one numbered 1; the number follows no row order, so that
    row is any one of them, not the first or the last (a plan has no row
    order). For `keep=False` it is the count of the value's rows, so every
    row of a value more than one row has is true. A NULL is a value of its
    own, as in pandas."""
    if keep is False:
        win = _ops.WindowExpr("count", _EVERY_ROW, partition_by=names)
    else:
        win = _ops.WindowExpr("row_number", None, partition_by=names, order_by=(_ops.SortKey(names[0]),))
    placeholder = _placeholder(win)
    return _Built(_ops.Compare("gt", _ops.ColRef(placeholder), _ops.Lit(1)), ((placeholder, win),))


def unique_rows(plan: _ops.Plan, names: tuple[str, ...], keep: object) -> _ops.Plan:
    """The rows of `plan` that `duplicates(names, keep)` holds false: one row
    of each value of `names` (keep "first" or "last"), or the rows of the
    values no other row has (keep=False). The plan is polars' `unique(subset)`
    (komira/pl/_frame.py): the window projected over `plan`, the filter of the
    window's 1, and the projection back to `plan`'s columns."""
    built = duplicates(names, keep)
    below, subs = _computed(plan, built.windows)
    kept = _ops.Filter(below, _ops.Compare("eq", subs[built.windows[0][0]], _ops.Lit(1)))
    return _ops.select(kept, plan.columns)


class Rolling:
    """The windows of the rows of one column of an ordered frame, made by
    `s.rolling(window, min_periods=None)`: `sum()`, `mean()`, `min()` and
    `max()` each give a float64 Series of the frame, and run nothing."""

    __slots__ = ("_series", "_column", "_window", "_min_periods")

    def __init__(self, *args: object, **kwargs: object) -> None:
        raise TypeError('a komira Rolling is made by a Series: df["column"].rolling(3)')

    @classmethod
    def _of(cls, series: Series, column: str, window: object, min_periods: object) -> Rolling:
        if isinstance(window, bool) or not isinstance(window, int):
            if isinstance(window, str):
                raise UnsupportedOperation(
                    f"rolling({window!r}) is a window of time, which needs a time index komira frames do not "
                    "have: give the number of rows, as rolling(3)"
                )
            raise TypeError(f"rolling window must be an int, the number of rows, not a {type(window).__name__}")
        if window < 1:
            raise ValueError("rolling window must be at least 1")
        if min_periods is None:
            min_periods = window
        elif isinstance(min_periods, bool) or not isinstance(min_periods, int):
            raise TypeError(f"rolling min_periods must be an int, not {type(min_periods).__name__}")
        elif min_periods > window:
            raise ValueError(f"min_periods {min_periods} must be <= window {window}")
        elif min_periods < 0:
            raise ValueError("min_periods must be >= 0")
        elif min_periods == 0:
            raise UnsupportedOperation(
                f"rolling(min_periods={min_periods}) answers a window with no values, which this release "
                "does not build: use min_periods of 1 or more"
            )
        out = object.__new__(cls)
        object.__setattr__(out, "_series", series)
        object.__setattr__(out, "_column", column)
        object.__setattr__(out, "_window", window)
        object.__setattr__(out, "_min_periods", min_periods)
        return out

    def _reduce(self, how: str, func: str) -> Series:
        series = self._series
        series._check_current()
        frame = series._frame
        verb = f"rolling({self._window}).{how}()"
        _need_number(frame, self._column, verb)
        order = _order(frame, verb)
        n = self._window
        rows = (
            _ops.Frame("rows", "current_row", "current_row")
            if n == 1
            else _ops.Frame("rows", "preceding", "current_row", start_offset=n - 1)
        )
        wins = (_ops.WindowExpr(func, self._column, order_by=order, frame=rows),)
        if self._min_periods > 1:
            wins += (_ops.WindowExpr("count", self._column, order_by=order, frame=rows),)
        least = self._min_periods

        def value(w, count=None):
            out = _ops.Cast(w, "float64")
            if count is not None:
                out = _ops.When(((_ops.Compare("ge", count, _ops.Lit(least)), out),), _ops.Lit(None))
            return out

        built = _build(frame, wins, value, (), False)
        return series._windowed(built.node, built.windows)

    def sum(self) -> Series:
        """The sum of the values of each row's window, as float64."""
        return self._reduce("sum", "sum")

    def mean(self) -> Series:
        """The mean of the values of each row's window, as float64."""
        return self._reduce("mean", "avg")

    def min(self) -> Series:
        """The least value of each row's window, as float64."""
        return self._reduce("min", "min")

    def max(self) -> Series:
        """The greatest value of each row's window, as float64."""
        return self._reduce("max", "max")

    def __repr__(self) -> str:
        return f"<komira.Rolling window={self._window} min_periods={self._min_periods}>"

    def __setattr__(self, name: str, value: object) -> None:
        raise AttributeError(
            f"cannot set the attribute '{name}' of a komira Rolling: it is part of a plan and does not change",
            name=name,
            obj=self,
        )
