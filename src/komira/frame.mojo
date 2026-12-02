"""`LazyFrame`: a polars-shaped query over Parquet files, run by the library as
a logical plan (komira_plan_stream).

    from komira import col, scan_parquet

    def main() raises:
        var trips = scan_parquet("trips.parquet")
        print(trips.group_by("city").agg(col("fare").sum().alias("total")).sort("city").collect())

A LazyFrame is a value: each verb returns a new frame and reads nothing.
`collect()` reads the files' schema, checks the names and types of every verb,
builds the plan and runs it, and returns the `Result`. The verbs are polars':
`filter`, `select`, `with_columns`, `group_by(...).agg(...)`, `sort` and
`head`. As in komira's Python frames, there is no row order unless `sort`
gives one, so `head` on an unsorted frame returns some `n` rows.
"""

from komira_error import ARGUMENT_INVALID, KomiraError, Stage

from ._plan import AGG, FILTER, HEAD, SELECT, SORT, Verb, WITH_COLUMNS, verb
from ._run import run_frame
from .expr import Expr, col
from .files import _scheme_length, files
from .result import Result
from .session import Session


struct LazyFrame(Copyable, Movable):
    """A query over the Parquet files of one source, not run until `collect`."""

    var _source: String
    var _verbs: List[Verb]

    def __init__(out self, *, var _source: String, var _verbs: List[Verb]):
        self._source = _source^
        self._verbs = _verbs^

    def _then(self, var v: Verb) -> LazyFrame:
        var verbs = self._verbs.copy()
        verbs.append(v^)
        return LazyFrame(_source=self._source, _verbs=verbs^)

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

    def collect(self) raises KomiraError -> Result:
        """Runs the query in a new Session and returns its answer."""
        var session = Session()
        return run_frame(session._lib, session._ctx, self._source, self._verbs)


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
    return LazyFrame(_source=location^, _verbs=List[Verb]())
