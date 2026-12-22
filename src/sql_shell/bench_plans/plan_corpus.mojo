# The stored plans of the corpus: each query bound and encoded by the SQL
# library (`sql_shell.plan_statement`), nothing run.
#
# A plan is made over tables registered at placeholder paths
# (`bench_runner.placeholder_path`), one per table name, whatever the files are
# and wherever they will be. The catalog (`catalog_over`) holds each table at
# its placeholder with the schema of the real file's footer; the footer reader
# the binder asks (`PlaceholderFooters`) answers a placeholder path from the
# real file, so the null counts the binder reads (to keep or drop a NOT IN
# subquery's run-time NULL checks) are the file's own. The datasets of the
# corpus hold no NULL at any scale, so a plan made over the small files is the
# plan of the large ones.
#
# `write_plans` writes the directory `bench_runner.StoredPlanArm` reads:
# `<suite>/<id>.plan` for each query planned and `plans.tsv`, one line per
# query in byte order of its key. `verify_plan_paths` is the check that a plan
# holds its tables at placeholder paths and no path of the machine that made it.

from std.os import makedirs
from std.pathlib import Path

from arrow.schema import Schema
from bench_corpus import Query
from bench_data import h2o_groupby_manifest, h2o_join_manifest, tpch_manifest
from bench_runner import (
    PLAN_INDEX_FILE,
    PlanIndexEntry,
    TableBinding,
    format_plan_index,
    holds_placeholder,
    placeholder_path,
    placeholder_root,
    plan_file_of,
    tables_of,
)
from parquet_footers.parquet_footers import ParquetFooters
from scan_source.parquet_source import ParquetSource
from sql.sql_bind_parquet import SqlParquetFooters
from sql.sql_catalog import SqlCatalog
from sql_shell import ShellPlan, plan_statement

comptime H2O_ROWS: Int = 20_000
"""The rows of the h2o group-by table and of the join's x and big tables."""
comptime H2O_GROUPS: Int = 100
"""The group count of the h2o group-by table."""
comptime H2O_SEED: UInt64 = 1
"""The seed of the h2o generators."""


def tpch_bindings(data_dir: String) raises -> List[TableBinding]:
    """The eight TPC-H tables of scale factor 1 under `data_dir`
    (`data_dir/tpch/sf1/<table>.parquet`)."""
    return tables_of(tpch_manifest(1), data_dir)


def h2o_bindings(data_dir: String, dataset: String) raises -> List[TableBinding]:
    """The tables of the h2o dataset `dataset` (`h2o_groupby` or `h2o_join`)
    the writer generates under `data_dir`."""
    if dataset == String("h2o_groupby"):
        return tables_of(h2o_groupby_manifest(H2O_ROWS, H2O_GROUPS, H2O_SEED), data_dir)
    if dataset == String("h2o_join"):
        return tables_of(h2o_join_manifest(H2O_ROWS, H2O_SEED), data_dir)
    raise Error("no h2o dataset " + dataset)


struct PlaceholderFooters(SqlParquetFooters, Copyable, Movable):
    """The footer reader of the binder over placeholder paths: a path that is a
    table's placeholder is read as that table's real file; any other path is
    refused by name, so a plan can name no file of its own."""

    var _real: ParquetFooters
    var _holders: List[String]
    var _files: List[String]

    def __init__(out self, tables: List[TableBinding]):
        self._real = ParquetFooters()
        self._holders = List[String]()
        self._files = List[String]()
        for i in range(len(tables)):
            self._holders.append(placeholder_path(tables[i].name))
            self._files.append(tables[i].path.copy())

    def _file_of(self, path: String) raises -> String:
        for i in range(len(self._holders)):
            if self._holders[i] == path:
                return self._files[i].copy()
        raise Error("a stored plan reads only its tables, and " + path + " is not one")

    def footer_schema(self, path: String) raises -> Schema:
        return self._real.footer_schema(self._file_of(path))

    def column_null_count(self, path: String, column: String) raises -> Optional[Int]:
        return self._real.column_null_count(self._file_of(path), column)

    def parquet_relation(self, path: String, hive_partitioning: UInt8) raises -> ParquetSource:
        raise Error("a stored plan reads only its tables, and read_parquet('" + path + "') is not one")


def catalog_over(tables: List[TableBinding], footers: PlaceholderFooters) raises -> SqlCatalog:
    """A catalog holding each of `tables` at its placeholder path with the
    schema of its real file's footer."""
    var catalog = SqlCatalog()
    for i in range(len(tables)):
        var holder = placeholder_path(tables[i].name)
        catalog.add_parquet(tables[i].name, holder, footers.footer_schema(holder))
    return catalog^


struct PlannedQuery(Copyable, Movable):
    """One query of the corpus as the SQL library left it: its index line and,
    when it was planned, the plan's bytes (empty for a refusal)."""

    var entry: PlanIndexEntry
    var bytes: List[UInt8]

    def __init__(out self, var entry: PlanIndexEntry, var bytes: List[UInt8]):
        self.entry = entry^
        self.bytes = bytes^


def plan_queries(queries: List[Query], tables: List[TableBinding]) raises -> List[PlannedQuery]:
    """Each of `queries` bound and encoded over `tables` at their placeholder
    paths. A query the SQL library refuses is a `PlannedQuery` whose entry holds
    the refusal, `<step>: <reason>`; it is never left out. The tables a plan
    reads are those whose placeholder it holds."""
    var footers = PlaceholderFooters(tables)
    var catalog = catalog_over(tables, footers)
    var out = List[PlannedQuery]()
    for i in range(len(queries)):
        ref q = queries[i]
        var plan = ShellPlan(List[UInt8](), False)
        var refused = String("")
        try:
            plan = plan_statement(q.text, catalog, footers)
        except refusal:
            refused = String(refusal.message)
        if refused.byte_length() > 0:
            out.append(PlannedQuery(PlanIndexEntry(q.key(), q.sha256(), refused^), List[UInt8]()))
            continue
        var read = List[String]()
        for t in range(len(tables)):
            if holds_placeholder(plan.bytes, tables[t].name):
                read.append(tables[t].name.copy())
        if len(read) == 0:
            raise Error("the plan of " + q.key() + " reads no table")
        sort_names(read)
        out.append(PlannedQuery(PlanIndexEntry(q.key(), q.sha256(), read^), plan.bytes.copy()))
    return out^


def sort_names(mut names: List[String]):
    """`names` in byte order."""
    for i in range(1, len(names)):
        var j = i
        while j > 0 and names[j] < names[j - 1]:
            var held = names[j].copy()
            names[j] = names[j - 1].copy()
            names[j - 1] = held^
            j -= 1


def _dir_of(path: String) -> String:
    var slash = path.rfind("/")
    return String(path[byte=0:slash])


def write_plans(out_dir: String, var planned: List[PlannedQuery]) raises:
    """Write `<suite>/<id>.plan` for each planned query and `plans.tsv`, its
    lines in byte order of the key. Raises when a file is already there: a
    directory of plans is made once."""
    var order = List[Int]()
    for i in range(len(planned)):
        var at = len(order)
        for j in range(len(order)):
            if planned[i].entry.key < planned[order[j]].entry.key:
                at = j
                break
        order.insert(at, i)
    var entries = List[PlanIndexEntry]()
    for k in range(len(order)):
        ref p = planned[order[k]]
        entries.append(p.entry.copy())
        if p.entry.refusal:
            continue
        var file = plan_file_of(out_dir, p.entry.key)
        makedirs(_dir_of(file), exist_ok=True)
        if Path(file).exists():
            raise Error(file + " exists; a directory of plans is made once")
        Path(file).write_bytes(Span(p.bytes))
    var index = out_dir + String("/") + String(PLAN_INDEX_FILE)
    makedirs(out_dir, exist_ok=True)
    if Path(index).exists():
        raise Error(index + " exists; a directory of plans is made once")
    Path(index).write_text(format_plan_index(entries))


def verify_plan_paths(plan: List[UInt8], tables: List[String], real_paths: List[String]) raises:
    """Raise unless `plan` holds the placeholder of each of `tables`, every
    occurrence of the placeholder root in it starts the placeholder of one of
    them, and it holds none of `real_paths` (the paths of the machine that
    made it)."""
    for t in range(len(tables)):
        if not holds_placeholder(plan, tables[t]):
            raise Error("the plan holds no placeholder for table " + tables[t])
    var expected = 0
    for t in range(len(tables)):
        expected += _count(plan, placeholder_path(tables[t]))
    if _count(plan, placeholder_root()) != expected:
        raise Error("the plan holds a path under the placeholder root that is not a placeholder of its tables")
    for r in range(len(real_paths)):
        if _count(plan, real_paths[r]) > 0:
            raise Error("the plan holds the path " + real_paths[r] + " of the machine that made it")


def _count(hay: List[UInt8], needle: String) -> Int:
    var n = needle.as_bytes()
    var found = 0
    var i = 0
    while i + len(n) <= len(hay):
        var j = 0
        while j < len(n) and hay[i + j] == n[j]:
            j += 1
        if j == len(n):
            found += 1
            i += len(n)
        else:
            i += 1
    return found
