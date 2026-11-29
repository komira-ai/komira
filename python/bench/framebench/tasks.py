"""The tasks the benchmark times, and each library's code for each.

The list is fixed: `TASKS`, in this order, each one of the common tasks of
docs/tasks/catalogue.json (`catalogue` is its slug). Every task has one
answer: the columns `answer` names, with those types (answer.py holds each
library's answer to them before any run is timed).

A task reads its input one of two ways:

- `inputs`: the tables are read from their Parquet files into the library's
  own memory before the clock starts (pandas and polars DataFrames, a table
  registered in a komira Session), and the clock times the operation and the
  materialized answer: a pandas or polars DataFrame, or komira's answer as a
  `pyarrow.Table`.
- `reads`: nothing is loaded; the clock times reading the file into the
  library's memory, the whole table.

Each library is written as its own documentation writes the task. pandas is
eager; polars runs the operation as a lazy query over its DataFrame
(`df.lazy() ... .collect()`, its optimizer on); komira runs one SQL
statement on its Session, whose worker count the harness sets. Where a
library returns more columns than the answer, the code selects them, so every
library materializes the same columns.
"""

from dataclasses import dataclass

LIBRARIES = ("pandas", "polars", "komira")

# The answer column types answer.py casts to.
TYPES = ("date32", "float64", "int64", "string")


@dataclass(frozen=True)
class Task:
    """One task: `id` (the name of results and targets), the catalogue slug,
    the question it answers, its input, and its answer: `answer` is the
    `(column, type)` list, `ordered` whether the row order is part of the
    answer, and `key` the int64 columns that make a row unique (an unordered
    answer is compared in the order of `key`)."""

    id: str
    catalogue: str
    question: str
    inputs: tuple
    reads: str
    answer: tuple
    ordered: bool
    key: tuple

    def files(self):
        """The data files this task needs."""
        if self.reads:
            return (self.reads,)
        return tuple(t + ".parquet" for t in self.inputs)


_LINEITEM = (
    ("l_orderkey", "int64"),
    ("l_linenumber", "int64"),
    ("l_suppkey", "int64"),
    ("l_quantity", "float64"),
    ("l_extendedprice", "float64"),
    ("l_discount", "float64"),
    ("l_returnflag", "string"),
    ("l_shipmode", "string"),
    ("l_shipdate", "date32"),
)

_LINE_KEY = ("l_orderkey", "l_linenumber")

TASKS = (
    Task(
        id="groupby_sum",
        catalogue="group-by-column-and-sum",
        question="the total l_extendedprice of each l_suppkey",
        inputs=("lineitem",),
        reads="",
        answer=(("l_suppkey", "int64"), ("total", "float64")),
        ordered=False,
        key=("l_suppkey",),
    ),
    Task(
        id="filter_project",
        catalogue="select-columns-filter-rows",
        question="four columns of the lines shipped by AIR with a quantity below 24",
        inputs=("lineitem",),
        reads="",
        answer=(
            ("l_orderkey", "int64"),
            ("l_linenumber", "int64"),
            ("l_extendedprice", "float64"),
            ("l_shipdate", "date32"),
        ),
        ordered=False,
        key=_LINE_KEY,
    ),
    Task(
        id="join",
        catalogue="join-two-tables-on-key",
        question="each line with its order's customer and date (inner join on the order key)",
        inputs=("lineitem", "orders"),
        reads="",
        answer=(
            ("l_orderkey", "int64"),
            ("l_linenumber", "int64"),
            ("l_extendedprice", "float64"),
            ("o_custkey", "int64"),
            ("o_orderdate", "date32"),
        ),
        ordered=False,
        key=_LINE_KEY,
    ),
    Task(
        id="read_csv",
        catalogue="read-csv-file",
        question="the lineitem table read from its CSV file",
        inputs=(),
        reads="lineitem.csv",
        answer=_LINEITEM,
        ordered=False,
        key=_LINE_KEY,
    ),
    Task(
        id="read_parquet",
        catalogue="read-parquet-file",
        question="the lineitem table read from its Parquet file",
        inputs=(),
        reads="lineitem.parquet",
        answer=_LINEITEM,
        ordered=False,
        key=_LINE_KEY,
    ),
    Task(
        id="sort",
        catalogue="sort-rows-by-columns",
        question="the lineitem table sorted by l_extendedprice descending, then by its key",
        inputs=("lineitem",),
        reads="",
        answer=_LINEITEM,
        ordered=True,
        key=_LINE_KEY,
    ),
    Task(
        id="topn_per_group",
        catalogue="get-top-n-rows-per-group",
        question="the three lines of highest l_extendedprice of each l_suppkey, ties broken by the line key",
        inputs=("lineitem",),
        reads="",
        answer=(
            ("l_suppkey", "int64"),
            ("l_orderkey", "int64"),
            ("l_linenumber", "int64"),
            ("l_extendedprice", "float64"),
        ),
        ordered=False,
        key=_LINE_KEY,
    ),
)

BY_ID = {t.id: t for t in TASKS}

_SORT_KEYS = ["l_extendedprice", "l_orderkey", "l_linenumber"]
_TOPN_COLUMNS = ["l_suppkey", "l_orderkey", "l_linenumber", "l_extendedprice"]
_FILTER_COLUMNS = ["l_orderkey", "l_linenumber", "l_extendedprice", "l_shipdate"]
_JOIN_COLUMNS = ["l_orderkey", "l_linenumber", "l_extendedprice", "o_custkey", "o_orderdate"]
TOP_N = 3


def task(task_id):
    """The task named `task_id`; an unknown name raises `ValueError` naming
    the tasks."""
    if task_id not in BY_ID:
        raise ValueError("no task {}; the tasks are {}".format(task_id, ", ".join(t.id for t in TASKS)))
    return BY_ID[task_id]


# ---- pandas -----------------------------------------------------------------


def _pandas_groupby_sum(pd, tables, path):
    li = tables["lineitem"]
    return li.groupby("l_suppkey", sort=False, as_index=False).agg(total=("l_extendedprice", "sum"))


def _pandas_filter_project(pd, tables, path):
    li = tables["lineitem"]
    return li.loc[(li["l_shipmode"] == "AIR") & (li["l_quantity"] < 24), _FILTER_COLUMNS]


def _pandas_join(pd, tables, path):
    li = tables["lineitem"][["l_orderkey", "l_linenumber", "l_extendedprice"]]
    o = tables["orders"][["o_orderkey", "o_custkey", "o_orderdate"]]
    return li.merge(o, left_on="l_orderkey", right_on="o_orderkey")[_JOIN_COLUMNS]


def _pandas_read_csv(pd, tables, path):
    return pd.read_csv(path, parse_dates=["l_shipdate"])


def _pandas_read_parquet(pd, tables, path):
    return pd.read_parquet(path)


def _pandas_sort(pd, tables, path):
    return tables["lineitem"].sort_values(_SORT_KEYS, ascending=[False, True, True])


def _pandas_topn_per_group(pd, tables, path):
    ranked = tables["lineitem"].sort_values(_SORT_KEYS, ascending=[False, True, True])
    return ranked.groupby("l_suppkey", sort=False).head(TOP_N)[_TOPN_COLUMNS]


# ---- polars -----------------------------------------------------------------


def _polars_groupby_sum(pl, tables, path):
    return tables["lineitem"].lazy().group_by("l_suppkey").agg(pl.col("l_extendedprice").sum().alias("total")).collect()


def _polars_filter_project(pl, tables, path):
    q = tables["lineitem"].lazy().filter((pl.col("l_shipmode") == "AIR") & (pl.col("l_quantity") < 24))
    return q.select(_FILTER_COLUMNS).collect()


def _polars_join(pl, tables, path):
    li = tables["lineitem"].lazy().select(["l_orderkey", "l_linenumber", "l_extendedprice"])
    o = tables["orders"].lazy().select(["o_orderkey", "o_custkey", "o_orderdate"])
    return li.join(o, left_on="l_orderkey", right_on="o_orderkey", how="inner").select(_JOIN_COLUMNS).collect()


def _polars_read_csv(pl, tables, path):
    return pl.read_csv(path, try_parse_dates=True)


def _polars_read_parquet(pl, tables, path):
    return pl.read_parquet(path)


def _polars_sort(pl, tables, path):
    return tables["lineitem"].lazy().sort(_SORT_KEYS, descending=[True, False, False]).collect()


def _polars_topn_per_group(pl, tables, path):
    ranked = tables["lineitem"].lazy().sort(_SORT_KEYS, descending=[True, False, False])
    return ranked.group_by("l_suppkey").head(TOP_N).select(_TOPN_COLUMNS).collect()


# ---- komira -----------------------------------------------------------------

KOMIRA_SQL = {
    "groupby_sum": "SELECT l_suppkey, sum(l_extendedprice) AS total FROM lineitem GROUP BY l_suppkey",
    "filter_project": (
        "SELECT l_orderkey, l_linenumber, l_extendedprice, l_shipdate FROM lineitem"
        " WHERE l_shipmode = 'AIR' AND l_quantity < 24"
    ),
    "join": (
        "SELECT l.l_orderkey, l.l_linenumber, l.l_extendedprice, o.o_custkey, o.o_orderdate"
        " FROM lineitem l JOIN orders o ON l.l_orderkey = o.o_orderkey"
    ),
    # The file's path, quoted as an SQL string, stands for {path}.
    "read_csv": "SELECT * FROM read_csv({path})",
    "read_parquet": "SELECT * FROM read_parquet({path})",
    "sort": "SELECT * FROM lineitem ORDER BY l_extendedprice DESC, l_orderkey, l_linenumber",
    # BETWEEN 1 AND N, where `rn <= N` is refused (komira-ai/komira#2377; the
    # common task's page, python/docs/tasks/47-get-top-n-rows-per-group).
    "topn_per_group": (
        "SELECT l_suppkey, l_orderkey, l_linenumber, l_extendedprice FROM ("
        " SELECT l_suppkey, l_orderkey, l_linenumber, l_extendedprice,"
        " ROW_NUMBER() OVER (PARTITION BY l_suppkey"
        " ORDER BY l_extendedprice DESC, l_orderkey, l_linenumber) AS rn"
        " FROM lineitem) ranked WHERE rn BETWEEN 1 AND {}".format(TOP_N)
    ),
}


def sql_string(text):
    """`text` as an SQL string literal."""
    return "'" + text.replace("'", "''") + "'"


def komira_sql(task_id, path):
    """The statement komira runs for the task `task_id`, reading `path` when
    the task reads a file."""
    return KOMIRA_SQL[task_id].format(path=sql_string(path))


def _komira_query(task_id):
    def run(session, tables, path):
        return session.sql(komira_sql(task_id, path)).to_arrow()

    return run


CODE = {
    "pandas": {
        "filter_project": _pandas_filter_project,
        "groupby_sum": _pandas_groupby_sum,
        "join": _pandas_join,
        "read_csv": _pandas_read_csv,
        "read_parquet": _pandas_read_parquet,
        "sort": _pandas_sort,
        "topn_per_group": _pandas_topn_per_group,
    },
    "polars": {
        "filter_project": _polars_filter_project,
        "groupby_sum": _polars_groupby_sum,
        "join": _polars_join,
        "read_csv": _polars_read_csv,
        "read_parquet": _polars_read_parquet,
        "sort": _polars_sort,
        "topn_per_group": _polars_topn_per_group,
    },
    "komira": {t.id: _komira_query(t.id) for t in TASKS},
}
