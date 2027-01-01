"""`LazyFrame`: a polars-shaped query over Parquet, CSV or newline-delimited
JSON files, run by the library as a logical plan (komira_plan_stream_run under
a run handle, or komira_plan_stream on a library of ABI 1.11), whose rows
`collect` answers or a sink writes to a file. A Ctrl-C cancels the plan of a
sink as it does that of `collect`.

    from komira import col, scan_parquet

    def main() raises:
        var trips = scan_parquet("trips.parquet")
        print(trips.group_by("city").agg(col("fare").sum().alias("total")).sort("city").collect())

A LazyFrame is a value: each verb returns a new frame and reads nothing.
`collect()` reads the files' schema, checks the names and types of every verb,
builds the plan and runs it, and returns the `Result`. The verbs are polars':
`filter`, `select`, `with_columns`, `group_by(...).agg(...)`, `sort`,
`head`, `unique`, `drop_nulls`, `join` and `join_where`, and the function
`concat`. As in komira's Python frames, there is no row order unless `sort`
gives one, so `head` on an unsorted frame returns some `n` rows.

A frame is a `Query` (`_run`): its verbs over one scan, or over the join of
two frames, or over the concat of several, each with verbs of its own. The
join's and the concat's plans, their output columns and their refusals are
komira's Python frames' (`_join.mojo`).

`collect()` runs the plan under a run handle: Ctrl-C while it runs cancels it,
and `collect(progress=p)` gives the run's plan segments to `p`, a `Progress`.
`collect_background()` starts the plan and returns at once with an
`InProcessQuery`, whose `progress()`, `cancel()` and `fetch_blocking()` the
program calls while the plan runs.

`scan_parquet`, `scan_csv` and `scan_ndjson` start a frame; `sink_parquet`,
`sink_csv` and `sink_ndjson` run it and write its rows to a file, through the
same plan with a write target. The library reads and writes the files: a CSV
or JSON file's column types are the ones it infers, and a keyword this package
takes from polars at a value komira does not write is refused by name before
the library is called (`_sink.mojo`).
"""

from komira_error import ARGUMENT_INVALID, KomiraError, Stage
from plan_proto.plan import WireWriteTarget

from plan_proto.plan_vocabulary import WriteFormat

from ._plan import (
    AGG,
    DROP_NULLS,
    FILTER,
    HEAD,
    Options,
    SELECT,
    SORT,
    UNIQUE,
    Verb,
    WITH_COLUMNS,
    verb,
)
from ._join import JoinOptions, where_options
from ._run import (
    CSV,
    NDJSON,
    Query,
    Scan,
    files_scan,
    frame_plan,
    parquet_scan,
    run_query,
    run_query_reporting,
    source_names,
    write_query,
)
from ._sink import csv_options, parquet_codec, path_of, shown, text_codec, write_options
from ._write_target import write_target
from .expr import Expr, col
from .files import Files, _is_object_store, _scheme_length, files
from .progress import Progress
from .query import InProcessQuery
from .result import Result
from ._session import Session


struct LazyFrame(Copyable, Movable):
    """A query over the files of one source, or over the join or the concat
    of other frames, not run until `collect` or a sink."""

    var _query: Query

    def __init__(out self, *, var _query: Query):
        self._query = _query^

    def _then(self, var v: Verb) -> LazyFrame:
        var query = self._query.copy()
        query.verbs.append(v^)
        return LazyFrame(_query=query^)

    def _joined(self, other: LazyFrame, var options: JoinOptions) -> LazyFrame:
        var inputs = List[Query]()
        inputs.append(self._query.copy())
        inputs.append(other._query.copy())
        return LazyFrame(_query=Query(inputs^, Optional(options^)))

    def filter(self, *predicates: Expr) -> LazyFrame:
        """The rows where every predicate is true (a NULL is not true)."""
        var exprs = List[Expr]()
        for p in predicates:
            exprs.append(p.copy())
        return self._then(verb(FILTER, exprs^))

    def select(self, *exprs: Expr) -> LazyFrame:
        """One column per expression, in order; when every one is an
        aggregate, one row of them."""
        var items = List[Expr]()
        for e in exprs:
            items.append(e.copy())
        return self._then(verb(SELECT, items^))

    def select(self, *columns: String) -> LazyFrame:
        """The named columns, in order."""
        var items = List[Expr]()
        for c in columns:
            items.append(col(c))
        return self._then(verb(SELECT, items^))

    def with_columns(self, *exprs: Expr) -> LazyFrame:
        """Every column, with each expression replacing the column of its
        output name in place or added after the others."""
        var items = List[Expr]()
        for e in exprs:
            items.append(e.copy())
        return self._then(verb(WITH_COLUMNS, items^))

    def group_by(self, *by: String) -> LazyGroupBy:
        """The groups of the named columns; `agg` gives one row per group, in
        no order."""
        var keys = List[String]()
        for k in by:
            keys.append(k)
        return LazyGroupBy(_frame=self.copy(), _keys=keys^)

    def sort(self, *by: String, descending: Bool = False, nulls_last: Bool = False) -> LazyFrame:
        """The rows ordered by the named columns, ascending unless `descending`,
        NULLs first unless `nulls_last` (polars' defaults)."""
        var keys = List[String]()
        for k in by:
            keys.append(k)
        return self._then(verb(SORT, List[Expr](), keys^, descending, nulls_last))

    def head(self, n: Int = 5) -> LazyFrame:
        """At most `n` rows: the first `n` of a sorted frame, some `n` of
        another. A negative `n` is refused by `collect` (ARGUMENT_INVALID)."""
        return self._then(verb(HEAD, List[Expr](), n=n))

    def unique(self, *, keep: String = "any", maintain_order: Bool = False) -> LazyFrame:
        """One row for each distinct row: `keep="any"` keeps any one of the
        rows of a value, `keep="none"` the rows whose value no other row
        has; a NULL equals a NULL here. The frame is unordered. `collect`
        refuses `keep="first"` and `"last"`, and `maintain_order=True`, which
        need row order (EXPRESSION_UNSUPPORTED), and another `keep`
        (ARGUMENT_INVALID)."""
        return self._then(verb(UNIQUE, List[Expr](), options=Options(None, keep, maintain_order)))

    def unique(self, subset: List[String], *, keep: String = "any", maintain_order: Bool = False) -> LazyFrame:
        """`unique` over the values of the columns `subset`; `collect`
        refuses an empty subset and a column named twice (ARGUMENT_INVALID)."""
        return self._then(verb(UNIQUE, List[Expr](), options=Options(subset.copy(), keep, maintain_order)))

    def unique(self, subset: String, *, keep: String = "any", maintain_order: Bool = False) -> LazyFrame:
        """`unique` over the one column `subset`."""
        var names = List[String]()
        names.append(subset)
        return self.unique(names, keep=keep, maintain_order=maintain_order)

    def drop_nulls(self) -> LazyFrame:
        """The rows with no NULL in any column. A NaN is not NULL."""
        return self._then(verb(DROP_NULLS, List[Expr](), options=Options(None, "any", False)))

    def drop_nulls(self, subset: List[String]) -> LazyFrame:
        """The rows with no NULL in the columns `subset`; an empty subset
        keeps every row."""
        return self._then(verb(DROP_NULLS, List[Expr](), options=Options(subset.copy(), "any", False)))

    def drop_nulls(self, subset: String) -> LazyFrame:
        """The rows where the column `subset` is not NULL."""
        var names = List[String]()
        names.append(subset)
        return self.drop_nulls(names)

    # The joins, with polars' names and defaults (komira's Python frames,
    # python/komira/pl/_join.py, and `_join.mojo` here): `join` on the key
    # columns `on`, or `left_on` and `right_on`, in four spellings, a name or
    # a list of names; `join_where` on any predicates. Each frame is
    # unordered. What polars' keywords ask that a plan cannot honour is
    # refused by name when the frame is collected or written. Before any
    # file is read: `how` other than "inner", "left", "right", "full",
    # "semi", "anti" and "cross", an empty `suffix`, keys given twice over
    # (`on` and `left_on`), keys missing and keys of a cross join
    # (ARGUMENT_INVALID); `nulls_equal=True` (a NULL key matches nothing), a
    # `validate` other than "m:m" and a `maintain_order` other than None and
    # "none" (EXPRESSION_UNSUPPORTED). Once the frames' columns are read: a
    # key the frame does not have (COLUMN_NOT_FOUND), `left_on` and
    # `right_on` of two lengths (ARGUMENT_INVALID), a key of another type on
    # each side and `how="right"` with `coalesce=False`
    # (EXPRESSION_UNSUPPORTED). `allow_parallel` and `force_parallel` have no
    # effect.

    def join(
        self,
        other: LazyFrame,
        on: String,
        how: String = "inner",
        *,
        left_on: Optional[List[String]] = None,
        right_on: Optional[List[String]] = None,
        suffix: String = "_right",
        validate: String = "m:m",
        nulls_equal: Bool = False,
        coalesce: Optional[Bool] = None,
        maintain_order: Optional[String] = None,
        allow_parallel: Bool = True,
        force_parallel: Bool = False,
    ) -> LazyFrame:
        """This frame joined with `other` on the one key column `on`, with
        polars' output columns: for `how="inner"` and `"left"`, this frame's
        columns, then `other`'s but the key, a name this frame has named with
        `suffix`; for `"full"`, both keys (one merged key with
        `coalesce=True`); for `"right"`, this frame's columns but the key,
        then `other`'s; for `"semi"` and `"anti"`, this frame's columns. A
        NULL key matches nothing. The frame is unordered."""
        var keys = List[String]()
        keys.append(on)
        return self.join(
            other,
            keys,
            how,
            left_on=left_on.copy(),
            right_on=right_on.copy(),
            suffix=suffix,
            validate=validate,
            nulls_equal=nulls_equal,
            coalesce=coalesce,
            maintain_order=maintain_order,
            allow_parallel=allow_parallel,
            force_parallel=force_parallel,
        )

    def join(
        self,
        other: LazyFrame,
        on: List[String],
        how: String = "inner",
        *,
        left_on: Optional[List[String]] = None,
        right_on: Optional[List[String]] = None,
        suffix: String = "_right",
        validate: String = "m:m",
        nulls_equal: Bool = False,
        coalesce: Optional[Bool] = None,
        maintain_order: Optional[String] = None,
        allow_parallel: Bool = True,
        force_parallel: Bool = False,
    ) -> LazyFrame:
        """`join` on the key columns `on`, the same names on both sides."""
        return self._joined(
            other,
            JoinOptions(
                "join", how, Optional(on.copy()), left_on.copy(), right_on.copy(), suffix, validate, nulls_equal, coalesce,
                maintain_order, List[Expr](),
            ),
        )

    def join(
        self,
        other: LazyFrame,
        *,
        how: String = "inner",
        left_on: Optional[List[String]] = None,
        right_on: Optional[List[String]] = None,
        suffix: String = "_right",
        validate: String = "m:m",
        nulls_equal: Bool = False,
        coalesce: Optional[Bool] = None,
        maintain_order: Optional[String] = None,
        allow_parallel: Bool = True,
        force_parallel: Bool = False,
    ) -> LazyFrame:
        """`join` on this frame's columns `left_on` and `other`'s `right_on`,
        pair by pair, or, with `how="cross"` and no keys, every row of this
        frame with every row of `other`."""
        return self._joined(
            other,
            JoinOptions(
                "join", how, None, left_on.copy(), right_on.copy(), suffix, validate, nulls_equal, coalesce, maintain_order,
                List[Expr](),
            ),
        )

    def join(
        self,
        other: LazyFrame,
        *,
        left_on: String,
        right_on: String,
        how: String = "inner",
        suffix: String = "_right",
        validate: String = "m:m",
        nulls_equal: Bool = False,
        coalesce: Optional[Bool] = None,
        maintain_order: Optional[String] = None,
        allow_parallel: Bool = True,
        force_parallel: Bool = False,
    ) -> LazyFrame:
        """`join` on this frame's one column `left_on` and `other`'s
        `right_on`."""
        var lk = List[String]()
        lk.append(left_on)
        var rk = List[String]()
        rk.append(right_on)
        return self.join(
            other,
            how=how,
            left_on=Optional(lk^),
            right_on=Optional(rk^),
            suffix=suffix,
            validate=validate,
            nulls_equal=nulls_equal,
            coalesce=coalesce,
            maintain_order=maintain_order,
            allow_parallel=allow_parallel,
            force_parallel=force_parallel,
        )

    def join_where(self, other: LazyFrame, *predicates: Expr, suffix: String = "_right") -> LazyFrame:
        """This frame joined with `other` on conditions that need not be
        equalities: every row of this frame with every row of `other` for
        which each predicate is true (a NULL is not true), as polars' inner
        `join_where`. The columns are this frame's, then `other`'s, a name
        this frame has named with `suffix`, as the predicates name it
        (`col("id_right")`). It is the cross join of the two frames under a
        filter of the predicates, so it compares every pair of rows. The
        frame is unordered. `collect` refuses no predicate and an empty
        `suffix` (ARGUMENT_INVALID), and an aggregate in a predicate
        (EXPRESSION_UNSUPPORTED)."""
        var exprs = List[Expr]()
        for p in predicates:
            exprs.append(p.copy())
        return self._joined(other, where_options(exprs^, suffix))

    def collect(self) raises KomiraError -> Result:
        """Runs the query in a new Session and returns its answer.

        The plan runs under a run handle (libkomira ABI 1.12): a Ctrl-C
        (SIGINT) while it runs cancels it, and `collect` raises QUERY_CANCELLED
        at stage RUNTIME, the answer dropped. SIGINT's action, the one that
        ends the program or a handler of the program's own, is set aside while the
        plan runs and put back after; a program that ignores SIGINT keeps
        that, and its plan runs on. On a library of ABI 1.11 the plan cannot
        be interrupted."""
        var session = Session()
        var names = source_names(self._query, session)
        return run_query(session._lib, session._ctx, self._query, names)

    def collect[P: Progress](self, mut progress: P) raises KomiraError -> Result:
        """`collect`, with `progress(done, total)` called with the plan
        segments the run finished and the segments its plan has, as the
        `Progress` trait says. A KomiraError `progress` raises cancels the
        run and is raised from here. A library of ABI 1.11 has no run handle
        to read the progress from: LIBRARY_VERSION_UNSUPPORTED."""
        var session = Session()
        var names = source_names(self._query, session)
        return run_query_reporting(session._lib, session._ctx, self._query, names, progress)

    def collect_background(self) raises KomiraError -> InProcessQuery:
        """Starts the query in a new Session and returns at once: polars'
        `collect(background=True)`. The `InProcessQuery` owns the Session and
        the run; its `fetch_blocking()` answers what `collect` would, its
        `progress()` reads the run's plan segments and its `cancel()` stops
        it, so that its fetch raises QUERY_CANCELLED. The names, types and
        sources are checked before it returns, as `collect` checks them. A
        library of ABI 1.11 has no run handle: LIBRARY_VERSION_UNSUPPORTED."""
        var session = Session()
        var names = source_names(self._query, session)
        var plan = frame_plan(session._lib, session._ctx, self._query, names)
        return InProcessQuery(session^, plan)

    # Each sink runs the query in a new Session, as `collect` does, and the
    # library writes its rows to the file `path` (for `sink_parquet` with
    # `partition_by`, the directory `path`, as its docstring says): a local
    # path, made absolute now as `files` makes it, or a URL, which the
    # library refuses by name
    # (STORAGE_URL_REFUSED). The format follows the sink and the codec
    # `compression`, never the file's extension. The library writes the file
    # whole or not at all: an existing file is replaced, or left as it was
    # when the write is refused, and a directory that is not there is refused
    # (STORAGE_NOT_FOUND). Each returns once the file is complete. A keyword
    # at a value komira does not write is refused (ARGUMENT_INVALID) before
    # the library is called; `maintain_order` takes either value.

    def sink_parquet(
        self,
        path: String,
        *,
        compression: String = "zstd",
        compression_level: Optional[Int] = None,
        maintain_order: Bool = True,
        mkdir: Bool = False,
        lazy: Bool = False,
        partition_by: List[String] = List[String](),
    ) raises KomiraError:
        """Writes the rows to the Parquet file `path`, with the frame's column
        names and types. `compression` is "zstd" (polars' default),
        "snappy", "gzip", "lz4" or "uncompressed"; `compression_level`,
        `mkdir=True` and `lazy=True` are refused.

        With `partition_by` not empty, `path` is written as a Hive-partitioned
        directory instead, the tree SQL `COPY ... (PARTITION_BY (...))`
        writes: one `column=value` level per name, in order, one
        `data_0.parquet` in each directory, the partition columns kept out of
        the files. `path` must not exist or be an empty directory
        (COPY_TARGET_EXISTS, at BIND), and its parent must exist
        (STORAGE_NOT_FOUND, at BIND). The library refuses a name the frame
        does not have (PLAN_WIRE_PARTITION_COLUMN_MISSING, at PARSE, naming
        it and the frame's columns), a name given twice and a list of every
        column (PLAN_WIRE_UNSUPPORTED_WRITE_TARGET, at PARSE), and a float or
        other column the directory names do not hold (COPY_TYPE_UNSUPPORTED),
        each before anything is written."""
        var dest = path_of(path)
        write_options("sink_parquet", compression_level, mkdir, lazy)
        var codec = parquet_codec(compression)
        self._write(write_target(dest, WriteFormat.WFMT_PARQUET, codec, partition_by.copy()))

    def sink_parquet(
        self,
        path: String,
        *,
        partition_by: String,
        compression: String = "zstd",
        compression_level: Optional[Int] = None,
        maintain_order: Bool = True,
        mkdir: Bool = False,
        lazy: Bool = False,
    ) raises KomiraError:
        """`sink_parquet` partitioned by the one column `partition_by`."""
        var by = List[String]()
        by.append(partition_by)
        self.sink_parquet(
            path,
            compression=compression,
            compression_level=compression_level,
            maintain_order=maintain_order,
            mkdir=mkdir,
            lazy=lazy,
            partition_by=by^,
        )

    def sink_csv(
        self,
        path: String,
        *,
        include_bom: Bool = False,
        compression: String = "uncompressed",
        compression_level: Optional[Int] = None,
        include_header: Bool = True,
        separator: String = ",",
        line_terminator: String = "\n",
        quote_char: String = '"',
        null_value: Optional[String] = None,
        maintain_order: Bool = True,
        mkdir: Bool = False,
        lazy: Bool = False,
    ) raises KomiraError:
        """Writes the rows to the CSV file `path`: a header line of the column
        names, then a line per row, cells between commas, NULL as an empty
        cell, a string quoted only when it needs it. `compression` is
        "uncompressed", "gzip" or "zstd". Any other keyword at a value other
        than polars' default (`null_value` also as "") is refused, naming
        it."""
        var dest = path_of(path)
        csv_options(include_header, separator, line_terminator, quote_char, null_value, include_bom)
        write_options("sink_csv", compression_level, mkdir, lazy)
        var codec = text_codec("sink_csv", compression)
        self._write(write_target(dest, WriteFormat.WFMT_CSV, codec))

    def sink_ndjson(
        self,
        path: String,
        *,
        compression: String = "uncompressed",
        compression_level: Optional[Int] = None,
        maintain_order: Bool = True,
        mkdir: Bool = False,
        lazy: Bool = False,
    ) raises KomiraError:
        """Writes the rows to the newline-delimited JSON file `path`, one
        object per row. `compression` and the other keywords are as for
        `sink_csv`."""
        var dest = path_of(path)
        write_options("sink_ndjson", compression_level, mkdir, lazy)
        var codec = text_codec("sink_ndjson", compression)
        self._write(write_target(dest, WriteFormat.WFMT_JSONL, codec))

    def _write(self, var target: WireWriteTarget) raises KomiraError:
        var session = Session()
        var names = source_names(self._query, session)
        write_query(session._lib, session._ctx, self._query, target^, names)


struct LazyGroupBy(Copyable, Movable):
    """A LazyFrame's groups, waiting for their aggregates."""

    var _frame: LazyFrame
    var _keys: List[String]

    def __init__(out self, *, var _frame: LazyFrame, var _keys: List[String]):
        self._frame = _frame^
        self._keys = _keys^

    def agg(self, *aggs: Expr) -> LazyFrame:
        """One row per group: the key columns, then one column per aggregate."""
        var items = List[Expr]()
        for a in aggs:
            items.append(a.copy())
        return self._frame._then(verb(AGG, items^, self._keys.copy()))


def concat(items: List[LazyFrame], *, how: String = "vertical", rechunk: Bool = False, parallel: Bool = True) -> LazyFrame:
    """The rows of every frame of `items`, one frame after another (a UNION
    ALL), as polars' `concat`. With `how="vertical"`, the one supported,
    every frame has the same column names in the same order and the same
    types, which `collect` checks; the concat of several frames is
    unordered, and of one frame it is that frame. `collect` refuses another
    `how` (EXPRESSION_UNSUPPORTED) before any file is read, no frames
    (ARGUMENT_INVALID), and frames whose names, order or types differ, or
    whose columns differ in Arrow type or nullability, which the engine's
    union needs to be one (EXPRESSION_UNSUPPORTED). `rechunk` and `parallel`
    have no effect."""
    var inputs = List[Query]()
    for f in items:
        inputs.append(f._query.copy())
    return LazyFrame(_query=Query(inputs^, None, how))


def scan_parquet(source: String) raises KomiraError -> LazyFrame:
    """A LazyFrame over the local Parquet files at `source`: a file, a
    directory's files or a glob, made absolute as `files` makes it. Nothing is
    read until `collect`. An empty location, one holding a NUL byte and a URL
    are refused (ARGUMENT_INVALID)."""
    var location = files(source).location()
    if _scheme_length(location) > 0:
        raise KomiraError(
            Stage.SETUP,
            String("scan_parquet reads local files; ") + location + " is a URL",
            code=String(ARGUMENT_INVALID),
        )
    return LazyFrame(_query=Query(parquet_scan(location^)))


def scan_parquet(source: Files) raises KomiraError -> LazyFrame:
    """A LazyFrame over the Parquet files of the `files` value `source`, local
    or in an object store (`s3://`, `gs://`, `az://` and their other
    schemes). Nothing is read until `collect` or a sink: then its credential
    is sealed on the frame's own session, the source bound there under a name
    of the session (`#frame-source-<n>`), and the plan built over the files
    the library lists. The plan carries that name, the keys and the schema,
    never the credential. A library older than ABI 1.15 refuses it
    (LIBRARY_VERSION_UNSUPPORTED) before anything is sealed; one that cannot read
    the source refuses it by name when it is bound (for example
    STORAGE_REGION_UNKNOWN, or STORAGE_URL_REFUSED for `https://`)."""
    return LazyFrame(_query=Query(files_scan(source.copy())))


def _refuse_url(reader: String, kind: String, source: Files) -> KomiraError:
    """The refusal of a CSV or JSON reader given a `files` value of a URL,
    naming what is missing: an object store's (`s3://`, `gs://`, `az://` and
    their other schemes) is BIND_SOURCE_UNSUPPORTED, since the engine has no
    reader of CSV or JSON objects in an object store yet; any other scheme's,
    `https://` among them, is STORAGE_URL_REFUSED, since the library has no
    source of those locations yet."""
    var location = source.location()
    var scheme = String(location[byte = : location.find("://").or_else(-1)])
    if _is_object_store(scheme):
        return KomiraError(
            Stage.SETUP,
            "BIND_SOURCE_UNSUPPORTED: " + reader + " was given a files source of '" + scheme + "://', and the"
            " engine does not read " + kind + " objects from an object store yet: that needs an object-store"
            " reader of CSV and JSON objects, which is not built. Parquet objects of an object store are read"
            " by scan_parquet, and a local " + kind + " file by a files source of its path",
            code=String("BIND_SOURCE_UNSUPPORTED"),
        )
    var missing: String
    if scheme == "http" or scheme == "https":
        missing = "an " + scheme + ":// source, with its credential rules, is not built (komira-ai/komira#2345)"
    else:
        missing = "no store of this library reads '" + scheme + "://' locations"
    return KomiraError(
        Stage.SETUP,
        "STORAGE_URL_REFUSED: " + reader + " was given a files source of '" + scheme + "://', which this"
        " library does not read: " + missing + ". A local " + kind + " file is read by a files source of its path",
        code=String("STORAGE_URL_REFUSED"),
    )


def scan_csv(source: Files, *, separator: String = ",", has_header: Bool = True) raises KomiraError -> LazyFrame:
    """`scan_csv` over the local file a `files` value names, read as its path.
    A `files` value of a URL is refused before the library is called, naming
    what is missing (`_refuse_url`): an object store's is
    BIND_SOURCE_UNSUPPORTED, since the engine does not read CSV objects from
    an object store yet, and any other URL's, `https://` among them,
    STORAGE_URL_REFUSED."""
    if source._is_url():
        raise _refuse_url("scan_csv", "CSV", source)
    return scan_csv(source.location(), separator=separator, has_header=has_header)


def scan_ndjson(source: Files) raises KomiraError -> LazyFrame:
    """`scan_ndjson` over the local file a `files` value names, refused for a
    URL as `scan_csv` refuses it."""
    if source._is_url():
        raise _refuse_url("scan_ndjson", "JSON", source)
    return scan_ndjson(source.location())


def scan_csv(source: String, *, separator: String = ",", has_header: Bool = True) raises KomiraError -> LazyFrame:
    """A LazyFrame over the local CSV file `source`, its cells between
    `separator` (one ASCII character) and its first line the column names
    when `has_header`; without one the library names the columns. Each
    column's type is the one the library infers. `source` is made absolute as
    `files` makes it; a URL is given to the library as written, which refuses
    it by name (STORAGE_URL_REFUSED). Nothing is read until `collect` or a
    sink, which raise the library's refusal of a file that is not there. An
    empty location, one holding a NUL byte and a separator that is not one
    ASCII character are refused (ARGUMENT_INVALID)."""
    # A String is UTF-8, whose one-byte characters are ASCII.
    var sep = separator.as_bytes()
    if len(sep) != 1:
        raise KomiraError(
            Stage.SETUP,
            String("scan_csv separator must be one ASCII character, not ") + shown(separator),
            code=String(ARGUMENT_INVALID),
        )
    return LazyFrame(_query=Query(Scan(path_of(source), CSV, sep[0], has_header)))


def scan_ndjson(source: String) raises KomiraError -> LazyFrame:
    """A LazyFrame over the local newline-delimited JSON file `source`, one
    object per line, each column of the type the library infers. `source` is
    read as `scan_csv` reads it, and refused as it refuses it."""
    return LazyFrame(_query=Query(Scan(path_of(source), NDJSON, 0, False)))
