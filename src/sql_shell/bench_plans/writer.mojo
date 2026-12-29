# The plan writer's flags and run: every query of the corpus planned by the SQL
# library at placeholder paths, and the files they and the tiny h2o data are
# written to.
#
#   bench_plan_writer --tpch-data DIR --out DIR
#
# `--tpch-data` is a directory holding `tpch/sf1/<table>.parquet` for the
# eight TPC-H tables (the `[data]` of //src/tpch_answers:tpch_sf1): their
# footers give the tables' schemas, nothing else is read from them. `--out`
# receives
#
#   plans/      the directory of plans: `plans.tsv` and `<suite>/<id>.plan`
#   data/       the h2o files the writer generates (`H2O_ROWS` rows, the same
#               generators as the benchmark's staging), under `h2o/`
#   arm_plans/  a directory of plans of its own: three counts over a group-by
#               file of `ARM_ROWS` rows (written under `arm_data/`), which the
#               stored-plan arm's tests run
#
# Each plan is checked before it is written (`verify_plan_paths`): it holds its
# tables' placeholder paths and none of the paths of the files this program
# read or wrote. A query the SQL library refuses is listed in the index with
# its refusal, never dropped. Nothing is run and libkomira is not opened.

from std.os import makedirs
from std.os.path import realpath

from bench_corpus import Query, suite
from bench_data import generate_h2o_groupby_files, generate_h2o_join_files, h2o_groupby_manifest
from bench_plan_index import (
    H2O_GROUPS,
    H2O_ROWS,
    H2O_SEED,
    TableBinding,
    h2o_bindings,
    tables_of,
    tpch_bindings,
)

from .plan_corpus import PlannedQuery, plan_queries, verify_plan_paths, write_plans

comptime PLANS_DIR = "plans"
"""The directory of plans inside the output directory."""
comptime DATA_DIR = "data"
"""The directory of the generated h2o files inside the output directory."""
comptime ARM_PLANS_DIR = "arm_plans"
"""The directory of the three small plans of the stored-plan arm's tests."""
comptime ARM_DATA_DIR = "arm_data"
"""The directory of the tiny h2o group-by file those three plans are made over."""
comptime ARM_ROWS: Int = 1000
"""The rows of the file the three small plans are made over."""
comptime ARM_GROUPS: Int = 10
"""The group count of that file."""


def plan_writer_usage() -> String:
    return String("usage: bench_plan_writer --tpch-data DIR --out DIR\n")


def _queries_of(dataset: String) raises -> List[Query]:
    var out = List[Query]()
    var corpus = suite(String("tpch")).queries.copy()
    corpus.extend(suite(String("h2o")).queries.copy())
    for i in range(len(corpus)):
        if corpus[i].dataset == dataset:
            out.append(corpus[i].copy())
    return out^


def _arm_queries() -> List[Query]:
    """Three counts over the h2o group-by table `x`: all its rows, none above
    the largest `v1`, and those with `v1` of at least 1."""
    var out = List[Query]()
    out.append(Query(String("h2o"), String("all"), String("h2o_groupby"), String("select count(*) as n from x")))
    out.append(Query(String("h2o"), String("none"), String("h2o_groupby"), String("select count(*) as n from x where v1 > 5")))
    out.append(Query(String("h2o"), String("some"), String("h2o_groupby"), String("select count(*) as n from x where v1 >= 1")))
    return out^


def _checked(
    mut planned: List[PlannedQuery], tables: List[TableBinding], machine_paths: List[String]
) raises:
    for i in range(len(planned)):
        if planned[i].entry.refusal:
            continue
        var real = machine_paths.copy()
        for t in range(len(tables)):
            real.append(tables[t].path.copy())
        verify_plan_paths(planned[i].bytes, planned[i].entry.tables, real)


def run_plan_writer(args: List[String]) raises -> String:
    """Parse `args` and write the plans and the h2o data; one line saying what
    was written. Raises on a bad command line or a failed step."""
    var tpch_dir = String("")
    var out_dir = String("")
    var i = 0
    while i < len(args):
        if i + 1 >= len(args):
            raise Error(args[i] + " needs a value\n" + plan_writer_usage())
        if args[i] == "--tpch-data":
            tpch_dir = args[i + 1].copy()
        elif args[i] == "--out":
            out_dir = args[i + 1].copy()
        else:
            raise Error("unknown flag " + args[i] + "\n" + plan_writer_usage())
        i += 2
    if tpch_dir.byte_length() == 0 or out_dir.byte_length() == 0:
        raise Error("--tpch-data and --out are required\n" + plan_writer_usage())
    makedirs(out_dir, exist_ok=True)
    var out_real = String(realpath(out_dir))
    var tpch_real = String(realpath(tpch_dir))
    var data_dir = out_real + String("/") + String(DATA_DIR)
    var plans_dir = out_real + String("/") + String(PLANS_DIR)
    _ = generate_h2o_groupby_files(data_dir, H2O_ROWS, H2O_GROUPS, H2O_SEED)
    _ = generate_h2o_join_files(data_dir, H2O_ROWS, H2O_SEED)
    var machine = List[String]()
    machine.append(out_real.copy())
    machine.append(tpch_real.copy())

    var tpch_tables = tpch_bindings(tpch_real)
    var planned = plan_queries(_queries_of(String("tpch")), tpch_tables)
    _checked(planned, tpch_tables, machine)
    var groupby_tables = h2o_bindings(data_dir, String("h2o_groupby"))
    var groupby = plan_queries(_queries_of(String("h2o_groupby")), groupby_tables)
    _checked(groupby, groupby_tables, machine)
    var join_tables = h2o_bindings(data_dir, String("h2o_join"))
    var join = plan_queries(_queries_of(String("h2o_join")), join_tables)
    _checked(join, join_tables, machine)
    for k in range(len(groupby)):
        planned.append(groupby[k].copy())
    for k in range(len(join)):
        planned.append(join[k].copy())
    var refused = 0
    for k in range(len(planned)):
        if planned[k].entry.refusal:
            refused += 1
    var total = len(planned)
    write_plans(plans_dir, planned^)

    var arm_data = out_real + String("/") + String(ARM_DATA_DIR)
    _ = generate_h2o_groupby_files(arm_data, ARM_ROWS, ARM_GROUPS, H2O_SEED)
    var arm_tables = tables_of(h2o_groupby_manifest(ARM_ROWS, ARM_GROUPS, H2O_SEED), arm_data)
    var arm_planned = plan_queries(_arm_queries(), arm_tables)
    _checked(arm_planned, arm_tables, machine)
    write_plans(out_real + String("/") + String(ARM_PLANS_DIR), arm_planned^)
    return String("planned ") + String(total - refused) + String(" queries, listed ") + String(refused) + String(" refused, of ") + String(total)
