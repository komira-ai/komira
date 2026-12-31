# The plan writer over tiny h2o files generated in the test's scratch
# directory: queries of the corpus planned by the SQL library at placeholder
# paths, and the directory of plans written from them. No engine runs.
#
# What each test proves:
# - test_the_index_lists_each_query_in_byte_order_with_its_digest_and_tables:
#   three group-by queries given out of order are written as `plans.tsv` lines
#   in byte order of their keys (`h2o/q1`, `h2o/q10`, `h2o/q2`), each with the
#   sha256 of its text and the table `x`, and one `.plan` file each.
# - test_a_join_lists_only_the_tables_its_plan_reads: a join of `x` and `small`
#   lists those two of the four join tables, in byte order, and a join of `x`
#   and `medium` lists `medium` and `x`.
# - test_a_refused_query_is_listed_with_its_refusal_and_has_no_plan: a query
#   over a column the table lacks is a line with an empty third column and the
#   binder's refusal in the fourth, and no plan file.
# - test_a_plan_holds_the_placeholder_path_and_no_path_of_the_machine: the
#   decoded plan scans exactly the placeholder path of `x`, and the bytes hold
#   neither the data directory nor the file's path.
# - test_the_check_of_a_plans_paths_names_what_is_wrong: a plan with a real
#   path appended, a plan without the placeholder of a named table and a plan
#   with a path under the placeholder root that is no table's are each refused
#   with their message.
# - test_the_footers_answer_a_placeholder_from_its_file_and_no_other_path: the
#   schema and a null count of a placeholder are the real file's, and any other
#   path is refused by name.
# - test_a_directory_of_plans_is_made_once: writing the same plans again raises
#   naming the first plan file that exists.
# - test_the_program_refuses_a_bad_command_line_by_name: an unknown flag, a flag
#   with no value and a missing required flag, each with the usage.

from std.os import makedirs
from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from bench_corpus import Query, find_query
from bench_data import generate_h2o_groupby_files, generate_h2o_join_files, h2o_groupby_manifest, h2o_join_manifest
from bench_plan_index import TableBinding, placeholder_path, placeholder_root, tables_of
from bench_plans import (
    PlaceholderFooters,
    plan_queries,
    plan_writer_usage,
    run_plan_writer,
    verify_plan_paths,
    write_plans,
)
from parquet_footers.parquet_footers import ParquetFooters
from plan_wire import plan_from_bytes
from runtime_paths import test_tmpdir

comptime _ROWS = 200
comptime _GROUPS = 10
comptime _SEED: UInt64 = 1


def _groupby(name: String) raises -> List[TableBinding]:
    var dir = test_tmpdir() + "/" + name
    makedirs(dir, exist_ok=True)
    _ = generate_h2o_groupby_files(dir + "/data", _ROWS, _GROUPS, _SEED)
    return tables_of(h2o_groupby_manifest(_ROWS, _GROUPS, _SEED), dir + "/data")


def _join(name: String) raises -> List[TableBinding]:
    var dir = test_tmpdir() + "/" + name
    makedirs(dir, exist_ok=True)
    _ = generate_h2o_join_files(dir + "/data", _ROWS, _SEED)
    return tables_of(h2o_join_manifest(_ROWS, _SEED), dir + "/data")


def _queries(keys: List[String]) raises -> List[Query]:
    var out = List[Query]()
    for i in range(len(keys)):
        out.append(find_query(keys[i]))
    return out^


def test_the_index_lists_each_query_in_byte_order_with_its_digest_and_tables() raises:
    var tables = _groupby(String("writer_order"))
    var keys = List[String]()
    keys.append(String("h2o/q2"))
    keys.append(String("h2o/q10"))
    keys.append(String("h2o/q1"))
    var planned = plan_queries(_queries(keys), tables)
    var plans = test_tmpdir() + "/writer_order/plans"
    write_plans(plans, planned^)
    var expected = String("")
    for key in ["h2o/q1", "h2o/q10", "h2o/q2"]:
        expected += String(key) + "\t" + find_query(String(key)).sha256() + "\tx\n"
    assert_equal(Path(plans + "/plans.tsv").read_text(), expected)
    for key in ["h2o/q1", "h2o/q10", "h2o/q2"]:
        assert_true(Path(plans + "/" + String(key) + ".plan").exists())


def test_a_join_lists_only_the_tables_its_plan_reads() raises:
    # The shape of the corpus's j1 and j2 with the columns of `x` named: the
    # SQL library refuses `x.*` beside other items by name.
    var tables = _join(String("writer_join"))
    var small = Query(
        String("h2o"),
        String("js"),
        String("h2o_join"),
        String("select x.id1, small.id4 as small_id4, v2 from x inner join small using (id1)"),
    )
    var medium = Query(
        String("h2o"),
        String("jm"),
        String("h2o_join"),
        String("select x.id2, medium.id5 as medium_id5, v2 from x inner join medium using (id2)"),
    )
    var queries = List[Query]()
    queries.append(medium.copy())
    queries.append(small.copy())
    var planned = plan_queries(queries, tables)
    var plans = test_tmpdir() + "/writer_join/plans"
    write_plans(plans, planned^)
    assert_equal(
        Path(plans + "/plans.tsv").read_text(),
        String("h2o/jm\t") + medium.sha256() + "\tmedium,x\n" + "h2o/js\t" + small.sha256() + "\tsmall,x\n",
    )


def test_a_refused_query_is_listed_with_its_refusal_and_has_no_plan() raises:
    var tables = _groupby(String("writer_refused"))
    var bad = Query(String("h2o"), String("bad"), String("h2o_groupby"), String("select no_such_column from x"))
    var queries = List[Query]()
    queries.append(bad.copy())
    var planned = plan_queries(queries, tables)
    assert_equal(len(planned), 1)
    assert_true(Bool(planned[0].entry.refusal))
    var refusal = planned[0].entry.refusal.value().copy()
    assert_true(refusal.startswith("bind: "), refusal)
    assert_true(refusal.find("unknown column 'no_such_column'").or_else(-1) >= 0, refusal)
    assert_true(refusal.find("\n").or_else(-1) < 0, refusal)
    var plans = test_tmpdir() + "/writer_refused/plans"
    write_plans(plans, planned^)
    var index = Path(plans + "/plans.tsv").read_text()
    # The index holds the refusal word for word: the whole line.
    assert_equal(index, String("h2o/bad\t") + bad.sha256() + "\t\t" + refusal + "\n")
    assert_false(Path(plans + "/h2o/bad.plan").exists())


def test_a_plan_holds_the_placeholder_path_and_no_path_of_the_machine() raises:
    var tables = _groupby(String("writer_paths"))
    var keys = List[String]()
    keys.append(String("h2o/q1"))
    var planned = plan_queries(_queries(keys), tables)
    ref bytes = planned[0].bytes
    var shown = String(plan_from_bytes(bytes.copy()))
    var scan = String('Scan(path="') + placeholder_path(String("x")) + String('"')
    assert_true(shown.find(scan).or_else(-1) >= 0)
    assert_equal(len(shown.split('Scan(path="')), 2)
    var real = List[String]()
    real.append(test_tmpdir() + "/writer_paths")
    real.append(tables[0].path.copy())
    var read = List[String]()
    read.append(String("x"))
    verify_plan_paths(bytes, read, real)
    assert_true(placeholder_root().byte_length() >= 1024)


def test_the_check_of_a_plans_paths_names_what_is_wrong() raises:
    var tables = _groupby(String("writer_check"))
    var keys = List[String]()
    keys.append(String("h2o/q1"))
    var planned = plan_queries(_queries(keys), tables)
    var read = List[String]()
    read.append(String("x"))
    var none = List[String]()

    var leaked = planned[0].bytes.copy()
    for b in tables[0].path.as_bytes():
        leaked.append(b)
    var real = List[String]()
    real.append(tables[0].path.copy())
    with assert_raises(contains="the plan holds the path " + tables[0].path + " of the machine that made it"):
        verify_plan_paths(leaked, read, real)

    var other = List[String]()
    other.append(String("small"))
    with assert_raises(contains="the plan holds no placeholder for table small"):
        verify_plan_paths(planned[0].bytes, other, none)

    var stray = planned[0].bytes.copy()
    for b in (placeholder_root() + "/other.parquet").as_bytes():
        stray.append(b)
    with assert_raises(
        contains="the plan holds a path under the placeholder root that is not a placeholder of its tables"
    ):
        verify_plan_paths(stray, read, none)


def test_the_footers_answer_a_placeholder_from_its_file_and_no_other_path() raises:
    var tables = _groupby(String("writer_footers"))
    var footers = PlaceholderFooters(tables)
    var direct = ParquetFooters()
    var holder = placeholder_path(String("x"))
    var got = footers.footer_schema(holder)
    var want = direct.footer_schema(tables[0].path)
    assert_equal(got.num_columns(), want.num_columns())
    for i in range(want.num_columns()):
        assert_equal(got.field_name(i), want.field_name(i))
    var nulls = footers.column_null_count(holder, String("v1"))
    assert_true(Bool(nulls))
    assert_equal(nulls.value(), 0)
    with assert_raises(contains="a stored plan reads only its tables, and " + tables[0].path + " is not one"):
        _ = footers.footer_schema(tables[0].path)
    with assert_raises(contains="a stored plan reads only its tables, and read_parquet('" + holder + "x') is not one"):
        _ = footers.parquet_relation(holder + "x", UInt8(0))


def test_a_directory_of_plans_is_made_once() raises:
    var tables = _groupby(String("writer_once"))
    var keys = List[String]()
    keys.append(String("h2o/q1"))
    var plans = test_tmpdir() + "/writer_once/plans"
    write_plans(plans, plan_queries(_queries(keys), tables))
    with assert_raises(contains=plans + "/h2o/q1.plan exists; a directory of plans is made once"):
        write_plans(plans, plan_queries(_queries(keys), tables))


def test_the_program_refuses_a_bad_command_line_by_name() raises:
    var usage = plan_writer_usage()
    var bogus = List[String]()
    bogus.append(String("--bogus"))
    bogus.append(String("1"))
    with assert_raises(contains="unknown flag --bogus\n" + usage):
        _ = run_plan_writer(bogus)
    var dangling = List[String]()
    dangling.append(String("--out"))
    with assert_raises(contains="--out needs a value\n" + usage):
        _ = run_plan_writer(dangling)
    with assert_raises(contains="--tpch-data and --out are required\n" + usage):
        _ = run_plan_writer(List[String]())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
