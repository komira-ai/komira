"""The pandas-shaped `DataFrame` and its readers (docs/design/dataframe_surface.md).

A frame is a plan: a tree of the private node classes (komira/_ops), the
sources its scans read, and the session it runs on. Every verb returns a new
frame with a larger plan and runs nothing; a query runs only at the terminal
`materialize()`, which encodes the plan as a `komira.plan.v1.WirePlanEnvelope`
(komira/_plan) and runs it through the session's plan door,
`komira_plan_stream_run` under a run handle (`komira_plan_stream` on a library
older than ABI 1.12). No SQL text is written or read anywhere on this path.

- Readers (`read_parquet`, `read_csv`, `read_json`, `read_feather`) read the file's schema now,
  through libkomira (for `read_parquet` of a glob or a directory, the files it
  names, resolved by the engine), and build a scan that names the files
  itself; no table name is registered. They take the session as a keyword and use the process's
  default session without one.
- The verbs are `df["x"]` (a `Series`), `df[["a", "b"]]` (a projection),
  `df[cond]` (a filter), `assign` and `df["x"] = ...` (computed columns),
  `sort_values`, `head` and `tail`. Each derives the output schema now, as the engine
  will, so `columns`, `dtypes`, `repr` and the notebook display
  (`_repr_html_`, the names and types) run nothing, and an unknown column is
  a `KeyError` at the verb that names it.
- `groupby` gives a `GroupBy`, and `agg`, `sum`, `mean`, `median`,
  `quantile`, `std`, `var`, `min`, `max`, `count` and `nunique` reduce the
  whole frame to one row; each builds one aggregate node (komira/_groupby.py).
  `drop_duplicates` builds a distinct over every column, and over a `subset`
  of them, as `duplicated` does, a window per value (komira/_windows.py).
  `resample(rule, on=column)` gives a `GroupBy` by the day, week or month of
  a date column (komira/_resample.py).
- `merge` joins two frames with one join node, and `df[df["k"].isin(o["k"])]`
  (`~` for its negation) is a semi (anti) join (komira/_merge.py).
- A Series may read windows (`cumsum`, `rank`, `rolling`, a group's
  `transform`, komira/_windows.py): `assign`, `df["x"] = ...` and `df[cond]`
  compute them in a projection of their own first.
- `fillna`, `dropna`, `isna`, `notna`, `rename`, `add_prefix`, `add_suffix`
  and `astype` each build one projection or filter. A value is missing when it
  is NULL, or NaN in a float column (komira/_missing.py): `fillna` replaces it
  with a literal of the column's type, `dropna` filters on it, and `isna` and
  `notna` (aliases `isnull` and `notnull`) mark it in a frame of booleans of
  the same columns. `replace` puts a value of the column's type, or a NULL,
  where a listed value is, one CASE per changed column (komira/_replace.py).
  `astype` casts through
  komira/_cast.py. `tail` takes the last rows of a sorted frame as a TOPN by
  the reversed keys, sorted back. `komira.concat` is a union of frames of one
  schema, checked in komira/_verbs.py before it is built. `melt` (and
  `komira.melt`) is a union of one projection per value column
  (komira/_unpivot.py), its arguments checked in komira/_verbs.py.
- Row order (section 7): a sort makes a frame ordered. A verb whose rows are
  rows of the frame (a filter, a projection, a limit) keeps the order unless
  it drops, renames or replaces the column of a sort key (`_ordered` asks
  each verb that builds a filter or a projection): the builder places filters
  and projections under the sort and a limit above it, and a sort above a
  limit when a verb comes after one, and `tail` of a sorted frame is
  sorted. A verb that drops, renames or replaces
  a sort key's column, or whose rows are not the frame's rows one for one (a
  reduction, a distinct, a union, a join), gives an unordered frame, except
  that `groupby(sort=True)` and `merge(sort=True)` sort by their keys; a semi
  or anti join keeps the order, as a filter does.
- The write terminals `to_parquet`, `to_csv` and `to_json(orient="records",
  lines=True)` run the plan once and write its rows to a file through the same
  plan door, with a write target in the envelope (komira/_write.py); they
  return None. The format follows the verb, not the file's extension.
- `to_sql` is not defined here: komira/_db.py defines it and attaches it to
  the class, because it parses a connection string and a frame module does not
  name SQL. It writes the plan's rows to a table of a SQLite file through the
  same plan door, with a database table as the write target, and returns the
  number of rows written.
- No dunder runs a query, no attribute is a column, and a name the class does
  not define raises `AttributeError` (komira/_refusals.py).

The generated plan modules, and so protobuf, are imported when the first frame
is made, not when `komira` is imported.
"""

from __future__ import annotations

import os
from collections.abc import Callable, Iterable
from types import ModuleType
from typing import TYPE_CHECKING, Any

from . import (
    _display,
    _groupby,
    _merge,
    _ops,
    _pivot,
    _refusals,
    _replace,
    _resample,
    _series_map,
    _verbs,
    _windows,
    _write,
)
from ._errors import UnsupportedOperation
from ._groupby import GroupBy
from ._missing import present
from ._series import Series, _Membership, operand
from ._session import (
    _HIVE_AUTO,
    Result,
    Session,
    _local_files_path,
    _local_path,
    _names_many_files,
    default_session,
)
from ._sources import _FileSource
from ._windows import Windows, merged

if TYPE_CHECKING:
    from .plan.v1 import plan_pb2

__all__ = ["DataFrame", "concat", "melt", "read_csv", "read_feather", "read_json", "read_parquet"]

_TERMINAL = "run it with .materialize() and read the Result"


# The default of an argument pandas tells apart from None.
_UNSET: Any = object()


def _encoder() -> ModuleType:
    """komira._plan, imported on first use: it imports the generated plan modules."""
    from . import _plan

    return _plan


def _wire() -> ModuleType:
    from ._plan import _wire

    return _wire


def _window_field(name: str, win: _ops.WindowExpr, schema: tuple) -> plan_pb2.WireField:
    from ._plan._window import window_field

    return window_field(name, win, schema)


class DataFrame:
    """A lazy, pandas-shaped frame: a plan over files, run by `materialize()`.

    It is made by a reader (`komira.read_parquet(path)` and its siblings) and
    by the verbs of another frame, never by calling the class.
    """

    __slots__ = ("_session", "_plan", "_sources", "_fields", "_generation", "_pieces")

    def __init__(self, *args: object, **kwargs: object) -> None:
        raise TypeError("a komira DataFrame is made by a reader, such as komira.read_parquet(path)")

    @classmethod
    def _new(cls, session: Session, plan: _ops.Plan, sources: dict[str, object]) -> DataFrame:
        """The frame of `plan` over `sources` on `session`; the output schema
        is derived now, by the encoder, as the engine derives it."""
        out = object.__new__(cls)
        out._session = session
        out._plan = plan
        out._sources = sources
        out._fields = tuple(_encoder().encode_plan(plan, sources).plan.output_schema.fields)
        out._generation = 0
        # (frame, its generation, the nodes, their windows) for a frame a
        # `.str` verb of that frame made, which `frame[[...]] = ` takes back.
        out._pieces = None
        return out

    def _derive(self, plan: _ops.Plan) -> DataFrame:
        return self._new(self._session, plan, self._sources)

    # ---- schema ---------------------------------------------------------

    def _field_of(self, node: _ops.Node, windows: Windows = ()) -> plan_pb2.WireField:
        """The field the engine derives for `node` over this frame's columns
        and, by their placeholders, the columns of the windows `windows`. The
        entries are typed in order over the growing schema, so one may read
        an earlier one; an entry that is an expression node gives its own
        field."""
        schema = self._fields
        for name, entry in windows:
            if isinstance(entry, _ops.WindowExpr):
                schema = schema + (_window_field(name, entry, schema),)
            else:
                field = _wire().pb.WireField()
                field.CopyFrom(_encoder().expr_field(entry, schema))
                field.name = name
                schema = schema + (field,)
        return _encoder().expr_field(node, schema)

    @staticmethod
    def _type_name(field: plan_pb2.WireField) -> str:
        return _wire().arrow_name(field.arrow_type_id)

    @property
    def columns(self) -> list[str]:
        """The column names, in order; runs nothing."""
        return list(self._plan.columns)

    @property
    def dtypes(self) -> dict[str, str]:
        """Each column's Arrow type name (`int64`, `float64`, `string`, `bool`,
        ...), as the engine derives it; runs nothing."""
        return {f.name: self._type_name(f) for f in self._fields}

    def __repr__(self) -> str:
        listed = ", ".join(f"{name}: {dtype}" for name, dtype in self.dtypes.items())
        return f"<komira.DataFrame {listed}>"

    def _repr_html_(self) -> str:
        """IPython's HTML display of the frame: its column names, each over
        its type, and a line saying the frame has not run and
        `.materialize()` runs it (komira/_display.py). It runs nothing and
        shows no rows, since a frame is a plan."""
        return _display.frame_html(self.dtypes)

    def __contains__(self, name: object) -> bool:
        """Whether `name` is a column, as `in` asks of a pandas frame; runs nothing."""
        return name in self._plan.columns

    # ---- row order ------------------------------------------------------

    def _order(self) -> tuple[_ops.SortKey, ...] | None:
        """The sort keys of an ordered frame, None for an unordered one."""
        plan = self._plan
        if isinstance(plan, _ops.Limit):
            plan = plan.child
        if isinstance(plan, (_ops.Sort, _ops.TopN)):
            return plan.keys
        return None

    def _ordered(
        self,
        plan: _ops.Plan,
        keep: Callable[[tuple[_ops.SortKey, ...]], bool],
        sources: dict[str, object] | None = None,
    ) -> DataFrame:
        """The frame of `plan`, a verb's plan over this frame (and over
        `sources`, when the verb reads another frame too): when this frame
        is ordered, `keep(keys)` says the verb kept its order, and the plan's
        root is a limit or another node the order does not pass, the plan
        gets a sort by the same keys on top."""
        keys = self._order()
        if keys is not None and keep(keys) and not isinstance(plan, (_ops.Sort, _ops.TopN)):
            inner = plan.child if isinstance(plan, _ops.Limit) else None
            if not isinstance(inner, (_ops.Sort, _ops.TopN)):
                plan = _ops.Sort(plan, keys)
        if sources is not None:
            return self._new(self._session, plan, sources)
        return self._derive(plan)

    # ---- subscripts -----------------------------------------------------

    def __getitem__(self, key: object) -> DataFrame | Series:
        """`df["x"]` is the column `x`, `df[["a", "b"]]` the frame of those
        columns, `df[cond]` the rows where the boolean Series `cond` (or a
        function of the frame returning one) is true."""
        if callable(key) and not isinstance(key, Series):
            _series_map.refuse_udf_value(key, "df[f]")
            key = key(self)
        if isinstance(key, _Membership):
            how, column, values = key._join(self)
            return _merge.semi_join(self, how, column, values)
        if isinstance(key, Series):
            return self._filter(key)
        if isinstance(key, str):
            _ops.require_columns((key,), self._plan.columns)
            return Series._of(self, _ops.ColRef(key))
        if isinstance(key, (list, tuple)):
            return self._select(key)
        if isinstance(key, slice):
            raise UnsupportedOperation(
                "df[start:stop] selects rows by position, and a komira frame has no row positions: "
                "sort with sort_values(...) and take rows with head(n)"
            )
        if isinstance(key, int):
            raise KeyError(
                f"no column labelled {key!r}: a komira frame's column names are str; "
                "the frame's columns are: " + ", ".join(self._plan.columns)
            )
        raise TypeError(
            "a komira DataFrame is subscripted with a column name, a list of names or a boolean Series, "
            f"not a {type(key).__name__}"
        )

    def _filter(self, cond: Series) -> DataFrame:
        _, windows = cond._bound(self)
        predicate = cond._predicate()
        return self._ordered(_windows.filter_plan(self._plan, predicate, windows), lambda keys: True)

    def _select(self, names: list | tuple) -> DataFrame:
        for name in names:
            if not isinstance(name, str):
                raise TypeError(f"df[[...]] takes column names, which are str, not {type(name).__name__}")
        names = tuple(names)
        plan = _ops.select(self._plan, names)
        return self._ordered(plan, lambda keys: all(k.column in names for k in keys))

    def __setitem__(self, key: object, value: object) -> None:
        """`df["x"] = value` sets the column `x`, as `df.assign(x=value)`
        does, in this frame: its plan becomes that plan, and a Series taken
        from it before is stale from then on. `df[["a", "b"]] = pieces` sets
        the columns `a` and `b` from the frame a `.str` verb of this frame
        made (`str.split(..., expand=True)`, `str.partition()`,
        `str.extract()`), in its column order."""
        if isinstance(key, Series):
            raise UnsupportedOperation(
                "df[cond] = value sets the rows where cond holds, which needs the rows in place: "
                'write df["column"] = ... with a value that chooses per row'
            )
        if isinstance(key, (list, tuple)):
            replacement = self._set_pieces(tuple(key), value)
        elif not isinstance(key, str):
            raise TypeError(f'df[name] = value takes one column name, a str, not a {type(key).__name__}')
        else:
            replacement = self.assign(**{key: value})
        self._plan = replacement._plan
        self._fields = replacement._fields
        self._generation += 1

    def _set_pieces(self, names: tuple, value: object) -> DataFrame:
        """`df[names] = value`, where `value` is the frame of pieces a `.str`
        verb of this frame made (`str.split(..., expand=True)`,
        `str.partition()`, `str.extract()`): its columns, in order, under
        `names`."""
        for name in names:
            if not isinstance(name, str):
                raise TypeError(f"df[[...]] = value takes column names, which are str, not {type(name).__name__}")
        pieces = value._pieces if isinstance(value, DataFrame) else None
        if pieces is None or pieces[0] is not self:
            raise UnsupportedOperation(
                "df[[...]] = value takes the frame of a .str verb of this frame (str.split(..., expand=True), "
                'str.partition(), str.extract()); set any other column with df["name"] = ...'
            )
        _, generation, nodes, windows = pieces
        if generation != self._generation:
            raise UnsupportedOperation(
                'this frame of pieces was made before df["name"] = ... replaced the frame\'s columns: '
                "make it from the frame again"
            )
        if len(names) != len(nodes):
            raise ValueError("Columns must be same length as key")
        items = tuple(zip(names, nodes))
        plan = _windows.project_plan(self._plan, items, windows)
        return self._ordered(plan, lambda keys: not any(k.column in names for k in keys))

    # ---- verbs ----------------------------------------------------------

    def assign(self, **columns: object) -> DataFrame:
        """A frame with each keyword's column set: an existing name replaced
        in place, a new one appended, in keyword order. A value is a Series of
        this frame, a literal, or a function called with the frame as the
        earlier keywords left it, returning either; so a later keyword may use
        an earlier one, as in pandas. Builds one projection, and under it one
        of the windows the values read, if they read any."""
        items: dict[str, _ops.Node] = {}
        windows: Windows = ()
        for name, value in columns.items():
            _series_map.refuse_udf_value(value, f"assign({name}=...)")
            if callable(value) and not isinstance(value, Series):
                current = self
                if items:
                    current = self._derive(_windows.project_plan(self._plan, tuple(items.items()), windows))
                result = value(current)
                if isinstance(result, Series) and result._frame is self:
                    # A Series of this frame, as a plain value would be: it
                    # reads the columns as they were before this call.
                    node, read = operand(self, result, "assign()")
                else:
                    node, read = operand(current, result, "assign()")
                    if read and current is not self:
                        raise UnsupportedOperation(
                            f"assign({name}=...) is given a function that returns a window of the frame as the "
                            "earlier keywords left it: assign the window in an assign() call of its own"
                        )
                    node = _ops.substitute(node, items)
            else:
                node, read = operand(self, value, "assign()")
            items[name] = node
            windows = merged(windows, read)
        plan = _windows.project_plan(self._plan, tuple(items.items()), windows)
        return self._ordered(plan, lambda keys: not any(k.column in items for k in keys))

    def sort_values(
        self,
        by: str | list[str] | tuple[str, ...],
        *,
        axis: int | str = 0,
        ascending: bool | list[bool] | tuple[bool, ...] = True,
        inplace: bool = False,
        kind: str = "quicksort",
        na_position: str = "last",
        ignore_index: bool = False,
        key: object = None,
    ) -> DataFrame:
        """A frame sorted by the columns `by`, each ascending unless
        `ascending` says otherwise, missing values last unless `na_position`
        is "first". Rows that tie come out in any order: no sort is stable.
        `ignore_index` is accepted and does nothing, since a frame has no index."""
        if axis not in (0, "index"):
            raise UnsupportedOperation(f"sort_values(axis={axis!r}) sorts columns, and a plan sorts rows: use axis=0")
        if inplace is not False:
            raise UnsupportedOperation(
                "sort_values(inplace=True) changes the frame in place, and komira frames do not change: "
                "use the frame sort_values returns"
            )
        if kind in ("stable", "mergesort"):
            raise UnsupportedOperation(
                f"sort_values(kind={kind!r}) asks for a stable sort, and no sort in a plan is stable: "
                "add a column that breaks the ties to by="
            )
        if kind not in ("quicksort", "heapsort"):
            raise ValueError(f"sort_values kind must be 'quicksort', 'heapsort', 'mergesort' or 'stable', not {kind!r}")
        if key is not None:
            raise UnsupportedOperation(
                "sort_values(key=...) calls a Python function on the columns, which a plan cannot: "
                "assign the sort key as a column with assign(), then sort by it"
            )
        if not isinstance(ignore_index, bool):
            raise TypeError(f"sort_values ignore_index must be a bool, not {type(ignore_index).__name__}")
        names = (by,) if isinstance(by, str) else by
        if not isinstance(names, (list, tuple)) or not names:
            raise TypeError("sort_values by must be a column name or a non-empty list of names")
        for name in names:
            if not isinstance(name, str):
                raise TypeError(f"sort_values by takes column names, which are str, not {type(name).__name__}")
        flags = [ascending] * len(names) if isinstance(ascending, bool) else ascending
        if not isinstance(flags, (list, tuple)) or not all(isinstance(f, bool) for f in flags):
            raise TypeError("sort_values ascending must be a bool or a list of bools")
        if len(flags) != len(names):
            raise ValueError(f"Length of ascending ({len(flags)}) != length of by ({len(names)})")
        if na_position not in ("first", "last"):
            raise ValueError(f"invalid na_position: {na_position}")
        _ops.require_columns(names, self._plan.columns)
        keys = tuple(
            _ops.SortKey(name, descending=not up, nulls_first=na_position == "first")
            for name, up in zip(names, flags)
        )
        return self._derive(_ops.sort(self._plan, keys))

    def head(self, n: int = 5) -> DataFrame:
        """The first `n` rows of an ordered frame; of an unordered one, some
        `n` rows (a frame that was not sorted promises no row order)."""
        if isinstance(n, bool) or not isinstance(n, int):
            raise TypeError(f"head(n) takes an int, not {type(n).__name__}")
        if n < 0:
            raise UnsupportedOperation(
                f"head({n}) keeps all rows but the last {-n}, which needs the row count: "
                "sort with sort_values(...) and take the rows you want with head(k)"
            )
        plan = self._plan
        if isinstance(plan, _ops.Limit) and plan.offset == 0:
            # head of a head is one limit, so the limit stays over the sort
            # that orders the frame.
            return self._derive(_ops.limit(plan.child, min(plan.n, n)))
        return self._derive(_ops.limit(plan, n))

    def tail(self, n: int = 5) -> DataFrame:
        """The last `n` rows of a sorted frame, in the frame's order: the
        first `n` rows by the sort's keys reversed, sorted back by its keys.
        Of rows that tie at the cut, any are taken. An unsorted frame has no
        last rows, and a frame cut by `head` has the row count to find them
        by: both are refused."""
        if isinstance(n, bool) or not isinstance(n, int):
            raise TypeError(f"tail(n) takes an int, not {type(n).__name__}")
        if n < 0:
            raise UnsupportedOperation(
                f"tail({n}) keeps all rows but the first {-n}, which needs the row count: "
                "sort with sort_values(...) and take the rows you want with tail(k)"
            )
        plan = self._plan
        if isinstance(plan, (_ops.Limit, _ops.TopN)):
            raise UnsupportedOperation(
                f"tail({n}) of a frame cut by head() takes the last of the first rows, which needs the row "
                "count: take the tail before the head"
            )
        if not isinstance(plan, _ops.Sort):
            raise UnsupportedOperation(
                f"tail({n}) takes the last rows by order, and an unsorted frame has none: "
                "sort with sort_values(...) first"
            )
        reversed_keys = tuple(
            _ops.SortKey(k.column, descending=not k.descending, nulls_first=not k.nulls_first) for k in plan.keys
        )
        return self._derive(_ops.Sort(_ops.TopN(plan.child, reversed_keys, n), plan.keys))

    # ---- missing values, names and types ----------------------------------

    def fillna(
        self,
        value: object = None,
        *,
        axis: int | str | None = None,
        inplace: bool = False,
        limit: int | None = None,
        method: str | None = None,
        downcast: object = None,
    ) -> DataFrame:
        """A frame with each missing value (NULL, and NaN in a float column)
        replaced: by `value` in every column, or by `{column: value}` in those
        columns only. The value is a literal of the column's type: an int for
        an int32 or int64 column, an int or a float for a float32 or float64
        one, a bool, a str. Builds one projection; an empty dict changes
        nothing."""
        if inplace is not False:
            raise UnsupportedOperation(
                "fillna(inplace=True) changes the frame in place, and komira frames do not change: "
                "use the frame fillna returns"
            )
        if axis is not None and (isinstance(axis, bool) or axis not in (0, "index")):
            raise UnsupportedOperation(f"fillna(axis={axis!r}) fills along each row, and a plan fills columns: use axis=0")
        if limit is not None:
            raise UnsupportedOperation(
                f"fillna(limit={limit!r}) fills only the first values of a run, which needs row order: "
                "leave limit out"
            )
        if method is not None:
            raise UnsupportedOperation(
                f"fillna(method={method!r}) fills from the row before or after, which needs row order: "
                "fill with a value, as fillna(0)"
            )
        if downcast is not None:
            raise UnsupportedOperation(
                f"fillna(downcast={downcast!r}) changes the columns' types after filling: "
                "cast the columns afterwards with astype()"
            )
        if value is None:
            raise ValueError("Must specify a fill 'value' or 'method'.")
        columns = self._plan.columns
        dtypes = self.dtypes
        scalar = not isinstance(value, dict)
        if scalar:
            fills = {name: value for name in columns}
            _verbs.no_series_fill(value)
        else:
            for name, each in value.items():
                if not isinstance(name, str):
                    raise TypeError(f"fillna value names columns with str, not a {type(name).__name__}")
                _verbs.no_series_fill(each)
            _ops.require_columns(tuple(value), columns)
            fills = value
        items = tuple(
            (
                name,
                _verbs.fill_column(name, dtypes[name], fills[name], scalar),
            )
            for name in columns
            if name in fills
        )
        filled = {name for name, _ in items}
        plan = _ops.with_columns(self._plan, items)
        return self._ordered(plan, lambda keys: not any(k.column in filled for k in keys))

    def replace(
        self,
        to_replace: object = None,
        value: object = _replace.UNSET,
        *,
        inplace: bool = False,
        regex: object = False,
    ) -> DataFrame:
        """A frame with the values `to_replace` names replaced, read as
        pandas reads them (komira/_replace.py): a value or a list with a
        value, a list of the same length or `{column: value}`;
        `{column: old}` with a value or `{column: value}`; and, with no value,
        `{old: new}` or `{column: {old: new}}`. `value=None` is a NULL of the
        column's type. Matching is exact, by the column's type; a column no
        value can be in is unchanged. Builds one projection."""
        _replace.check_args("frame", inplace, regex)
        columns = self._plan.columns
        by_column, every = _replace.column_pairs(to_replace, value, columns)
        dtypes = self.dtypes
        items = []
        for name in columns:
            if name in by_column:
                node = _replace.replaced(_ops.ColRef(name), dtypes[name], by_column[name], name, every)
                if node is not None:
                    items.append((name, node))
        changed = {name for name, _ in items}
        plan = _ops.with_columns(self._plan, tuple(items))
        return self._ordered(plan, lambda keys: not any(k.column in changed for k in keys))

    def dropna(
        self,
        *,
        axis: int | str = 0,
        how: str = _UNSET,
        thresh: int = _UNSET,
        subset: str | list[str] | tuple[str, ...] | None = None,
        inplace: bool = False,
        ignore_index: bool = False,
    ) -> DataFrame:
        """The rows where every one of the `subset` columns (all columns when
        None) holds a value, `how="any"`, the default; or where at least one
        does, `how="all"`. A value is not NULL, and in a float column not NaN.
        Builds one filter. An empty subset keeps every row under
        `how="any"`, with no node, and no row under `how="all"`, as pandas
        does. `ignore_index` is accepted and does nothing, since a frame has
        no index."""
        if inplace is not False:
            raise UnsupportedOperation(
                "dropna(inplace=True) changes the frame in place, and komira frames do not change: "
                "use the frame dropna returns"
            )
        _groupby._check_bool(ignore_index, "ignore_index", "dropna")
        if isinstance(axis, bool) or axis not in (0, 1, "index", "columns"):
            raise ValueError(f"No axis named {axis} for object type DataFrame")
        if axis in (1, "columns"):
            raise UnsupportedOperation(
                f"dropna(axis={axis!r}) drops the columns that hold a missing value, and a plan's columns "
                "cannot depend on its rows: choose the columns by name with df[[...]]"
            )
        if how is not _UNSET and thresh is not _UNSET:
            raise TypeError("You cannot set both the how and thresh arguments at the same time.")
        if thresh is not _UNSET and thresh is not None:
            raise UnsupportedOperation(
                f"dropna(thresh={thresh!r}) counts the values each row holds, which this release does not build: "
                'use how="any" or how="all", or name the columns with subset='
            )
        if how is _UNSET:
            how = "any"
        if how not in ("any", "all"):
            raise ValueError(f"invalid how option: {how}")
        columns = self._plan.columns
        if subset is None:
            names = columns
        else:
            names = (subset,) if isinstance(subset, str) else subset
            if not isinstance(names, (list, tuple)):
                raise TypeError(f"dropna subset takes column names, not a {type(subset).__name__}")
            for name in names:
                if not isinstance(name, str):
                    raise TypeError(f"dropna subset takes column names, which are str, not {type(name).__name__}")
            _ops.require_columns(tuple(names), columns)
        names = tuple(dict.fromkeys(names))
        if not names:
            if how == "any":
                return self._derive(self._plan)
            # pandas keeps a row when any of no columns is present: no row.
            return self._ordered(_ops.filter_(self._plan, _ops.Lit(False)), lambda keys: True)
        dtypes = self.dtypes
        tests = tuple(present(_ops.ColRef(name), dtypes[name]) for name in names)
        predicate = _ops.and_all(tests) if how == "any" else _ops.or_all(tests)
        return self._ordered(_ops.filter_(self._plan, predicate), lambda keys: True)

    def isna(self) -> DataFrame:
        """A frame of the same columns, each True where its value is missing
        (NULL, and NaN in a float column) and False elsewhere, never NULL; so
        `df.isna().sum()` counts the missing values of each column. Builds one
        projection; every column is replaced, a sort key too, so the frame
        is unordered. `isnull` is the same method."""
        return self._marked(missing=True)

    def notna(self) -> DataFrame:
        """A frame of the same columns, each True where its value is present
        and False where it is missing: the negation of `isna`, column by
        column. `notnull` is the same method."""
        return self._marked(missing=False)

    isnull = isna
    notnull = notna

    def _marked(self, missing: bool) -> DataFrame:
        dtypes = self.dtypes
        items = []
        for name in self._plan.columns:
            test = present(_ops.ColRef(name), dtypes[name])
            items.append((name, _ops.Unary("not", test) if missing else test))
        plan = _ops.with_columns(self._plan, tuple(items))
        return self._ordered(plan, lambda keys: False)

    def rename(
        self,
        mapper: object = None,
        *,
        index: object = None,
        columns: object = None,
        axis: int | str | None = None,
        copy: bool | None = None,
        inplace: bool = False,
        level: object = None,
        errors: str = "ignore",
    ) -> DataFrame:
        """A frame with columns renamed: `columns` is a dict of old name to
        new name, or a function called with each column name; `mapper` with
        `axis=1` is the same. A name the frame lacks is skipped with
        `errors="ignore"`, pandas' default, and is a `KeyError` with
        `errors="raise"`. Two columns given one name are refused. A frame has
        no index to rename. Builds one projection, none when no name changes."""
        if inplace is not False:
            raise UnsupportedOperation(
                "rename(inplace=True) changes the frame in place, and komira frames do not change: "
                "use the frame rename returns"
            )
        if copy is not None:
            _groupby._check_bool(copy, "copy", "rename")
        if errors not in ("ignore", "raise"):
            raise ValueError(f"rename errors must be 'ignore' or 'raise', not {errors!r}")
        if level is not None:
            raise UnsupportedOperation(
                f"rename(level={level!r}) picks a level of a multi-level index, and komira frames have no "
                "index: rename columns with rename(columns={...})"
            )
        if mapper is not None and (index is not None or columns is not None):
            raise TypeError("Cannot specify both 'mapper' and any of 'index' or 'columns'")
        if index is not None:
            raise UnsupportedOperation(
                "rename(index=...) renames row labels, and komira frames have no index: "
                "rename columns with rename(columns={...})"
            )
        if mapper is not None:
            if isinstance(axis, bool) or (axis is not None and axis not in (0, 1, "index", "columns")):
                raise ValueError(f"No axis named {axis} for object type DataFrame")
            if axis not in (1, "columns"):
                where = "by default" if axis is None else f"with axis={axis!r}"
                raise UnsupportedOperation(
                    f"rename(mapper) renames row labels {where}, and komira frames have no index: "
                    "rename columns with rename(columns={...})"
                )
            columns = mapper
        if columns is None:
            raise TypeError("rename() needs the new names: pass columns={'old': 'new'}, or a function of the name")
        existing = self._plan.columns
        if isinstance(columns, dict):
            for old, new in columns.items():
                if not isinstance(old, str) or not isinstance(new, str):
                    raise TypeError("rename columns maps column names to new names, and both are str")
            if errors == "raise":
                _ops.require_columns(tuple(columns), existing)
            wanted = {old: new for old, new in columns.items() if old in existing}
        elif callable(columns):
            wanted = {}
            for old in existing:
                new = columns(old)
                if not isinstance(new, str):
                    raise TypeError(
                        f"rename columns function returned a value of type {type(new).__name__} for the column {old!r}, "
                        "and column names are str"
                    )
                wanted[old] = new
        else:
            raise TypeError(f"rename columns takes a dict or a function, not a {type(columns).__name__}")
        return self._renamed(wanted)

    def _renamed(self, wanted: dict[str, str]) -> DataFrame:
        """The frame with the columns in `wanted` (old name to new) renamed,
        one projection, none when no name changes."""
        mapping = {old: new for old, new in wanted.items() if old != new}
        if not mapping:
            return self._derive(self._plan)
        seen: set[str] = set()
        for old in self._plan.columns:
            new = mapping.get(old, old)
            if new in seen:
                raise ValueError(
                    f"rename would give two columns the name {new!r}: rename the other column too, "
                    "or pick another name"
                )
            seen.add(new)
        plan = _ops.rename(self._plan, mapping)
        return self._ordered(plan, lambda keys: all(mapping.get(k.column, k.column) == k.column for k in keys))

    def drop(
        self,
        labels: str | list[str] | tuple[str, ...] | None = None,
        *,
        axis: int | str = 0,
        index: object = None,
        columns: str | list[str] | tuple[str, ...] | None = None,
        level: object = None,
        inplace: bool = False,
        errors: str = "raise",
    ) -> DataFrame:
        """A frame without the named columns, the others kept in their order:
        `columns` is a name or a list of names, and `labels` with `axis=1` is
        the same. A name the frame lacks is a `KeyError`, pandas' default, and
        is skipped with `errors="ignore"`. A frame has no row labels to drop,
        and one with no column left is refused. Builds one projection, none
        when no column is dropped."""
        names = _verbs.drop_names(labels, axis, index, columns, level, inplace, errors)
        existing = self._plan.columns
        if errors == "raise":
            _ops.require_columns(names, existing)
        kept = [name for name in existing if name not in names]
        if not kept:
            raise UnsupportedOperation(
                "drop would leave the frame with no columns, which komira does not build: keep at least one column"
            )
        return self._select(kept)

    def add_prefix(self, prefix: str, axis: int | str | None = None) -> DataFrame:
        """A frame with `prefix` put before every column name."""
        _verbs.check_label_axis(axis, "add_prefix")
        if not isinstance(prefix, str):
            raise TypeError(f"add_prefix prefix must be a str, not {type(prefix).__name__}")
        return self._renamed({name: prefix + name for name in self._plan.columns})

    def add_suffix(self, suffix: str, axis: int | str | None = None) -> DataFrame:
        """A frame with `suffix` put after every column name."""
        _verbs.check_label_axis(axis, "add_suffix")
        if not isinstance(suffix, str):
            raise TypeError(f"add_suffix suffix must be a str, not {type(suffix).__name__}")
        return self._renamed({name: name + suffix for name in self._plan.columns})

    def astype(self, dtype: object, copy: bool | None = None, errors: str = "raise") -> DataFrame:
        """A frame with every column cast to `dtype`, or the columns of
        `{column: dtype}` cast to theirs. A dtype is named as `Series.astype`
        takes it (komira/_cast.py); a column that already has it is left as it
        is. Builds one projection. `errors="ignore"` is refused: a plan cannot
        decide before it runs which values fail to cast."""
        from . import _cast

        _cast.check_astype_args(copy, errors, "astype")
        columns = self._plan.columns
        if isinstance(dtype, dict):
            for name in dtype:
                if not isinstance(name, str):
                    raise TypeError(f"astype dtype names columns with str, not a {type(name).__name__}")
            _ops.require_columns(tuple(dtype), columns)
            targets = dtype
        else:
            targets = {name: dtype for name in columns}
        current = self.dtypes
        items = []
        for name in columns:
            if name not in targets:
                continue
            node = _cast.cast_node(_ops.ColRef(name), current[name], targets[name], "astype")
            if node is not None:
                items.append((name, node))
        cast = {name for name, _ in items}
        plan = _ops.with_columns(self._plan, tuple(items))
        return self._ordered(plan, lambda keys: not any(k.column in cast for k in keys))

    # ---- group-by and reductions (komira/_groupby.py) ---------------------

    def groupby(
        self,
        by: str | list[str] | tuple[str, ...] | None = None,
        *,
        as_index: bool = True,
        sort: bool = True,
        dropna: bool = True,
    ) -> GroupBy:
        """The groups of the rows by the key columns `by`. Its reductions give
        a frame of the keys and one column per output; `as_index` changes
        nothing, since a frame has no index to put the keys in. `sort=True`
        sorts the answer by the keys, missing keys last; `dropna=True` leaves
        out the rows with a missing key, `dropna=False` keeps their group."""
        return GroupBy._new(self, by, as_index, sort, dropna)

    def resample(
        self,
        rule: str,
        *,
        closed: str | None = None,
        label: str | None = None,
        on: str | None = None,
        level: object = None,
        origin: str = "start_day",
        offset: object = None,
    ) -> GroupBy:
        """The rows bucketed by the date or timestamp column `on` into days
        (`"D"`), weeks from Monday to Sunday labelled by their Sunday (`"W"`,
        pandas' `W-SUN`), or months labelled by their first (`"MS"`) or last
        (`"ME"`, `"M"`) day, as a `GroupBy` by the bucket, which keeps the
        column's name (komira/_resample.py). A row with no date is left out;
        a bucket with no rows has no row, and the answer has no row order."""
        return _resample.resample(
            self, rule, closed=closed, label=label, on=on, level=level, origin=origin, offset=offset
        )

    def agg(self, arg: object = None, **named: object) -> DataFrame:
        """The frame reduced to one row: by named aggregates,
        `agg(total=("v", "sum"), n=("v", "size"))`; by a dict of column to
        reduction, each output named after its column; or by one reduction's
        name, as its method."""
        return _groupby.agg_frame(self, arg, named)

    aggregate = agg

    def sum(
        self, axis: int | str = 0, skipna: bool = True, numeric_only: bool = False, min_count: int = 0
    ) -> DataFrame:
        """One row: the sum of each column, missing values skipped, 0 for a
        column with none (`min_count=0`) or missing (`min_count=1`); each
        column numeric or boolean, unless `numeric_only=True` leaves the
        others out."""
        _groupby._check_axis(axis, "sum")
        _groupby._check_skipna(skipna, "sum")
        return _groupby.reduce_frame(self, "sum", numeric_only, _groupby._sum_zero(min_count, "sum"))

    def mean(self, axis: int | str = 0, skipna: bool = True, numeric_only: bool = False) -> DataFrame:
        """One row: the mean of each column, as float64."""
        return self._reduce("mean", axis, skipna, numeric_only)

    def median(self, axis: int | str = 0, skipna: bool = True, numeric_only: bool = False) -> DataFrame:
        """One row: the median of each column, as float64."""
        return self._reduce("median", axis, skipna, numeric_only)

    def quantile(
        self,
        q: float = 0.5,
        axis: int | str = 0,
        numeric_only: bool = False,
        interpolation: str = "linear",
        method: str = "single",
    ) -> DataFrame:
        """One row: the `q` quantile of each column, as float64, by linear
        interpolation between the two nearest values (SQL's
        `quantile_cont`). `q` is one number from 0 to 1; a list of fractions,
        another interpolation and `method="table"` are refused by name."""
        q = _groupby.check_quantile(
            q,
            interpolation,
            "quantile",
            "quantile() of several fractions gives a frame indexed by them in pandas, and a komira frame "
            "has no index: ask for one fraction at a time, as quantile(0.25)",
        )
        if method != "single":
            raise UnsupportedOperation(
                f"quantile(method={method!r}) is not supported: only 'single', a quantile of each column "
                "on its own, is"
            )
        _groupby._check_axis(axis, "quantile")
        return _groupby.reduce_frame(self, "quantile", numeric_only, q=q)

    def std(
        self, axis: int | str = 0, skipna: bool = True, ddof: int = 1, numeric_only: bool = False
    ) -> DataFrame:
        """One row: the standard deviation of each column, the sample one
        (`ddof=1`) or the population one (`ddof=0`); another ddof is refused."""
        ddof = _groupby._check_ddof(ddof, "std")
        return self._reduce("std", axis, skipna, numeric_only, ddof)

    def var(
        self, axis: int | str = 0, skipna: bool = True, ddof: int = 1, numeric_only: bool = False
    ) -> DataFrame:
        """One row: the variance of each column, the sample one (`ddof=1`)
        or the population one (`ddof=0`); another ddof is refused."""
        ddof = _groupby._check_ddof(ddof, "var")
        return self._reduce("var", axis, skipna, numeric_only, ddof)

    def min(self, axis: int | str = 0, skipna: bool = True, numeric_only: bool = False) -> DataFrame:
        """One row: the least value of each column, of its type."""
        return self._reduce("min", axis, skipna, numeric_only)

    def max(self, axis: int | str = 0, skipna: bool = True, numeric_only: bool = False) -> DataFrame:
        """One row: the greatest value of each column, of its type."""
        return self._reduce("max", axis, skipna, numeric_only)

    def count(self, axis: int | str = 0, numeric_only: bool = False) -> DataFrame:
        """One row: the count of values that are not missing in each column,
        as int64."""
        _groupby._check_axis(axis, "count")
        return _groupby.reduce_frame(self, "count", numeric_only)

    def nunique(self, axis: int | str = 0, dropna: bool = True) -> DataFrame:
        """One row: the count of distinct values that are not missing in each
        column, as int64."""
        _groupby._check_axis(axis, "nunique")
        _groupby._check_dropna(dropna, "nunique")
        return _groupby.reduce_frame(self, "nunique")

    def _reduce(self, how: str, axis: object, skipna: object, numeric_only: bool, ddof: int = 1) -> DataFrame:
        _groupby._check_axis(axis, how)
        _groupby._check_skipna(skipna, how)
        return _groupby.reduce_frame(self, how, numeric_only, ddof=ddof)

    def drop_duplicates(
        self,
        subset: str | list[str] | tuple[str, ...] | None = None,
        *,
        keep: str | bool = "first",
        inplace: bool = False,
        ignore_index: bool = False,
    ) -> DataFrame:
        """The rows with duplicates removed: rows are duplicates when they are
        equal on the columns `subset` (a name or a list of names; every column
        when None), a NULL equal to a NULL. `keep="first"` and `keep="last"`
        keep one whole row of each value of `subset`; `keep=False` keeps only
        the rows whose value no other row has. A plan has no row order, so the
        row kept of a value is any one of its rows, not the first or the last
        (docs/design/dataframe_surface.md, section 7); over every column equal
        rows are the same row, so it makes no difference. `ignore_index` is
        accepted and does nothing, since a frame has no index. The answer has
        no row order."""
        if inplace is not False:
            raise UnsupportedOperation(
                "drop_duplicates(inplace=True) changes the frame in place, and komira frames do not change: "
                "use the frame drop_duplicates returns"
            )
        if not isinstance(ignore_index, bool):
            raise TypeError(f"drop_duplicates ignore_index must be a bool, not {type(ignore_index).__name__}")
        return _groupby.drop_duplicates(self, subset, keep)

    def duplicated(self, subset: str | list[str] | tuple[str, ...] | None = None, keep: str | bool = "first") -> Series:
        """A bool Series of the frame, true for a row that repeats the values
        of the columns `subset` (every column when None) of another row: for
        `keep="first"` and `keep="last"` every row of a value but one, for
        `keep=False` every row of a value that more than one row has. A plan
        has no row order, so the row left false of a value is any one of its
        rows, not the first or the last (docs/design/dataframe_surface.md,
        section 7): `df[~df.duplicated(subset)]` keeps one row of each value,
        as `drop_duplicates(subset)` does, but each plan picks its own row.
        It reads a window (komira/_windows.py), as `cumsum` does."""
        names = _groupby.subset_of(self, subset, "duplicated")
        keep = _groupby.check_keep(keep)
        built = _windows.duplicates(names, keep)
        return Series._of(self, built.node, built.windows)

    def explode(self, column: str, ignore_index: bool = False) -> DataFrame:
        """The frame with the list column `column` replaced by one row per
        element, the other columns repeated. A row whose list is empty or NULL
        gives one row holding NULL, as pandas does. One column only, given by
        its name; a column that is not a list is refused. `ignore_index` is
        accepted and does nothing, since a frame has no index. The frame keeps
        its row order unless it is sorted by the exploded column."""
        if not isinstance(column, str):
            raise UnsupportedOperation(
                "explode: only one column, given by its name, is supported; "
                "explode the columns one after another"
            )
        _groupby._check_bool(ignore_index, "ignore_index", "explode")
        _ops.require_columns((column,), self._plan.columns)
        plan = _ops.unnest(self._plan, column, True, True)
        return self._ordered(plan, lambda keys: not any(k.column == column for k in keys))

    # ---- joins (komira/_merge.py) ------------------------------------------

    def merge(
        self,
        right: DataFrame,
        how: str = "inner",
        on: str | list[str] | None = None,
        left_on: str | list[str] | None = None,
        right_on: str | list[str] | None = None,
        left_index: bool = False,
        right_index: bool = False,
        sort: bool = False,
        suffixes: tuple[str | None, str | None] = ("_x", "_y"),
        copy: object = None,
        indicator: bool = False,
        validate: str | None = None,
    ) -> DataFrame:
        """This frame joined with `right`, a frame of the same session, on
        the key columns `on` (named alike in both) or `left_on` and
        `right_on` (by default the columns both frames have). `how` is
        "inner", "left", "right", "outer" or "cross". The answer has this
        frame's columns, then `right`'s: a key named alike once, and every
        other name both frames have suffixed by `suffixes`. A missing key
        matches nothing. The answer has no row order unless `sort=True`
        sorts it by the keys. `copy` is accepted and does nothing, since a
        plan holds no rows."""
        return _merge.merge(
            self, right, how, on, left_on, right_on, left_index, right_index, sort, suffixes, indicator, validate
        )

    def melt(
        self,
        id_vars: object = None,
        value_vars: object = None,
        var_name: str | None = None,
        value_name: str = "value",
        col_level: object = None,
        ignore_index: bool = True,
    ) -> DataFrame:
        """The frame from wide to long, as pandas' `melt`: the `id_vars`
        columns, then `var_name` ("variable" when None) holding a value
        column's name, then `value_name` holding its value, one block of rows
        per column of `value_vars` (every column not in `id_vars` when None),
        missing values kept. The value columns are of one type. The plan is a
        union of one projection per value column, its inputs in the order of
        `value_vars`; the answer has no promised row order, so sort it
        (komira/_verbs.py says what is refused)."""
        return _verbs.melt_frame(self, id_vars, value_vars, var_name, value_name, col_level, ignore_index)

    def pivot(self, *, columns: str, index: str = _pivot._NO_DEFAULT, values: str = _pivot._NO_DEFAULT) -> DataFrame:
        """Runs two queries at the call (komira/_pivot.py): the distinct values
        of `columns` and a check that no pair of `index` and `columns` has two
        rows. The frame it returns is lazy and reads this frame again when it
        runs: one row per `index` value, then a column per value of `columns`
        holding the one `values` value of its cell, NULL where there is none.
        A pair with two rows is a `ValueError`; a list of columns, a NULL value
        of `columns` and a missing argument are refused by name."""
        return _pivot.pivot(self, columns, index, values)

    def pivot_table(
        self,
        values: str | None = None,
        index: str | list[str] | None = None,
        columns: str | None = None,
        aggfunc: object = "mean",
        fill_value: object = None,
        margins: bool = False,
        dropna: bool = True,
        margins_name: str = "All",
        observed: bool = True,
        sort: bool = True,
        **kwargs: object,
    ) -> DataFrame:
        """Runs a query at the call (komira/_pivot.py): the distinct values of
        `columns`. The frame it returns is lazy and reads this frame again when
        it runs: one row per `index` key, then a column per value of `columns`
        holding `aggfunc` ("sum", "mean", "count", "min", "max" or `len`) of the
        `values` column over the cell's rows, NULL for a cell with no row
        (`fill_value` replaces it). Refused by name: a list of `values` or
        `columns`, `margins`, `dropna=False`, `observed=False`, `sort=False`."""
        return _pivot.pivot_table(
            self, values, index, columns, aggfunc, fill_value, margins, dropna, margins_name, observed, sort, **kwargs
        )

    def copy(self, deep: bool = True) -> DataFrame:
        """An equal frame: the same plan, on the same session. `deep` is
        accepted and changes nothing, since a plan holds no rows."""
        return self._derive(self._plan)

    # ---- terminals ------------------------------------------------------

    def _plan_bytes(self) -> bytes:
        return _encoder().encode_plan(self._plan, self._sources).SerializeToString()

    def materialize(self, *, progress: Callable[[int, int], object] | None = None) -> Result:
        """Runs the frame's plan on its session and returns the answer as a
        `Result`, read once (`to_arrow`, `to_pandas`, ...). Every call runs
        the plan again. A plan the engine refuses raises its error here.

        Ctrl-C while the plan runs cancels it, and `progress`, when given, is
        called as `progress(done, total)` with the plan segments the run
        finished and the segments it has: the run
        stops at the engine's next check, `materialize` raises
        `KeyboardInterrupt` (or the exception `progress` raised), nothing the
        run computed is kept, and the session answers the next call. This
        needs libkomira ABI 1.12 (`komira_plan_stream_run`); on an older
        library the plan cannot be interrupted and a `progress` raises
        `KomiraError`."""
        return self._session._plan_stream(self._plan_bytes(), progress)

    def to_parquet(
        self,
        path: str | os.PathLike[str],
        *,
        compression: str | None = "snappy",
        partition_cols: str | list[str] | tuple[str, ...] | None = None,
    ) -> None:
        """Runs the frame's plan and writes all its rows to the Parquet file
        `path`, in the frame's order when it is ordered. `compression` is
        "snappy" (the default), "gzip", "zstd", "lz4" or None. The file is
        written whole or not at all, an existing one is replaced, and
        the call returns None once the write is complete. A relative `path` is
        resolved against the working directory now and `~` is expanded. The
        engine's refusal raises its error: a URL (`UnsupportedOperation`,
        `STORAGE_URL_REFUSED`), a directory that is not there (`StorageError`),
        a column type the writer does not write (`UnsupportedOperation`).

        `partition_cols`, a column name or a list of them, writes `path` as a
        Hive-partitioned directory instead, the tree SQL `COPY ... (PARTITION_BY
        (...))` writes: one `column=value` level per name, in order, one
        `data_0.parquet` in each directory, the partition columns kept out of
        the files. `path` must not exist or be an empty directory
        (`UnsupportedOperation`, `COPY_TARGET_EXISTS`), and its parent must
        exist (`StorageError`). A name the frame lacks is a `KeyError`, an
        empty list or a name given twice a `ValueError`, and naming every
        column is refused (`UnsupportedOperation`), each before anything
        runs; a partition column of a float or other type the directory names
        do not hold is refused by the engine (`COPY_TYPE_UNSUPPORTED`)."""
        dest = _write.destination(path, "to_parquet")
        codec = _write.parquet_codec(compression)
        by = _write.partition_columns("to_parquet", "partition_cols", partition_cols, self._plan.columns)
        _write.write(self._session, self._plan, self._sources, dest, "parquet", codec, by)

    def to_csv(
        self,
        path_or_buf: str | os.PathLike[str] | None = None,
        *,
        sep: str = ",",
        header: bool | list[str] = True,
        compression: str | dict | None = "infer",
        index: bool = True,
    ) -> None:
        """Runs the frame's plan and writes all its rows to the CSV file
        `path_or_buf`: a header line of the column names, then a line per row,
        in the frame's order when it is ordered. The format is CSV whatever the
        file's extension. `sep` is "," and `header` is True, what the writer
        writes; another `sep`, `header=False` and a list of header names are
        refused with `UnsupportedOperation`. `compression` is "infer" (gzip
        for `.gz`, zstd for `.zst`, else none), "gzip", "zstd" or None.
        `index` is accepted and changes nothing, since a frame has no index.
        Path, replacement, refusals and the return are as for `to_parquet`;
        there is no string result: a `path_or_buf` of None is refused."""
        dest = _write.destination(path_or_buf, "to_csv")
        if sep != ",":
            raise _write.unsupported("to_csv", "sep", sep, _write.COMMA)
        if isinstance(header, (list, tuple)):
            raise _write.unsupported(
                "to_csv", "header", header, "komira writes the column names as the header; rename the columns instead"
            )
        if not isinstance(header, bool):
            raise TypeError(f"to_csv header must be a bool or a list of str, not {type(header).__name__}")
        if not header:
            raise _write.unsupported("to_csv", "header", False, _write.ALWAYS_HEADER)
        if not isinstance(index, bool):
            raise TypeError(f"to_csv index must be a bool, not {type(index).__name__}")
        codec = _write.text_codec(compression, dest, "to_csv")
        _write.write(self._session, self._plan, self._sources, dest, "csv", codec)

    def to_json(
        self,
        path_or_buf: str | os.PathLike[str] | None = None,
        *,
        orient: str | None = None,
        lines: bool = False,
        compression: str | dict | None = "infer",
    ) -> None:
        """Runs the frame's plan and writes all its rows to the newline-delimited
        JSON file `path_or_buf`, one object per row, in the frame's order when
        it is ordered; only `orient="records"` with `lines=True` is written. The
        format is JSON whatever the file's extension, and `compression`, path,
        replacement, refusals and the return are as for `to_csv`."""
        dest = _write.destination(path_or_buf, "to_json")
        if orient != "records" or lines is not True:
            raise UnsupportedOperation(
                f"to_json(orient={orient!r}, lines={lines!r}) writes one JSON document, which komira "
                'does not write: pass orient="records", lines=True for one object per line'
            )
        codec = _write.text_codec(compression, dest, "to_json")
        _write.write(self._session, self._plan, self._sources, dest, "jsonl", codec)

    def explain(self) -> str:
        """The engine's text of the frame's plan; runs nothing."""
        return self._session._plan_render(self._plan_bytes())

    # ---- no dunder runs a query -----------------------------------------

    def __len__(self) -> int:
        raise UnsupportedOperation(f"len() of a komira DataFrame needs a query to run: {_TERMINAL}")

    def __bool__(self) -> bool:
        raise UnsupportedOperation(f"the truth value of a komira DataFrame needs a query to run: {_TERMINAL}")

    def __iter__(self):
        raise UnsupportedOperation(f"iterating a komira DataFrame needs a query to run: {_TERMINAL}")

    def __array__(self, *args: object, **kwargs: object) -> object:
        raise UnsupportedOperation(f"converting a komira DataFrame to an array needs a query to run: {_TERMINAL}")

    def __arrow_c_stream__(self, requested_schema: object | None = None) -> object:
        raise UnsupportedOperation(
            f"reading a komira DataFrame as Arrow needs a query to run: {_TERMINAL}, which exports the Arrow stream"
        )

    # ---- attributes never fall through ----------------------------------

    def __getattr__(self, name: str) -> object:
        message = None
        if not name.startswith("_"):
            message = _refusals.refused(_refusals.FRAME, name)
            try:
                columns = object.__getattribute__(self, "_plan").columns
            except AttributeError:
                columns = ()
            if message is None and name in columns:
                message = (
                    f"'DataFrame' object has no attribute '{name}': "
                    f'a column is not an attribute; write df["{name}"]'
                )
        if message is None:
            message = f"'DataFrame' object has no attribute '{name}'"
        raise AttributeError(message, name=name, obj=self)

    def __setattr__(self, name: str, value: object) -> None:
        if name.startswith("_"):
            object.__setattr__(self, name, value)
            return
        raise AttributeError(
            f"cannot set the attribute '{name}' of a komira DataFrame: to set a column, "
            f'write df["{name}"] = ...',
            name=name,
            obj=self,
        )


# ---- concat and melt -------------------------------------------------------


def concat(
    objs: list[DataFrame] | tuple[DataFrame, ...],
    *,
    axis: int | str = 0,
    join: str = "outer",
    ignore_index: bool = False,
    keys: object = None,
    levels: object = None,
    names: object = None,
    verify_integrity: bool = False,
    sort: bool = False,
    copy: bool | None = None,
) -> DataFrame:
    """The rows of the frames one after another: a union of inputs of one
    schema. The frames are on one session (their readers may differ, and the
    answer reads the sources of all); their columns are the same set (a frame
    with them in another order is reordered to the first frame's by a
    projection), of one type each, and allow missing values alike. pandas
    would fill missing columns with NaN and upcast types, and this refuses
    both. The answer has no row order. `ignore_index` and `copy` are accepted
    and do nothing, since a frame has no index and a plan holds no rows; with
    equal column sets `join` "outer" and "inner" mean the same."""
    return _verbs.concat_frames(
        objs,
        axis=axis,
        join=join,
        ignore_index=ignore_index,
        keys=keys,
        levels=levels,
        names=names,
        verify_integrity=verify_integrity,
        sort=sort,
        copy=copy,
    )


def melt(
    frame: DataFrame,
    id_vars: object = None,
    value_vars: object = None,
    var_name: str | None = None,
    value_name: str = "value",
    col_level: object = None,
    ignore_index: bool = True,
) -> DataFrame:
    """pandas' `melt(frame, ...)`: the same as `frame.melt(...)`."""
    return _verbs.melt_frame(frame, id_vars, value_vars, var_name, value_name, col_level, ignore_index)


def pivot_table(
    data: DataFrame,
    values: str | None = None,
    index: str | list[str] | None = None,
    columns: str | None = None,
    aggfunc: object = "mean",
    fill_value: object = None,
    margins: bool = False,
    dropna: bool = True,
    margins_name: str = "All",
    observed: bool = True,
    sort: bool = True,
    **kwargs: object,
) -> DataFrame:
    """pandas' `pivot_table(data, ...)`: the same as `data.pivot_table(...)`,
    which runs a query at the call."""
    if not isinstance(data, DataFrame):
        raise TypeError(f"pivot_table takes a komira DataFrame, not a {type(data).__name__}")
    return data.pivot_table(
        values, index, columns, aggfunc, fill_value, margins, dropna, margins_name, observed, sort, **kwargs
    )


# ---- readers -------------------------------------------------------------


def _session_of(session: Session | None) -> Session:
    if session is None:
        return default_session()
    if not isinstance(session, Session):
        raise TypeError(f"session must be a komira Session, not {type(session).__name__}")
    return session


def _scan_frame(session: Session, path: str, fmt: str, schema: object, source: object) -> DataFrame:
    wire = _wire()
    fields = tuple(_ops.Field(f.name, wire.arrow_name(f.arrow_type_id)) for f in schema.fields)
    return DataFrame._new(session, _ops.scan(path, fmt, fields), {path: source})


def read_parquet(path: str | os.PathLike[str] | _FileSource, *, session: Session | None = None) -> DataFrame:
    """A frame of the Parquet files at `path`: a `komira.files` source (below),
    or local files: one file, a glob (`*`,
    `?`, `[...]`, `{a,b}`, `**`), whose matches are read as one frame in
    byte-wise sorted order, or a directory, whose `.parquet` files below it
    are (names starting with `.` skipped). The Hive `key=value` folders of a
    glob's or a directory's files are columns after the files' own when every
    file has the same keys. The
    schema is read from the footers now, so a missing or unreadable file, a
    glob that matches nothing (`PARQUET_GLOB_NO_MATCH`, naming it) and files
    whose schemas differ raise here; the rows are read when the frame runs.
    `session` is the session the frame runs on, the process's default session
    when None. A relative `path` is resolved against the working directory
    now and `~` is expanded.

    A `komira.files` source, local or of an object store (`s3://`, `az://`,
    `gs://`), is bound on the session under a new name, `#frame-source-<n>`:
    the source's credential is sealed on the session as the session's value of
    its name (a later seal of the name replaces it, for every frame read with
    it), the library reads the footers now and lists a glob, and the frame
    scans what the name is bound to. For an object store the plan holds the
    name, the object keys and the schema, and no credential, endpoint or
    bucket, and the objects are read through the session's store with the
    sealed value when the frame runs; for a local path it holds the files'
    paths, as for a path read. A source the
    library refuses raises its named error (`status` -3, step "bind"): a
    refused credential a `CredentialsError`, a store's refusal a
    `StorageError`, and any other a `KomiraError`.
    A library older than ABI 1.15 raises `KomiraError` naming
    `komira_bound_source`, before anything is sealed. A string URL is refused
    (`STORAGE_URL_REFUSED`): pass `komira.files(url, ...)`."""
    session = _session_of(session)
    if isinstance(path, _FileSource):
        name, wire = session._bind_frame_source(path)
        source = _encoder().parquet_files_source(wire)
        return _scan_frame(session, name, "parquet", _encoder().scan_schema(source), source)
    path = _local_path(path)
    if _names_many_files(path):
        source = _encoder().parquet_files_source(session._parquet_source(path, _HIVE_AUTO))
        return _scan_frame(session, path, "parquet", _encoder().scan_schema(source), source)
    schema_bytes = session._parquet_schema(path)
    schema = _wire().pb.WireSchema.FromString(schema_bytes)
    return _scan_frame(session, path, "parquet", schema, _encoder().parquet_source(path, schema_bytes))


def _skiprows(skiprows: object) -> int:
    """The number of lines `read_csv(skiprows=...)` skips: None is 0, an int
    from 0 up is itself; a collection of row numbers or a function is refused
    as unbuilt, a bool or another type as a TypeError, a negative int as a
    ValueError."""
    if skiprows is None:
        return 0
    if callable(skiprows) or (isinstance(skiprows, Iterable) and not isinstance(skiprows, (str, bytes))):
        raise UnsupportedOperation(
            f"read_csv(skiprows=<{type(skiprows).__name__}>) drops the rows it names or selects, "
            "which komira does not build: pass the number of lines to skip at the start of the file, or None"
        )
    if isinstance(skiprows, bool) or not isinstance(skiprows, int):
        raise TypeError("skiprows must be None or an int, not {}".format(type(skiprows).__name__))
    if skiprows < 0:
        raise ValueError("skiprows must be 0 or more, not {}".format(skiprows))
    return skiprows


def read_csv(
    path: str | os.PathLike[str] | _FileSource,
    *,
    sep: str = ",",
    header: int | str | None = "infer",
    skiprows: int | None = None,
    chunksize: int | None = None,
    iterator: bool = False,
    session: Session | None = None,
) -> DataFrame:
    """A frame of the local CSV file at `path` (or of a `komira.files` source
    of a local path, read as that path), its column names and types
    inferred by the engine now, from the start of the file. `sep` is the one
    ASCII character between fields; `header` is "infer" or 0 when the first
    line holds the column names, None when it does not. `skiprows` is None
    or the number of lines (0 or more) to skip at the start of the file
    before the header, as SQL's `read_csv(..., skip = n)` does; a list of row
    numbers or a function of the row number, which pandas reads as rows to
    drop, is not built. Needs libkomira ABI 1.17 when `skiprows` is above 0.
    Failures, paths and `session` are as for `read_parquet`. pandas' chunked
    reading, `chunksize` other than None and `iterator` other than False,
    raises `UnsupportedOperation` before the file is touched. A `komira.files` source
    of an object store raises `UnsupportedOperation` (code
    `BIND_SOURCE_UNSUPPORTED`) before any library call: the engine does not
    read CSV objects from an object store yet, and nothing is sealed or
    bound; a source of any other URL, `https://` among them, raises
    `UnsupportedOperation` (code `STORAGE_URL_REFUSED`) the same way."""
    for name, value, default in (("chunksize", chunksize, None), ("iterator", iterator, False)):
        if value is not default:
            raise UnsupportedOperation(
                f"read_csv({name}={value!r}) reads the file in chunks: chunked reading waits for the engine "
                "to hand out batches as it makes them"
            )
    if header is None:
        has_header = False
    elif header == "infer" or (header == 0 and not isinstance(header, bool)):
        has_header = True
    else:
        raise UnsupportedOperation(
            f"read_csv(header={header!r}) reads the column names from another line than the first: "
            'use header="infer" (or 0) for names on the first line, or header=None for none'
        )
    skip = _skiprows(skiprows)
    if isinstance(path, _FileSource):
        path = _local_files_path("read_csv", "CSV", path)
    session = _session_of(session)
    path = _local_path(path)
    binding = session._csv_binding(path, delimiter=sep, header=has_header, skip=skip)
    schema = _wire().pb.WireScanBinding.FromString(binding).schema
    return _scan_frame(session, path, "csv", schema, _encoder().binding_source(binding))


def read_json(
    path: str | os.PathLike[str] | _FileSource,
    *,
    orient: str | None = None,
    lines: bool = False,
    session: Session | None = None,
) -> DataFrame:
    """A frame of the local JSON file of records at `path`, its column names
    and types inferred by the engine now, from the leading records. As in
    pandas, `lines=False` (the default) reads a file that is one JSON array of
    records, `[{...}, {...}]`, and `lines=True` a file of one object per line;
    the file of the other kind is refused by name. Only the records
    orientation is read: `orient` is None or "records". A record's nested
    object reads as a struct column (one level; its fields are the keys the
    records hold, first seen first), and a nested array, an object that holds
    an object or an array, and a value that is an object in one record and
    something else in another are refused by name. A `komira.files` source of
    a local path is read as that path; one of an object store raises
    `UnsupportedOperation` (code `BIND_SOURCE_UNSUPPORTED`) before any library
    call, and one of any other URL `STORAGE_URL_REFUSED`, as for `read_csv`.
    Failures, paths and `session` are as for `read_parquet`."""
    if orient is not None and orient != "records":
        raise UnsupportedOperation(
            f"read_json(orient={orient!r}) is not read: only records-oriented files are read "
            "(a JSON array of objects, or one object per line), so leave orient out or pass "
            'orient="records"'
        )
    if not isinstance(lines, bool):
        raise UnsupportedOperation(
            f"read_json(lines={lines!r}) is not a bool: pass lines=True for one object per line, "
            "or lines=False for one JSON array of records"
        )
    if isinstance(path, _FileSource):
        path = _local_files_path("read_json", "JSON", path)
    session = _session_of(session)
    given = os.fspath(path)
    path = _local_path(path)
    binding = session._json_binding(path)
    parsed = _wire().pb.WireScanBinding.FromString(binding)
    is_array = _encoder().json_binding_is_array(parsed)
    name = os.path.basename(given) or given
    if lines and is_array:
        raise UnsupportedOperation(
            f"read_json(lines=True) reads one JSON object per line, and '{name}' is one JSON array "
            "of records: pass lines=False"
        )
    if not lines and not is_array:
        raise UnsupportedOperation(
            f"read_json(lines=False) reads a file that is one JSON array of records, and '{name}' "
            "holds one object per line: pass lines=True"
        )
    return _scan_frame(session, path, "ndjson", parsed.schema, _encoder().binding_source(binding))


def read_feather(
    path: str | os.PathLike[str],
    columns: list[str] | tuple[str, ...] | None = None,
    *,
    session: Session | None = None,
) -> DataFrame:
    """A frame of the local Arrow IPC file (Feather v2, the File format that
    starts and ends with ARROW1) at `path`. Its columns and their exact types,
    timestamp unit and timezone included, are read from the footer now, so a
    missing file, an Arrow IPC stream, a Parquet file or a file with a column
    komira does not read (decimal, nested, duration, ...) raises here with
    the engine's message; the rows are read when the frame runs. `columns`
    keeps only those columns, in that order, as pandas' `read_feather` does,
    and a name the file lacks raises `KeyError`. Paths and `session` are as for
    `read_parquet`."""
    if isinstance(columns, str) or (columns is not None and not isinstance(columns, (list, tuple))):
        raise TypeError(f"read_feather: columns must be a list of column names, not a {type(columns).__name__}")
    session = _session_of(session)
    path = _local_path(path)
    binding = session._arrow_binding(path)
    schema = _wire().pb.WireScanBinding.FromString(binding).schema
    frame = _scan_frame(session, path, "arrow", schema, _encoder().binding_source(binding))
    return frame if columns is None else frame[list(columns)]
