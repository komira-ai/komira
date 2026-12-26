# The examples of README.md, run as tests: each test is the body of one of its
# ```mojo blocks, and its imports are the block's.
#
# What each test proves:
# - test_planning_writing_and_checking_the_paths_of_the_readme: over tiny h2o
#   files, the footers answer a placeholder from its file and refuse any other
#   path by name, a corpus query is planned and a query over a missing column is
#   kept as a refusal with no bytes, the plan passes the path check and fails it
#   once a path of the machine is appended, and the written directory holds the
#   plan, the index with the refusal first in byte order, no plan for the
#   refused query, and cannot be written twice (the first example).
# - test_the_tables_of_the_datasets_and_the_two_programs_of_the_readme: the h2o
#   and TPC-H tables of a directory and the refusal of an unknown dataset, the
#   plan writer's refusals with its usage, and the answers program's refusal of
#   no flags and of an output file that exists, which stays as it was (the
#   second example).

from std.os import makedirs
from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_raises, assert_true

from bench_corpus import Query, find_query
from bench_data import generate_h2o_groupby_files, h2o_groupby_manifest
from bench_plans import (
    H2O_GROUPS,
    H2O_ROWS,
    H2O_SEED,
    PlaceholderFooters,
    catalog_over,
    h2o_bindings,
    plan_queries,
    plan_writer_usage,
    run_h2o_answers,
    run_plan_writer,
    tpch_bindings,
    verify_plan_paths,
    write_plans,
)
from bench_runner import tables_of
from runtime_paths import test_tmpdir


def test_planning_writing_and_checking_the_paths_of_the_readme() raises:
    # Tiny h2o files in a scratch directory: 200 rows, 10 groups, seed 1.
    var dir = test_tmpdir() + "/readme_plan_queries"
    makedirs(dir, exist_ok=True)
    _ = generate_h2o_groupby_files(dir + "/data", 200, 10, UInt64(1))
    var tables = tables_of(h2o_groupby_manifest(200, 10, UInt64(1)), dir + "/data")

    # The footers answer the placeholder of `x` from its file; the catalog holds it.
    var footers = PlaceholderFooters(tables)
    var catalog = catalog_over(tables, footers)
    assert_true(catalog.has(String("x")))
    with assert_raises(contains="a stored plan reads only its tables, and " + tables[0].path + " is not one"):
        _ = footers.footer_schema(tables[0].path)

    # One query of the corpus and one the SQL library refuses.
    var queries = List[Query]()
    queries.append(find_query(String("h2o/q1")))
    queries.append(Query(String("h2o"), String("bad"), String("h2o_groupby"), String("select no_such_column from x")))
    var planned = plan_queries(queries, tables)
    assert_equal(len(planned), 2)
    assert_equal(planned[0].entry.key, String("h2o/q1"))
    assert_true(len(planned[0].bytes) > 0)
    assert_true(Bool(planned[1].entry.refusal))
    assert_equal(len(planned[1].bytes), 0)

    # The plan holds the placeholder of `x` and no path of this machine.
    var read = List[String]()
    read.append(String("x"))
    var machine = List[String]()
    machine.append(tables[0].path.copy())
    verify_plan_paths(planned[0].bytes, read, machine)
    var leaked = planned[0].bytes.copy()
    for b in tables[0].path.as_bytes():
        leaked.append(b)
    with assert_raises(contains="of the machine that made it"):
        verify_plan_paths(leaked, read, machine)

    # The directory: the index in byte order of the key, the refused query with no plan file.
    var plans = dir + "/plans"
    write_plans(plans, planned^)
    assert_true(Path(plans + "/h2o/q1.plan").exists())
    assert_true(not Path(plans + "/h2o/bad.plan").exists())
    var index = Path(plans + "/plans.tsv").read_text()
    assert_true(index.startswith("h2o/bad\t"))
    with assert_raises(contains="a directory of plans is made once"):
        write_plans(plans, plan_queries(queries, tables))


def test_the_tables_of_the_datasets_and_the_two_programs_of_the_readme() raises:
    # The tables of the datasets over a directory.
    assert_equal(H2O_ROWS, 20_000)
    assert_equal(H2O_GROUPS, 100)
    assert_equal(H2O_SEED, UInt64(1))
    var groupby = h2o_bindings(String("data"), String("h2o_groupby"))
    assert_equal(len(groupby), 1)
    assert_equal(groupby[0].name, String("x"))
    assert_equal(len(tpch_bindings(String("data"))), 8)
    with assert_raises(contains="no h2o dataset nope"):
        _ = h2o_bindings(String("data"), String("nope"))

    # The plan writer refuses a bad command line with the usage.
    var bogus = List[String]()
    bogus.append(String("--bogus"))
    bogus.append(String("1"))
    with assert_raises(contains="unknown flag --bogus\n" + plan_writer_usage()):
        _ = run_plan_writer(bogus)
    with assert_raises(contains="--tpch-data and --out are required\n" + plan_writer_usage()):
        _ = run_plan_writer(List[String]())

    # The answers program refuses a missing flag, and never replaces a file.
    with assert_raises(contains="usage: bench_h2o_answers --duckdb FILE --data-dir DIR --out FILE"):
        _ = run_h2o_answers(List[String]())
    var out = test_tmpdir() + "/readme_answers.txt"
    Path(out).write_text(String("kept"))
    var args = List[String]()
    for word in ["--duckdb", "d", "--data-dir", "e", "--out", out]:
        args.append(String(word))
    with assert_raises(contains=out + " exists; it is never overwritten"):
        _ = run_h2o_answers(args)
    assert_equal(Path(out).read_text(), String("kept"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
