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
`head`, `unique` and `drop_nulls`. As in komira's Python frames, there is no row order unless `sort`
gives one, so `head` on an unsorted frame returns some `n` rows.

`collect()` runs the plan under a run handle: Ctrl-C while it runs cancels it,
and `collect(progress=p)` gives the run's plan segments to `p`, a `Progress`.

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
    write_target,
)
from ._run import CSV, NDJSON, Scan, parquet_scan, run_frame, run_frame_reporting, write_frame
from ._sink import csv_options, parquet_codec, path_of, shown, text_codec, write_options
from .expr import Expr, col
from .files import _scheme_length, files
from .progress import Progress
from .result import Result
from ._session import Session


struct LazyFrame(Copyable, Movable):
    """A query over the files of one source, not run until `collect` or a
    sink."""

    var _scan: Scan
    var _verbs: List[Verb]

    def __init__(out self, *, var _scan: Scan, var _verbs: List[Verb]):
        self._scan = _scan^
        self._verbs = _verbs^

    def _then(self, var v: Verb) -> LazyFrame:
        var verbs = self._verbs.copy()
        verbs.append(v^)
        return LazyFrame(_scan=self._scan.copy(), _verbs=verbs^)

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
        return run_frame(session._lib, session._ctx, self._scan, self._verbs)

    def collect[P: Progress](self, mut progress: P) raises KomiraError -> Result:
        """`collect`, with `progress(done, total)` called with the plan
        segments the run finished and the segments its plan has, as the
        `Progress` trait says. A KomiraError `progress` raises cancels the
        run and is raised from here. A library of ABI 1.11 has no run handle
        to read the progress from: LIBRARY_VERSION_UNSUPPORTED."""
        var session = Session()
        return run_frame_reporting(session._lib, session._ctx, self._scan, self._verbs, progress)

    # Each sink runs the query in a new Session, as `collect` does, and the
    # library writes its rows to the file `path`: a local path, made absolute
    # now as `files` makes it, or a URL, which the library refuses by name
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
    ) raises KomiraError:
        """Writes the rows to the Parquet file `path`, with the frame's column
        names and types. `compression` is "zstd" (polars' default),
        "snappy", "gzip", "lz4" or "uncompressed"; `compression_level`,
        `mkdir=True` and `lazy=True` are refused."""
        var dest = path_of(path)
        write_options("sink_parquet", compression_level, mkdir, lazy)
        var codec = parquet_codec(compression)
        self._write(write_target(dest, WriteFormat.WFMT_PARQUET, codec))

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
        write_frame(session._lib, session._ctx, self._scan, self._verbs, target^)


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
    return LazyFrame(_scan=parquet_scan(location^), _verbs=List[Verb]())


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
    return LazyFrame(_scan=Scan(path_of(source), CSV, sep[0], has_header), _verbs=List[Verb]())


def scan_ndjson(source: String) raises KomiraError -> LazyFrame:
    """A LazyFrame over the local newline-delimited JSON file `source`, one
    object per line, each column of the type the library infers. `source` is
    read as `scan_csv` reads it, and refused as it refuses it."""
    return LazyFrame(_scan=Scan(path_of(source), NDJSON, 0, False), _verbs=List[Verb]())
