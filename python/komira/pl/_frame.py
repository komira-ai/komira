"""`LazyFrame`, the polars-shaped frame, its readers and `concat`.

A frame is a plan of the private node tree (komira._ops), the session it runs
on, the sources its scans read, and whether its rows are ordered. A verb
returns a new frame with a larger plan and runs nothing; `collect()` encodes
the plan as a `komira.plan.v1.WirePlanEnvelope` (komira._plan) and runs it on
the frame's session through the plan entry, `komira_plan_stream_run` under a
run handle (`komira_plan_stream` on a library older than ABI 1.12), which
answers a `Result`. No SQL text is made anywhere on this path.

A reader reads its file's schema when it is called, through libkomira (the
schema of a Parquet file or the source of the Parquet files a glob or a
directory names, the binding of a CSV or NDJSON file), so every verb
knows its frame's columns and their types, and a column the frame lacks is
refused at the verb that names it.

Row order (rules section 7): `sort` makes a frame ordered; `filter`, a
projection that keeps every sort key, `rename`, `head`, `limit`, `slice` and
`tail` keep it ordered, and the plan's root stays a sort (a filter or projection goes
below it, a limit above it; over a limit, the sort is written again on top).
Every other verb makes the frame unordered, `unpivot` too. `tail` and `slice` with an offset
need an ordered frame.

The sinks, `sink_csv`, `sink_parquet` and `sink_ndjson`, run the plan once with
a write target in the envelope (komira/_write.py, the steps the pandas-shaped
frame's `to_csv` takes) and return None: the engine writes the file, and no row
comes back into Python.
"""

from __future__ import annotations

import os
import warnings
from collections.abc import Callable

from komira import _write
from komira._errors import UnsupportedOperation
from komira._ops import (
    Aggregate,
    Cast,
    ColRef,
    Compare,
    Filter,
    Limit,
    Lit,
    Project,
    Sort,
    SortKey,
    StructField,
    TopN,
    When,
    WindowExpr,
    and_all,
    distinct,
    drop_nulls,
    filter_,
    rename,
    require_columns,
    scan,
    select,
    sort,
    unnest,
    walk,
    with_columns,
)
from komira._session import (
    _HIVE_AUTO,
    _HIVE_OFF,
    _HIVE_ON,
    Result,
    Session,
    _local_files_path,
    _local_path,
    _names_many_files,
    default_session,
)
from komira._sources import _FileSource

from . import _join, _names, _pivot, _sink, _window
from ._dt import truncate_unit
from ._expr import Expr, col, lit
from ._group import LazyGroupBy, group_keys
from ._scope import Broadcast, Scope, Windows
from ._struct import struct_fields

__all__ = ["LazyFrame", "LazyGroupBy", "concat", "scan_csv", "scan_ipc", "scan_ndjson", "scan_parquet"]

_OMITTED = object()
"""`explode`'s default for `empty_as_null`, told apart from an explicit value
as polars tells its own `_Omitted`."""

_EMPTY_AS_NULL_DEFAULT = (
    "In Polars 2.0, the default behavior for `empty_as_null` will change to `False`. "
    "To keep the current behavior, explicitly set `empty_as_null=True`."
)
"""polars 1.44.2's DeprecationWarning when `explode` is called without
`empty_as_null`, word for word."""


def _encoder():
    """The plan encoder, imported when a frame is first made: it needs the
    generated `komira.plan.v1` modules and protobuf, which `import komira`
    does not; the wheel ships them."""
    try:
        from komira import _plan
    except ImportError as e:
        raise ImportError(
            "komira.pl needs the plan modules komira.plan.v1 and protobuf, which this "
            f"installation of komira does not have: {e}"
        ) from e
    return _plan


def _kept(plan, predicate):
    """The rows of `plan` where `predicate` is true. A window's value can be a
    CASE (a rank is null where its value is), and the engine's filter takes no
    CASE in its predicate, so such a predicate is a column of its own, 1 where
    it holds and 0 elsewhere, and the filter reads that column (as the pandas
    frame's `filter_plan` does)."""
    if not any(isinstance(node, When) for node in walk(predicate)):
        return filter_(plan, predicate)
    name = "_keep"
    while name in plan.columns:
        name = "_" + name
    flag = When(((predicate, Lit(1)),), Lit(0))
    kept = Project(plan, tuple((c, ColRef(c)) for c in plan.columns) + ((name, flag),))
    return filter_(kept, Compare("eq", ColRef(name), Lit(1)))


class LazyFrame:
    """A lazy, polars-shaped frame: a plan, run at `collect()`.

    Made by `scan_parquet`, `scan_ndjson`, `scan_csv` or `scan_ipc`, and by the verbs of a
    frame. No verb, attribute or dunder runs a query: `len()`, `bool()`,
    `iter()` and the array protocols raise `UnsupportedOperation` naming
    `collect()`. `columns` and `schema` run nothing.
    """

    __slots__ = ("_session", "_plan", "_sources", "_order", "_fields")

    def __init__(self, session: Session, plan, sources: dict, order: tuple[SortKey, ...] | None) -> None:
        object.__setattr__(self, "_session", session)
        object.__setattr__(self, "_plan", plan)
        object.__setattr__(self, "_sources", sources)
        object.__setattr__(self, "_order", order)
        object.__setattr__(self, "_fields", None)

    # ---- the attribute rule (rules section 5) -------------------------------------

    def __getattr__(self, name: str):
        plan = object.__getattribute__(self, "_plan") if not name.startswith("_") else None
        raise _names.frame_missing(name, plan.columns if plan is not None else ())

    def __setattr__(self, name: str, value: object) -> None:
        if name.startswith("_"):
            object.__setattr__(self, name, value)
            return
        raise AttributeError(
            f"cannot set the attribute '{name}' of a LazyFrame: a frame is immutable; "
            "add or replace a column with with_columns(...)"
        )

    # ---- no dunder runs a query (rules section 2) ---------------------------------

    def _runs(self, what: str) -> UnsupportedOperation:
        return UnsupportedOperation(
            f"{what} needs the rows of the frame: run it with .collect(), which returns a Result"
        )

    def __len__(self) -> int:
        raise self._runs("len() of a LazyFrame")

    def __bool__(self) -> bool:
        raise self._runs("the truth value of a LazyFrame")

    def __iter__(self):
        raise self._runs("iterating a LazyFrame")

    def __array__(self, *args: object, **kwargs: object):
        raise self._runs("a LazyFrame as an array")

    def __arrow_c_stream__(self, requested_schema: object = None):
        raise self._runs("a LazyFrame as an Arrow stream")

    def __repr__(self) -> str:
        try:
            shown = ", ".join(f"{n}: {t}" for n, t in self.schema.items())
        except Exception:
            shown = ", ".join(self._plan.columns)
        return f"<komira.pl.LazyFrame [{shown}]>"

    # ---- what a frame knows without running ----------------------------------------

    def _wire_fields(self) -> tuple:
        if self._fields is None:
            envelope = _encoder().encode_plan(self._plan, self._sources)
            object.__setattr__(self, "_fields", tuple(envelope.plan.output_schema.fields))
        return self._fields

    @property
    def columns(self) -> list[str]:
        """The column names, in order."""
        return list(self._plan.columns)

    @property
    def width(self) -> int:
        """The number of columns."""
        return len(self._plan.columns)

    @property
    def schema(self) -> dict:
        """The columns and their types, as `{name: pyarrow.DataType}` in order."""
        from ._schema import arrow_type

        return {f.name: arrow_type(f) for f in self._wire_fields()}

    def collect_schema(self) -> dict:
        """The same as `schema`."""
        return self.schema

    # ---- building ----------------------------------------------------------------

    def _with(self, plan, order: tuple[SortKey, ...] | None) -> LazyFrame:
        return LazyFrame(self._session, plan, self._sources, order)

    def _scope(self, verb: str, *, aggregates: bool = False) -> Scope:
        return Scope(self._wire_fields(), verb, aggregates=aggregates)

    def _row_verb(self, plan) -> LazyFrame:
        """A frame of `plan`, which a filter or projection made from this
        frame's plan: ordered when the order survives it (rules section 7)."""
        if isinstance(plan, Sort):
            return self._with(plan, plan.keys)
        if self._order is None or plan == self._plan:
            return self._with(plan, self._order)
        keys = _carried(self._order, plan, self._plan)
        if keys is None:
            return self._with(plan, None)
        return self._with(Sort(plan, keys), keys)

    def _exprs(self, verb: str, exprs: tuple, named: dict) -> list[Expr]:
        out = []
        for item in exprs:
            if isinstance(item, (list, tuple)):
                out.extend(item)
            else:
                out.append(item)
        resolved = []
        for item in out:
            if isinstance(item, str):
                resolved.append(col(item))
            elif isinstance(item, Expr):
                resolved.append(item)
            else:
                raise TypeError(
                    f"{verb} takes column names and komira.pl expressions, not {type(item).__name__}"
                )
        for name, item in named.items():
            resolved.append(lit(item).alias(name))
        return resolved

    # ---- verbs ------------------------------------------------------------------

    def select(self, *exprs: object, **named: Expr) -> LazyFrame:
        """A frame of the given columns and expressions, in order, each under
        polars' output name. A select of aggregates only is one row (the
        AGGREGATE of the plan); an aggregate beside a row-wise value is
        broadcast over the rows (a window over the whole frame)."""
        items = self._exprs("select", exprs, named)
        if not items:
            raise ValueError("select needs at least one column or expression")
        names = _unique_names("select", items)
        if any(e._has_agg for e in items):
            try:
                return self._aggregate(items, names)
            except Broadcast:
                pass
        scope, windows = self._rows_scope("select", names)
        nodes = tuple(_column_literal(e._lower(scope)) for e in items)
        if not any(_reads_columns(n) for n in nodes):
            raise UnsupportedOperation(
                "select: an expression of literals only has no rows of the frame to "
                "give it; add it to the frame with with_columns(...)"
            )
        items = tuple(zip(names, nodes))
        if windows.pre or windows.wins:
            return self._windowed(windows, lambda p: Project(p, items), items)
        return self._row_verb(_project(self._plan, items))

    def _aggregate(self, items: list[Expr], names: list[str]) -> LazyFrame:
        scope = self._scope("select", aggregates=True)
        scope.reserve(names)
        nodes = [e._lower(scope) for e in items]
        child = self._plan.child if isinstance(self._plan, Sort) else self._plan
        aggs = scope.aggregates
        bare = [ColRef(slot) for slot, _ in aggs]
        if nodes == bare:
            plan = Aggregate(child, (), tuple((n, agg) for n, (_, agg) in zip(names, aggs)))
        else:
            plan = Project(Aggregate(child, (), aggs), tuple(zip(names, nodes)))
        return self._with(plan, None)

    def _rows_scope(self, verb: str, names) -> tuple[Scope, Windows]:
        """A scope of the frame's columns that gathers windows, and its
        windows (komira/pl/_window.py)."""
        fields = self._wire_fields()
        windows = Windows(fields, self._order, verb)
        scope = Scope(fields, verb, windows=windows)
        scope.reserve(names)
        return scope, windows

    def _windowed(self, windows: Windows, build, items) -> LazyFrame:
        """The frame of `build(plan)` over the frame's plan below its sort
        with the columns `windows` gathered; ordered when the outputs `items`
        keep every sort key (sorted again on top)."""
        base = self._plan.child if isinstance(self._plan, Sort) else self._plan
        plan = build(_window.windowed(base, windows))
        keys = _window.carried(self._order, items)
        if keys is None:
            return self._with(plan, None)
        return self._with(Sort(plan, keys), keys)

    def with_columns(self, *exprs: object, **named: Expr) -> LazyFrame:
        """The frame with the given expressions added as columns, or in place
        of the column of the same name (the plan of `build_with_columns_plan`:
        one PROJECT, the input columns in order, new ones appended). An
        aggregate is broadcast over the rows (a window over the whole frame, or
        over the partitions of its `over(...)`)."""
        items = self._exprs("with_columns", exprs, named)
        if not items:
            return self
        names = _unique_names("with_columns", items)
        scope, windows = self._rows_scope("with_columns", names)
        nodes = [_column_literal(e._lower(scope)) for e in items]
        if windows.pre or windows.wins:
            by_name = dict(zip(names, nodes))
            out = [(c, by_name.get(c, ColRef(c))) for c in self._plan.columns]
            out += [(n, node) for n, node in zip(names, nodes) if n not in self._plan.columns]
            out = tuple(out)
            return self._windowed(windows, lambda p: Project(p, out), out)
        return self._row_verb(with_columns(self._plan, list(zip(names, nodes))))

    def filter(self, *predicates: Expr) -> LazyFrame:
        """The rows for which every predicate is true (a null is not true). An
        aggregate in a predicate is over the whole frame (or the partitions of
        its `over(...)`), as polars broadcasts it."""
        if not predicates:
            raise ValueError("filter needs at least one predicate")
        return self._filter("filter", predicates)

    def _filter(self, verb: str, predicates: tuple) -> LazyFrame:
        """`filter(*predicates)`, its messages naming `verb`."""
        scope, windows = self._rows_scope(verb, ())
        nodes = []
        for p in predicates:
            if not isinstance(p, Expr):
                raise TypeError(f"{verb} takes komira.pl expressions, not {type(p).__name__}")
            nodes.append(scope.predicate(p._lower(scope), verb))
        predicate = and_all(tuple(nodes))
        if windows.pre or windows.wins:
            out = tuple((c, ColRef(c)) for c in self._plan.columns)
            return self._windowed(windows, lambda p: Project(_kept(p, predicate), out), out)
        return self._row_verb(filter_(self._plan, predicate))

    def drop(self, *columns: str, strict: bool = True) -> LazyFrame:
        """The frame without the named columns. With `strict=False` a name the
        frame lacks is ignored."""
        names = _names_of("drop", columns)
        if strict:
            require_columns(names, self._plan.columns)
        kept = [c for c in self._plan.columns if c not in names]
        if not kept:
            raise UnsupportedOperation("drop: a frame with no columns is not supported")
        return self._row_verb(select(self._plan, kept))

    def rename(self, mapping, *, strict: bool = True) -> LazyFrame:
        """The frame with columns renamed by `mapping`, a dict of old to new
        names or a function of the old name, applied to the names now. With
        `strict=False` an old name the frame lacks is ignored."""
        if callable(mapping) and not isinstance(mapping, dict):
            mapping = {c: mapping(c) for c in self._plan.columns}
        if not isinstance(mapping, dict):
            raise TypeError(f"rename takes a dict or a function, not {type(mapping).__name__}")
        if not strict:
            mapping = {k: v for k, v in mapping.items() if k in self._plan.columns}
        return self._row_verb(rename(self._plan, mapping))

    def drop_nulls(self, subset: str | list[str] | None = None) -> LazyFrame:
        """The rows with no null in the subset of columns, every column when
        it is None (the FILTER of `drop_nulls_predicate`). A NaN is not null."""
        names = None if subset is None else _names_of("drop_nulls", (subset,))
        return self._row_verb(drop_nulls(self._plan, names))

    def sort(
        self,
        by,
        *more_by,
        descending: bool | list[bool] = False,
        nulls_last: bool | list[bool] = False,
        maintain_order: bool = False,
        multithreaded: bool = True,
    ) -> LazyFrame:
        """The frame sorted by the columns `by` and `more_by`. Nulls come first
        unless `nulls_last` (polars' default). Ties come out in no particular
        order: `maintain_order=True` is refused, as no sort in the plan is
        stable."""
        if maintain_order:
            raise UnsupportedOperation(
                "sort: maintain_order=True keeps tied rows in input order, and no sort in "
                "the plan is stable; sort by more columns to break the ties"
            )
        columns = self._sort_columns("sort", (by,) + more_by)
        down = _per_key("sort", "descending", descending, len(columns))
        last = _per_key("sort", "nulls_last", nulls_last, len(columns))
        keys = tuple(SortKey(c, d, not n) for c, d, n in zip(columns, down, last))
        return self._with(sort(self._plan, keys), keys)

    def _sort_columns(self, verb: str, by: tuple) -> list[str]:
        flat = []
        for item in by:
            flat.extend(item if isinstance(item, (list, tuple)) else [item])
        if not flat:
            raise ValueError(f"{verb} needs at least one column")
        scope = self._scope(verb)
        out = []
        for item in flat:
            if isinstance(item, str):
                item = col(item)
            if not isinstance(item, Expr):
                raise TypeError(f"{verb} takes column names and komira.pl.col(...), not {type(item).__name__}")
            node = item._lower(scope.row()) if not item._has_agg else None
            if not isinstance(node, ColRef):
                raise UnsupportedOperation(
                    f"{verb}: sorting by the expression '{item._name}' is not supported; add it "
                    "with with_columns(...) and sort by its name"
                )
            out.append(node.name)
        return out

    def top_k(self, k: int, *, by, reverse: bool | list[bool] = False) -> LazyFrame:
        """The `k` rows with the largest values of `by`, in no particular order
        (as polars promises none). A null is never preferred over a value;
        which of several tied rows at the boundary is kept is not specified."""
        return self._top("top_k", k, by, reverse, largest=True)

    def bottom_k(self, k: int, *, by, reverse: bool | list[bool] = False) -> LazyFrame:
        """The `k` rows with the smallest values of `by`, as `top_k`."""
        return self._top("bottom_k", k, by, reverse, largest=False)

    def _top(self, verb: str, k: int, by, reverse, *, largest: bool) -> LazyFrame:
        n = _count_arg(verb, "k", k)
        columns = self._sort_columns(verb, (by,))
        flip = _per_key(verb, "reverse", reverse, len(columns))
        keys = tuple(SortKey(c, largest != r, False) for c, r in zip(columns, flip))
        return self._with(TopN(self._plan, keys, n), None)

    def group_by(self, *by, maintain_order: bool = False, **named_by) -> LazyGroupBy:
        """The groups of the frame by the columns `by`, to aggregate with
        `agg(...)` (komira/pl/_group.py). The groups come out in no order:
        `maintain_order=True` is refused."""
        if maintain_order:
            raise UnsupportedOperation(
                "group_by: maintain_order=True keeps the groups in input order, and a plan has "
                "no row order; sort the result instead"
            )
        if named_by:
            raise UnsupportedOperation(
                "group_by: a named key expression is not supported; add it with "
                "with_columns(...) and group by its name"
            )
        return LazyGroupBy(self, group_keys(self, "group_by", by))

    def group_by_dynamic(
        self,
        index_column,
        *,
        every: str,
        period: str | None = None,
        offset: str | None = None,
        include_boundaries: bool = False,
        closed: str = "left",
        label: str = "left",
        group_by=None,
        start_by: str = "window",
    ) -> LazyGroupBy:
        """The groups of the rows by the day (`every="1d"`), the week from
        Monday (`"1w"`) or the month (`"1mo"`) of the Date or Datetime column
        `index_column`, to aggregate with `agg(...)`: the window's start,
        `col(index_column).dt.truncate(every)`, is the key, under the column's
        name, after the `group_by` keys. A row whose index is null is in no
        window; a window with no rows has no row; the windows come out in no
        order (komira/pl/_dt.py). Only polars' default windows are built: one
        `every` long, closed and labelled on the left, starting at a window
        boundary."""
        verb = "group_by_dynamic"
        unit = truncate_unit(verb, every)
        for name, value, default in (
            ("closed", closed, "left"),
            ("label", label, "left"),
            ("start_by", start_by, "window"),
            ("include_boundaries", include_boundaries, False),
        ):
            if value != default or type(value) is not type(default):
                raise UnsupportedOperation(
                    f"{verb}: {name}={value!r} is not supported; the windows built are polars' default, "
                    f"{name}={default!r}"
                )
        if (period is not None and period != every) or offset is not None:
            raise UnsupportedOperation(
                f"{verb}: period and offset move the windows off whole days, weeks and months, which is "
                "not supported; leave them at their default"
            )
        if not isinstance(index_column, (str, Expr)):
            raise TypeError(
                f"{verb}: index_column is a column name or komira.pl.col(...), not {type(index_column).__name__}"
            )
        (index,) = group_keys(self, verb, (index_column,))
        keys = group_keys(self, verb, (group_by,)) if group_by is not None else ()
        if index in keys:
            raise ValueError(f"{verb}: the column '{index}' is both the index and a group_by key")
        frame = self.filter(col(index).is_not_null())
        scope = frame._scope(verb)
        from ._dt import truncated

        node = truncated(verb, ColRef(index), scope, unit)
        arrow = scope.arrow_type(ColRef(index))
        if arrow == "date32":
            return LazyGroupBy(frame._with(with_columns(frame._plan, ((index, node),)), None), keys + (index,))
        # The engine groups by no timestamp key: the window is grouped as its
        # count of ticks and cast back to the Datetime above the aggregate.
        ticks = frame._with(with_columns(frame._plan, ((index, Cast(node, "int64")),)), None)
        return LazyGroupBy(ticks, keys + (index,), ((index, arrow),))

    def join(
        self,
        other: LazyFrame,
        on=None,
        how: str = "inner",
        *,
        left_on=None,
        right_on=None,
        suffix: str = "_right",
        validate: str = "m:m",
        nulls_equal: bool = False,
        coalesce: bool | None = None,
        maintain_order: str | None = None,
        allow_parallel: bool = True,
        force_parallel: bool = False,
    ) -> LazyFrame:
        """This frame joined with `other`, a frame of the same session, on
        the key columns `on` (or `left_on` and `right_on`), with polars'
        output columns (komira/pl/_join.py). The frame is unordered.
        `allow_parallel` and `force_parallel` have no effect."""
        return _join.join(
            self, other, on, how, left_on, right_on, suffix, validate, nulls_equal, coalesce, maintain_order
        )

    def join_where(self, other: LazyFrame, *predicates: Expr, suffix: str = "_right") -> LazyFrame:
        """This frame joined with `other`, a frame of the same session, on
        conditions that need not be equalities: every row of this frame with
        every row of `other` for which each predicate is true (a null is not
        true), as polars' inner `join_where`. The columns are this frame's,
        then `other`'s, a name this frame has named with `suffix`, as the
        predicates name it (`col("id_right")`). It is the cross join of the
        two frames filtered by the predicates (komira/pl/_join.py), so it
        compares every pair of rows. The frame is unordered."""
        return _join.join_where(self, other, predicates, suffix)

    def unique(self, subset=None, *, keep: str = "any", maintain_order: bool = False) -> LazyFrame:
        """The frame with one row for each distinct value of the columns
        `subset` (every column when None). `keep="any"` keeps any one of the
        rows of a value (a DISTINCT over every column, else the row numbered 1
        by a window per value); `keep="none"` keeps the rows whose value no
        other row has. `keep="first"` and `"last"`, and `maintain_order=True`,
        need row order and are refused (rules section 7). The frame is
        unordered."""
        if maintain_order:
            raise UnsupportedOperation(
                "unique: maintain_order=True keeps rows in input order, and a plan has no row "
                "order; sort the result instead"
            )
        if keep not in ("any", "first", "last", "none"):
            raise ValueError(f"unique: keep must be 'any', 'first', 'last' or 'none', not {keep!r}")
        if keep in ("first", "last"):
            raise UnsupportedOperation(
                f"unique: keep={keep!r} picks a row by row order, which a plan does not have; "
                "use keep='any'"
            )
        names = self._plan.columns if subset is None else group_keys(self, "unique", (subset,))
        base = self._plan.child if isinstance(self._plan, Sort) else self._plan
        if keep == "any" and set(names) == set(base.columns):
            return self._with(distinct(base), None)
        windows = Windows(self._wire_fields(), None, "unique")
        if keep == "any":
            win = WindowExpr("row_number", None, 0, tuple(names), (SortKey(names[0]),))
        else:
            win = WindowExpr("count", windows.column(Lit(1)), 0, tuple(names))
        ref = windows.window(win)
        kept = filter_(_window.windowed(base, windows), Compare("eq", ref, Lit(1)))
        return self._with(Project(kept, tuple((c, ColRef(c)) for c in base.columns)), None)

    def explode(
        self, columns, *more_columns, empty_as_null: bool = _OMITTED, keep_nulls: bool = True
    ) -> LazyFrame:
        """The frame with the list column `columns` (a name) replaced by one
        row per element, the other columns repeated, as polars 1.44.2's
        `LazyFrame.explode`: an empty list gives one row holding NULL when
        `empty_as_null` is true and no row when it is false; a NULL list
        likewise with `keep_nulls`. Omitted, `empty_as_null` is true and
        raises polars' own DeprecationWarning that polars 2.0 makes it false.
        One column only; a column that is not a list is refused. The frame
        keeps its row order unless it is sorted by the exploded column."""
        if more_columns or not isinstance(columns, str):
            raise UnsupportedOperation(
                "explode: only one column, given by its name, is supported; "
                "explode the columns one after another"
            )
        if empty_as_null is _OMITTED:
            warnings.warn(_EMPTY_AS_NULL_DEFAULT, DeprecationWarning, stacklevel=2)
            empty_as_null = True
        for name, flag in (("empty_as_null", empty_as_null), ("keep_nulls", keep_nulls)):
            if not isinstance(flag, bool):
                raise TypeError(f"explode: {name} must be a bool, not {type(flag).__name__}")
        require_columns((columns,), self._plan.columns)
        plan = unnest(self._plan, columns, empty_as_null, keep_nulls)
        order = self._order
        if order is not None and any(k.column == columns for k in order):
            order = None
        elif order is not None:
            plan = Sort(plan, order)
        out = self._with(plan, order)
        out._wire_fields()
        return out

    def unnest(self, columns: str | list[str], *more_columns: str) -> LazyFrame:
        """The frame with each named struct column replaced, in its place, by
        its fields, each a column named by the field (a null struct gives a
        null in each). A name that is not a struct column is refused, and so
        is a field named like another column of the result."""
        names = _names_of("unnest", (columns, *more_columns))
        require_columns(names, self._plan.columns)
        fields = {f.name: f for f in self._wire_fields()}
        items = []
        for c in self._plan.columns:
            if c in names:
                for name in struct_fields("unnest", fields[c]):
                    items.append((name, StructField(ColRef(c), name)))
            else:
                items.append((c, ColRef(c)))
        seen = set()
        for name, _ in items:
            if name in seen:
                raise UnsupportedOperation(
                    f"unnest: the column '{name}' would appear twice; rename the column or the "
                    "struct's field first"
                )
            seen.add(name)
        return self._row_verb(_project(self._plan, tuple(items)))

    def unpivot(
        self,
        on: str | list[str] | tuple[str, ...] | None = None,
        *,
        index: str | list[str] | tuple[str, ...] | None = None,
        variable_name: str | None = None,
        value_name: str | None = None,
    ) -> LazyFrame:
        """The frame from wide to long, as polars' `unpivot`: the `index`
        columns, then `variable_name` ("variable" when None) holding a column
        of `on`'s name, then `value_name` ("value" when None) holding its
        value, the rows of each column of `on` (every column not in `index`
        when None), nulls kept. The columns of `on` are of one type (polars
        would cast them to a supertype). The plan is a union of one projection
        per column of `on`, in its order (komira/_unpivot.py); the frame is
        unordered, as polars leaves the row order unspecified.

        Columns are named by str; a selector or an expression is a
        `TypeError`. Refused by name: a column named twice, or in both `on`
        and `index`, an `on` of no column (polars gives no rows and a value
        column of type Null), and an output name used twice (`ValueError`)."""
        ids = _names_of("unpivot", (index,)) if index is not None else []
        named = None if on is None else _names_of("unpivot", (on,))
        for label, names in (("index", ids), ("on", named or [])):
            require_columns(names, self._plan.columns)
            twice = sorted({n for n in names if names.count(n) > 1})
            if twice:
                raise UnsupportedOperation(
                    f"unpivot: {label} names the column '{twice[0]}' twice; name each column once"
                )
        both = [n for n in named or [] if n in ids]
        if both:
            raise UnsupportedOperation(
                f"unpivot: the column '{both[0]}' is in both on and index; a column is either "
                "unpivoted or kept beside the values"
            )
        values = [c for c in self._plan.columns if c not in ids] if named is None else named
        if not values:
            raise UnsupportedOperation(
                "unpivot: on names no column, and polars would give no rows and a value column of "
                "type Null, which a komira.pl frame cannot hold; name at least one column"
            )
        variable = _out_name("variable_name", variable_name, "variable")
        value = _out_name("value_name", value_name, "value")
        out = ids + [variable, value]
        for name in out:
            if out.count(name) > 1:
                raise ValueError(
                    f"unpivot: the output name '{name}' is given to more than one column; "
                    "pick another variable_name or value_name"
                )
        from komira._unpivot import unpivot_plan

        from ._schema import arrow_type

        plan = unpivot_plan(
            self._plan,
            self._wire_fields(),
            ids,
            values,
            variable,
            value,
            verb="unpivot",
            type_text=lambda f: str(arrow_type(f)),
        )
        return self._with(plan, None)

    def pivot(
        self,
        on: str | list[str],
        on_columns: list | tuple,
        *,
        index: str | list[str] | None = None,
        values: str | list[str] | None = None,
        aggregate_function: str | None = None,
        maintain_order: bool = False,
        separator: str = "_",
        column_naming: str = "auto",
    ) -> LazyFrame:
        """The frame from long to wide, a column per value of `on_columns`: runs nothing (komira/pl/_pivot.py)."""
        rest = (aggregate_function, maintain_order, separator, column_naming)
        return _pivot.pivot_frame(self, on, on_columns, index, values, *rest)

    def head(self, n: int = 5) -> LazyFrame:
        """The first `n` rows of an ordered frame; of an unordered one, some
        `n` rows (rules section 7)."""
        return self._with(Limit(self._plan, _count_arg("head", "n", n)), self._order)

    def limit(self, n: int = 5) -> LazyFrame:
        """The same as `head`."""
        return self._with(Limit(self._plan, _count_arg("limit", "n", n)), self._order)

    def slice(self, offset: int, length: int | None = None) -> LazyFrame:
        """`length` rows from row `offset` of an ordered frame. An offset other
        than 0 needs an ordered frame; a negative one, and an offset with no
        length, are not supported."""
        start = _count_arg("slice", "offset", offset)
        if length is None:
            raise UnsupportedOperation("slice: give a length; slice(offset) with no length is not supported")
        n = _count_arg("slice", "length", length)
        if start == 0:
            return self.head(n)
        self._need_order("slice with an offset")
        return self._with(Limit(self._plan, n, start), self._order)

    def tail(self, n: int = 5) -> LazyFrame:
        """The last `n` rows of an ordered frame, in its order."""
        count = _count_arg("tail", "n", n)
        keys = self._need_order("tail")
        flipped = tuple(SortKey(k.column, not k.descending, not k.nulls_first) for k in keys)
        base = self._plan.child if isinstance(self._plan, Sort) else self._plan
        return self._with(Sort(TopN(base, flipped, count), keys), keys)

    def _need_order(self, what: str) -> tuple[SortKey, ...]:
        if self._order is None:
            raise UnsupportedOperation(
                f"{what} needs an ordered frame, and a plan promises no row order "
                "unless it is sorted; sort(...) the frame first"
            )
        return self._order

    # ---- terminals ----------------------------------------------------------------

    def _encode(self) -> bytes:
        return _encoder().encode_plan(self._plan, self._sources).SerializeToString()

    def collect(self, *, progress: Callable[[int, int], object] | None = None) -> Result:
        """Runs the plan on the frame's session and returns its answer, a
        `Result` read once (`to_arrow`, `to_polars`, ...). Each call runs the
        plan again. A plan the engine cannot run raises `KomiraError` (or
        `UnsupportedOperation`) with the engine's code and step.

        Ctrl-C while the plan runs cancels it, and `progress`, when given, is
        called as `progress(done, total)` with the plan segments, as
        `DataFrame.materialize` and `Session.sql` do (libkomira ABI 1.12)."""
        return self._session._plan_stream(self._encode(), progress)

    def _komira_rows(self) -> Result:
        """The frame's rows, run now: what `Session.register` registers."""
        return self.collect()

    def explain(self) -> str:
        """The engine's text of the plan, which is not run."""
        return self._session._plan_render(self._encode())

    # Each sink runs the plan once on the frame's session and writes its rows
    # to the local file `path` through the plan entry, with a write target in
    # the envelope (komira/_write.py): the file `COPY (<the frame's query>)
    # TO path` writes with the same format and codec, in the frame's order
    # when it is ordered. The format follows the verb and the codec the
    # `compression` argument, never the file's extension. The
    # file is written all or nothing: an existing file is replaced, or left as
    # it was when the write is refused. Each returns None. Arguments are
    # checked before the library is called (komira/pl/_sink.py).

    def sink_csv(
        self,
        path: str | os.PathLike[str],
        *,
        include_bom: bool = False,
        compression: str = "uncompressed",
        compression_level: int | None = None,
        include_header: bool = True,
        separator: str = ",",
        line_terminator: str = "\n",
        quote_char: str = '"',
        null_value: str | None = None,
        maintain_order: bool = True,
        mkdir: bool = False,
        lazy: bool = False,
    ) -> None:
        """Writes the frame's rows to the CSV file `path`: a header line of the
        column names, then a line per row, cells between commas, NULL as an
        empty cell, a string quoted only when it needs it. `compression` is
        "uncompressed", "gzip" or "zstd". A value of another keyword than
        polars' default (`null_value` also as "") is refused with
        `UnsupportedOperation` naming it; `maintain_order` is taken either way."""
        dest = _sink.destination("sink_csv", path)
        _sink.csv_options(include_header, separator, line_terminator, quote_char, null_value, include_bom)
        _sink.write_options("sink_csv", compression_level, maintain_order, mkdir, lazy)
        codec = _sink.text_codec("sink_csv", compression)
        _write.write(self._session, self._plan, self._sources, dest, "csv", codec)

    def sink_parquet(
        self,
        path: str | os.PathLike[str] | _sink.PartitionBy,
        *,
        compression: str = "zstd",
        compression_level: int | None = None,
        maintain_order: bool = True,
        mkdir: bool = False,
        lazy: bool = False,
    ) -> None:
        """Writes the frame's rows to the Parquet file `path`, with the frame's
        column names and types. `compression` is "zstd" (polars' default),
        "snappy", "gzip", "lz4" or "uncompressed". The other keywords are as
        for `sink_csv`.

        A `komira.pl.PartitionBy(base_path, key=..., include_key=False)` as
        `path` writes `base_path` as a Hive-partitioned directory instead, the
        tree SQL `COPY ... (PARTITION_BY (...))` writes: one `column=value`
        level per name of `key`, in order, one `data_0.parquet` in each
        directory, the partition columns kept out of the files. `base_path`
        must not exist or be an empty directory. `key` is checked as the
        pandas-shaped frame's `to_parquet(partition_cols=...)` checks its
        columns."""
        path, by = _sink.partitioned(path, self._plan.columns)
        dest = _sink.destination("sink_parquet", path)
        _sink.write_options("sink_parquet", compression_level, maintain_order, mkdir, lazy)
        codec = _sink.parquet_codec(compression)
        _write.write(self._session, self._plan, self._sources, dest, "parquet", codec, by)

    def sink_ndjson(
        self,
        path: str | os.PathLike[str],
        *,
        compression: str = "uncompressed",
        compression_level: int | None = None,
        maintain_order: bool = True,
        mkdir: bool = False,
        lazy: bool = False,
    ) -> None:
        """Writes the frame's rows to the newline-delimited JSON file `path`,
        one object per row. `compression` and the other keywords are as for
        `sink_csv`."""
        dest = _sink.destination("sink_ndjson", path)
        _sink.write_options("sink_ndjson", compression_level, maintain_order, mkdir, lazy)
        codec = _sink.text_codec("sink_ndjson", compression)
        _write.write(self._session, self._plan, self._sources, dest, "jsonl", codec)


def _carried(order: tuple[SortKey, ...], plan, below) -> tuple[SortKey, ...] | None:
    """The sort keys of `order` as the columns of `plan`, a filter or a
    projection over `below`, or None when a key does not reach its output
    unchanged."""
    if isinstance(plan, Filter):
        return order
    if not isinstance(plan, Project) or plan.child != below:
        return None
    out = []
    for key in order:
        name = next((n for n, node in plan.items if node == ColRef(key.column)), None)
        if name is None:
            return None
        out.append(SortKey(name, key.descending, key.nulls_first))
    return tuple(out)


def _project(plan, items: tuple) -> object:
    """A PROJECT of `items` over `plan`; under a root sort whose keys it keeps
    by name, below the sort; no node when the items are the plan's columns."""
    if isinstance(plan, Sort) and all((k.column, ColRef(k.column)) in items for k in plan.keys):
        return Sort(_project(plan.child, items), plan.keys)
    if items == tuple((c, ColRef(c)) for c in plan.columns):
        return plan
    return Project(plan, items)


def _column_literal(node):
    """An int literal that is a column of its own is an Int32, as polars
    types `lit(1)`; any other node is itself."""
    v = node.value if isinstance(node, Lit) else None
    if isinstance(v, int) and not isinstance(v, bool) and -(2**31) <= v < 2**31:
        return Cast(node, "int32")
    return node


def _reads_columns(node) -> bool:
    from komira._ops import column_refs

    return len(column_refs(node)) > 0


def _unique_names(verb: str, items: list[Expr]) -> list[str]:
    names = [e._name for e in items]
    seen = set()
    for name in names:
        if name in seen:
            raise ValueError(
                f"{verb}: the output name '{name}' is produced by more than one expression; "
                "give each a name of its own with .alias(...)"
            )
        seen.add(name)
    return names


def _names_of(verb: str, values: tuple) -> list[str]:
    out = []
    for item in values:
        for name in item if isinstance(item, (list, tuple)) else [item]:
            if not isinstance(name, str):
                raise TypeError(f"{verb} takes column names, not {type(name).__name__}")
            out.append(name)
    return out


def _out_name(what: str, value: object, default: str) -> str:
    if value is None:
        return default
    if not isinstance(value, str):
        raise TypeError(f"unpivot: {what} must be a str, not {type(value).__name__}")
    return value


def _per_key(verb: str, what: str, value, count: int) -> list[bool]:
    if isinstance(value, bool):
        return [value] * count
    if isinstance(value, (list, tuple)) and all(isinstance(v, bool) for v in value):
        if len(value) != count:
            raise ValueError(
                f"{verb}: {what} has {len(value)} values for {count} sort columns"
            )
        return list(value)
    raise TypeError(f"{verb}: {what} must be a bool or a list of bools")


def _count_arg(verb: str, what: str, value: object) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        raise TypeError(f"{verb}: {what} must be an int, not {type(value).__name__}")
    if value < 0:
        raise UnsupportedOperation(
            f"{verb}: a negative {what} counts from the end of the frame, which is not supported"
        )
    return value


# ---- readers -------------------------------------------------------------------


def _session_of(session: object) -> Session:
    if session is None:
        return default_session()
    if not isinstance(session, Session):
        raise TypeError(f"session must be a komira.Session, not {type(session).__name__}")
    return session


def _path_of(verb: str, source: object) -> str:
    if isinstance(source, (list, tuple)):
        raise UnsupportedOperation(f"{verb}: a list of files is not supported yet; read one file")
    return _local_path(source)


def _scan_frame(session: Session, path: str, fmt: str, source, schema) -> LazyFrame:
    from komira._plan._wire import arrow_name

    fields = [(f.name, arrow_name(f.arrow_type_id)) for f in schema.fields]
    return LazyFrame(session, scan(path, fmt, fields), {path: source}, None)


def _hive_mode(hive_partitioning: object, directory: bool) -> int:
    """The `KOMIRA_HIVE_*` mode of polars' `hive_partitioning`: None is on
    for a directory and off otherwise, True is on (files whose keys differ
    are refused), False is off."""
    if hive_partitioning is None:
        return _HIVE_AUTO if directory else _HIVE_OFF
    if not isinstance(hive_partitioning, bool):
        raise TypeError(f"hive_partitioning must be a bool or None, not {type(hive_partitioning).__name__}")
    return _HIVE_ON if hive_partitioning else _HIVE_OFF


def scan_parquet(
    source: str | os.PathLike[str] | _FileSource,
    *,
    hive_partitioning: bool | None = None,
    session: Session | None = None,
) -> LazyFrame:
    """A frame of the Parquet files `source`: a `komira.files` source (below),
    or local files: one file, a glob (`*`,
    `?`, `[...]`, `{a,b}`, `**`), whose matches are read as one frame in
    byte-wise sorted order, or a directory, whose `.parquet` files below it
    are (names starting with `.` skipped). The schema is read now: a missing
    or unreadable file, a glob that matches nothing (`PARQUET_GLOB_NO_MATCH`,
    naming it) and files whose schemas differ raise here.

    `hive_partitioning`, as in polars: the `key=value` folders of the files'
    paths are columns after the files' own. None, the default, reads them
    for a directory when every file has the same keys, and not for a glob or
    a file; True reads them (files whose keys differ are refused,
    `HIVE_PARTITION_LAYOUT_MISMATCH`); False does not. The frame runs on
    `session`, the process's default session when None.

    A `komira.files` source, local or of an object store (`s3://`, `az://`,
    `gs://`), is bound on the session under a new name, `#frame-source-<n>`:
    the source's credential is sealed on the session as the session's value of
    its name (a later seal of the name replaces it, for every frame read with
    it), the library reads the footers now and lists a glob, and the frame
    scans what the name is bound to. For an object store the plan holds the
    name, the object keys and the schema, and no credential, endpoint or
    bucket, and the objects are read through the session's store with the
    sealed value when the frame runs; for a local path it holds the files'
    paths, as for a path read. The library
    reads the Hive columns of a source's files as it binds them, so a source
    takes `hive_partitioning=None` only (anything else raises
    `UnsupportedOperation`). A source the library refuses raises its named
    error, as `Session.add_sql_binding`'s do. A library older than ABI 1.15
    raises `KomiraError` naming `komira_bound_source`, before anything is
    sealed. A string URL is refused (`STORAGE_URL_REFUSED`): pass
    `komira.files(url, ...)`."""
    s = _session_of(session)
    if isinstance(source, _FileSource):
        if hive_partitioning is not None:
            raise UnsupportedOperation(
                f"scan_parquet(hive_partitioning={hive_partitioning!r}) with a komira.files source: the library "
                "reads the Hive columns of a source's files as it binds them; leave hive_partitioning=None"
            )
        name, wire = s._bind_frame_source(source)
        src = _encoder().parquet_files_source(wire)
        return _scan_frame(s, name, "parquet", src, _encoder().scan_schema(src))
    path = _path_of("scan_parquet", source)
    directory = os.path.isdir(path)
    mode = _hive_mode(hive_partitioning, directory)
    plan = _encoder()
    if mode == _HIVE_OFF and not _names_many_files(path):
        src = plan.parquet_source(path, s._parquet_schema(path))
    else:
        src = plan.parquet_files_source(s._parquet_source(path, mode))
    return _scan_frame(s, path, "parquet", src, plan.scan_schema(src))


def scan_ndjson(source: str | os.PathLike[str] | _FileSource, *, session: Session | None = None) -> LazyFrame:
    """A frame of the local newline-delimited JSON file `source`, with the
    column types the engine infers now. A `komira.files` source of a local
    path is read as that path; one of an object store raises
    `UnsupportedOperation` (code `BIND_SOURCE_UNSUPPORTED`) before any library
    call: the engine does not read JSON objects from an object store yet. A
    source of any other URL, `https://` among them, raises
    `UnsupportedOperation` (code `STORAGE_URL_REFUSED`). It runs on `session`, the process's default session when None."""
    if isinstance(source, _FileSource):
        source = _local_files_path("scan_ndjson", "JSON", source)
    s = _session_of(session)
    path = _path_of("scan_ndjson", source)
    src = _encoder().binding_source(s._json_binding(path))
    if _encoder().json_binding_is_array(src.binding):
        name = os.path.basename(os.fspath(source)) or os.fspath(source)
        raise UnsupportedOperation(
            f"scan_ndjson reads one JSON object per line, and '{name}' is one JSON array of "
            "records: read it with komira.read_json(path, lines=False)"
        )
    return _scan_frame(s, path, "ndjson", src, src.binding.schema)


def scan_ipc(source: str | os.PathLike[str], *, session: Session | None = None) -> LazyFrame:
    """A frame of the local Arrow IPC file (Feather v2, the File format that
    starts and ends with ARROW1) `source`, with the column types its footer
    states, timestamp unit and timezone included. A missing file, an Arrow IPC
    stream, a Parquet file or a column komira does not read raises here with
    the engine's message. It runs on `session`, the process's default session
    when None."""
    s = _session_of(session)
    path = _path_of("scan_ipc", source)
    src = _encoder().binding_source(s._arrow_binding(path))
    return _scan_frame(s, path, "arrow", src, src.binding.schema)


def scan_csv(
    source: str | os.PathLike[str] | _FileSource,
    *,
    separator: str = ",",
    has_header: bool = True,
    session: Session | None = None,
) -> LazyFrame:
    """A frame of the local CSV file `source`, with the column types the
    engine infers now; `separator` is one ASCII character. A `komira.files`
    source of a local path is read as that path; one of an object store
    raises `UnsupportedOperation` (code `BIND_SOURCE_UNSUPPORTED`) before any
    library call: the engine does not read CSV objects from an object store
    yet. A source of any other URL, `https://` among them, raises
    `UnsupportedOperation` (code `STORAGE_URL_REFUSED`). It runs on `session`, the process's default session when None."""
    if isinstance(source, _FileSource):
        source = _local_files_path("scan_csv", "CSV", source)
    s = _session_of(session)
    path = _path_of("scan_csv", source)
    src = _encoder().binding_source(s._csv_binding(path, delimiter=separator, header=has_header))
    return _scan_frame(s, path, "csv", src, src.binding.schema)


def concat(items, *, how: str = "vertical", rechunk: bool = False, parallel: bool = True) -> LazyFrame:
    """The rows of every frame, one frame after another (a UNION ALL). With
    `how="vertical"`, the one supported, every frame has the same column
    names in the same order and the same types, which is checked here. The
    frames run on one session. The concat of several frames is unordered;
    of one frame, it is that frame."""
    if how != "vertical":
        raise UnsupportedOperation(f"concat: how={how!r} is not supported; only how='vertical' is")
    frames = list(items)
    if not frames:
        raise ValueError("concat needs at least one frame")
    for f in frames:
        if not isinstance(f, LazyFrame):
            raise TypeError(f"concat takes komira.pl LazyFrames, not {type(f).__name__}")
    first = frames[0]
    if len(frames) == 1:
        return first
    sources = dict(first._sources)
    for i, f in enumerate(frames[1:], start=1):
        if f._session is not first._session:
            raise UnsupportedOperation(
                f"concat: frame {i} runs on another session than frame 0; frames of two "
                "sessions never meet"
            )
        if f._plan.columns != first._plan.columns:
            raise UnsupportedOperation(
                f"concat: frame {i} has the columns ({', '.join(f._plan.columns)}) and frame 0 "
                f"has ({', '.join(first._plan.columns)}); how='vertical' needs the same names "
                "in the same order"
            )
        theirs = f.schema
        for name, t in first.schema.items():
            if theirs[name] != t:
                raise UnsupportedOperation(
                    f"concat: the column '{name}' is of type {theirs[name]} in frame {i} and "
                    f"{t} in frame 0; cast it to one type first"
                )
        for path, src in f._sources.items():
            if sources.setdefault(path, src) != src:
                raise UnsupportedOperation(
                    f"concat: two frames read {path!r} in two ways (other reader options, or files that "
                    "changed between the reads): read it once, and take both frames from that one"
                )
    from komira._ops import concat as union

    return LazyFrame(first._session, union([f._plan for f in frames]), sources, None)
