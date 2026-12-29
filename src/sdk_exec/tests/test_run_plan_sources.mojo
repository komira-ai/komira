# =============================================================================
# run_plan over every kind of source: files, trees, Iceberg tables, no FROM
# =============================================================================
#
# Covers: run_plan and run_plan_with (engine_plan) of plans bound from SQL on
# an authoring context and run on a second context, over each kind of source
# the engine lowers: a CSV file read with read_csv (typed columns, a file with
# no header line whose columns are column0, column1, ..., and a gzip copy of
# a file); a Hive tree of Parquet files whose directory keys are columns, used
# as a filter and as a group key; a glob and a brace glob over several files;
# a registered directory whose file is replaced by one of another schema
# (refused at lower, naming the file); an Iceberg table registered with
# register_iceberg_table or read by iceberg_scan (schema, no rows, a filter, a
# join with a Parquet table) and the refusals of its registration; a plan with
# no FROM (the binder's one-row relation, held as a resident batch); a plan
# that scans an in-memory source of two batches and of none; generate_series
# in FROM; a DATE shifted by an INTERVAL and by an integer; make_date over
# columns, refused at execute on a row out of range; a UNION ALL, a star with
# EXCLUDE and an expression beside an aggregate.
#
# Each plan is bound from SQL on one context (`plan_from_sql`, which is not the
# SQL door and counts nothing) and run by `run_plan` on a second context. Every
# file is written by the test under `test_tmpdir()` with a name that starts
# with this file's stem, and the expected answers are computed here from the
# rows written, never from the engine.
#
# What each test proves:
#   * test_read_csv_types_its_columns_and_filters_and_groups: a CSV file of an
#     integer, a double, a date and a text column is read with those types; a
#     filter keeps the matching rows with their exact values; a GROUP BY the
#     text column answers each group's count, minimum, maximum and double sum.
#   * test_a_csv_with_no_header_names_its_columns_column0_on: with header =
#     false the columns are column0, column1 and column2, a quoted comma and
#     doubled quotes are kept, and the third column is a double.
#   * test_a_gzip_csv_is_read_by_its_extension: a `.csv.gz` file answers the
#     rows of the same text uncompressed.
#   * test_a_hive_tree_projects_its_keys_after_the_data_columns: the keys of
#     tag=<text>/yr=<int> directories are columns after the data column, in
#     name order, with each file's values.
#   * test_a_hive_key_filters_and_groups: a filter on a key keeps that
#     partition's rows; a key alone and a GROUP BY a key answer the counts.
#   * test_a_glob_and_a_brace_glob_read_the_files_they_match: read_parquet of a
#     `*` glob and of a `{a,b}` glob, run with an opener, answer the matched
#     files' rows only.
#   * test_a_replaced_file_is_refused_at_lower_naming_it: a registered
#     directory whose file is replaced by one with another schema after the
#     plan is bound is refused at `lower` naming the file; the replaced file
#     with the same schema is read as it is now.
#   * test_an_iceberg_table_has_its_schema_and_no_rows: a registered table with
#     no snapshot answers its three columns in schema order with their types
#     and no row, under a projection, a filter and count(*), and an
#     `iceberg_scan` of its directory answers the same.
#   * test_an_iceberg_table_joins_a_parquet_table: the join of a five-row
#     Parquet table with an Iceberg table answers no row, on either side.
#   * test_iceberg_registration_refusals_register_nothing: an unknown table, an
#     s3 location and a file URI with a host are refused by exact message and
#     add no name to the catalog; allow_moved_paths reaches the binding.
#   * test_a_from_less_plan_runs_on_its_resident_batch: SELECT 1 AS n is one
#     INT32 row, 7 / 2 is the DOUBLE 3.5, count(*) is the BIGINT 1 and a false
#     WHERE is no row with the column kept.
#   * test_an_in_memory_scan_of_two_batches_is_read_whole: a scan of a source of
#     batches of 2 and 3 rows answers all five rows; a source of none answers
#     no row with its schema.
#   * test_generate_series_in_from_answers_its_values: integer series, with a
#     step and downwards, a range that stops before its bound, an aggregate
#     over a series and a DATE series by day answering TIMESTAMP values.
#   * test_a_date_shifted_by_an_interval_or_an_integer: a month added to a
#     January 31 clamps to February 29 and answers a TIMESTAMP, an integer
#     added answers a DATE, and a NULL date stays NULL.
#   * test_make_date_over_columns_answers_and_refuses_at_execute: valid rows
#     give their day numbers, a NULL argument gives NULL, and a row that is
#     out of range is refused at `execute` with `make_date: Date out of range`.
#   * test_union_all_orders_limits_and_repeats_a_branch: a UNION ALL under
#     ORDER BY and LIMIT answers the smallest rows of both branches; the same
#     branch twice doubles a count.
#   * test_star_exclude_drops_the_named_column: `SELECT * EXCLUDE (b)` keeps the
#     other columns in order.
#   * test_an_expression_beside_an_aggregate: a difference of two aggregates and
#     an aggregate plus a constant, per group of an expression key.
from std.memory import ArcPointer
from std.os import makedirs, remove
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.schema import (
    Field,
    RecordBatch,
    RecordBatchBuilder,
    Schema,
    SchemaBuilder,
)
from arrow.string_array import StringArray
from compression.compression_codecs import Gzip
from containers.slab import Slab
from iceberg_catalog import StorageBasedCatalog
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from pipeline_exec.source_parquet import LocalOnlyScanFs
from plan_ir.logical_plan import LogicalPlan
from runtime_paths import test_tmpdir
from scan_source.in_memory_source import InMemorySource
from scan_source.source_variant import SourceVariant
from sdk_exec.engine_catalog import register_parquet
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_iceberg import register_iceberg_table
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_plan import (
    STEP_EXECUTE,
    STEP_LOWER,
    run_plan,
    run_plan_with,
)
from sql.sql_frontend import plan_from_sql

comptime _STEM = "test_run_plan_sources"

# Days since the epoch of 2028-01-01 and of 2029-01-01.
comptime _JAN_1_2028 = 21184
comptime _JAN_1_2029 = 21550

comptime _ICEBERG_METADATA: String = (
    '{\n'
    '  "format-version": 2,\n'
    '  "table-uuid": "7d3c2f6e-0000-4000-8000-000000000002",\n'
    '  "location": "file:///warehouse/db/orders",\n'
    '  "last-sequence-number": 0,\n'
    '  "last-updated-ms": 1790000000000,\n'
    '  "last-column-id": 3,\n'
    '  "current-schema-id": 0,\n'
    '  "schemas": [{"type": "struct", "schema-id": 0, "fields": [\n'
    '    {"id": 1, "name": "id", "required": true, "type": "long"},\n'
    '    {"id": 2, "name": "name", "required": false, "type": "string"},\n'
    '    {"id": 3, "name": "amount", "required": false, "type": "double"}]}],\n'
    '  "default-spec-id": 0,\n'
    '  "partition-specs": [{"spec-id": 0, "fields": []}],\n'
    '  "last-partition-id": 999,\n'
    '  "default-sort-order-id": 0,\n'
    '  "sort-orders": [{"order-id": 0, "fields": []}],\n'
    '  "properties": {},\n'
    '  "current-snapshot-id": -1,\n'
    '  "snapshots": [],\n'
    '  "snapshot-log": [],\n'
    '  "metadata-log": []\n'
    '}\n'
)


def _options() -> EngineOptions:
    return EngineOptions(worker_count=2)


def _dir(name: String) raises -> String:
    """A directory of its own under the scratch directory, made."""
    var dir = test_tmpdir() + "/" + String(_STEM) + "_" + name
    makedirs(dir, exist_ok=True)
    return dir^


def _write_text(path: String, text: String) raises:
    var fh = open(path, "w")
    fh.write(text)
    fh.close()


def _write_bytes(path: String, bytes: List[UInt8]) raises:
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh.close()


def _i64_array(values: List[Int]) raises -> PrimitiveArray[DType.int64]:
    var arr = PrimitiveArray[DType.int64].allocate(len(values))
    for i in range(len(values)):
        arr.set(i, Int64(values[i]))
    return arr^


def _i64_schema(name: String) -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field(name, ArrowType.INT64, False))
    return sb.build()


def _i64_batch(name: String, values: List[Int]) raises -> RecordBatch:
    var rbb = RecordBatchBuilder()
    rbb.add_column(Column.from_primitive[DType.int64](_i64_array(values)))
    return rbb.build(_i64_schema(name))


def _write_i64_parquet(path: String, name: String, values: List[Int]) raises:
    """A Parquet file at `path` of one INT64 column `name` holding `values`."""
    _write_bytes(
        path,
        write_record_batch_to_parquet_bytes(
            _i64_batch(name, values), max_rows_per_rg=3
        ),
    )


def _write_two_column_parquet(path: String, values: List[Int]) raises:
    """A Parquet file of INT64 `id` holding `values` and INT64 `extra` of 0."""
    var sb = SchemaBuilder()
    var rbb = RecordBatchBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    rbb.add_column(Column.from_primitive[DType.int64](_i64_array(values)))
    var zeros = List[Int]()
    for _ in range(len(values)):
        zeros.append(0)
    sb.add_field(Field("extra", ArrowType.INT64, False))
    rbb.add_column(Column.from_primitive[DType.int64](_i64_array(zeros)))
    _write_bytes(
        path, write_record_batch_to_parquet_bytes(rbb.build(sb.build()))
    )


def _plan(ctx: EngineContext, sql: String) raises -> LogicalPlan:
    return plan_from_sql(sql, ctx.catalog, ctx.footers)


def _answer(mut ctx: EngineContext, var plan: LogicalPlan) raises -> RecordBatch:
    """The one batch `run_plan` answers; raises on a refusal."""
    var out = run_plan(ctx, plan^)
    if out.refusal:
        ref r = out.refusal.value()
        raise Error("refused at " + r.step + ": " + r.reason)
    assert_equal(len(out.batches), 1)
    return out.batches.pop(0)


def _fresh_answer(sql: String) raises -> RecordBatch:
    """`sql` bound on one context and run on a fresh one (no table)."""
    var authoring = EngineContext(_options())
    var plan = _plan(authoring, sql)
    var fresh = EngineContext(_options())
    return _answer(fresh, plan^)


def _refusal_of(mut ctx: EngineContext, var plan: LogicalPlan) raises -> List[String]:
    """The step and reason of the refusal `run_plan` answers; fails when the
    plan ran."""
    var out = run_plan(ctx, plan^)
    assert_false(out.ok(), "the plan ran")
    var r = List[String]()
    r.append(String(out.refusal.value().step))
    r.append(String(out.refusal.value().reason))
    return r^


def _ints(ref batch: RecordBatch, col: Int) raises -> List[Int]:
    var r = List[Int]()
    var a = batch.column_at(col).as_primitive[DType.int64]()
    for i in range(batch.num_rows()):
        r.append(Int(a.get(i)))
    return r^


def _days(ref batch: RecordBatch, col: Int) raises -> List[Int]:
    var r = List[Int]()
    var a = batch.column_at(col).as_primitive[DType.int32]()
    for i in range(batch.num_rows()):
        r.append(Int(a.get(i)))
    return r^


def _floats(ref batch: RecordBatch, col: Int) raises -> List[Float64]:
    var r = List[Float64]()
    var a = batch.column_at(col).as_primitive[DType.float64]()
    for i in range(batch.num_rows()):
        r.append(a.get(i))
    return r^


def _strs(ref batch: RecordBatch, col: Int) raises -> List[String]:
    var r = List[String]()
    var a = batch.column_at(col).as_string()
    for i in range(batch.num_rows()):
        r.append(String(a.get(i)))
    return r^


def _expect_ints(got: List[Int], want: List[Int], what: String) raises:
    assert_equal(len(got), len(want), what + ": row count")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + ": row " + String(i))


def _expect_strs(got: List[String], want: List[String], what: String) raises:
    assert_equal(len(got), len(want), what + ": row count")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + ": row " + String(i))


def _expect_floats(got: List[Float64], want: List[Float64], what: String) raises:
    assert_equal(len(got), len(want), what + ": row count")
    for i in range(len(want)):
        assert_equal(got[i], want[i], what + ": row " + String(i))


def _count_of(sql: String) raises -> Int:
    var batch = _fresh_answer(sql)
    assert_equal(batch.num_rows(), 1, sql)
    return _ints(batch, 0)[0]


# ---------------------------------------------------------------------------
# CSV
# ---------------------------------------------------------------------------

comptime _TYPED_CSV: String = (
    "id,qty,price,day,name\n"
    "1,12,1.5,2028-03-01,apple\n"
    "2,7,2.5,2028-03-05,pear\n"
    "3,30,0.25,2028-04-01,apple\n"
    "4,45,3.75,2028-04-12,fig\n"
    "5,8,12.0,2028-05-01,pear\n"
)


def test_read_csv_types_its_columns_and_filters_and_groups() raises:
    var path = _dir("csv") + "/typed.csv"
    _write_text(path, String(_TYPED_CSV))
    var rows = _fresh_answer(
        "select id, qty, price, day, name from read_csv('" + path
        + "') where qty >= 12 order by id"
    )
    assert_true(rows.schema.field_arrow_type(0) == ArrowType.INT64)
    assert_true(rows.schema.field_arrow_type(2) == ArrowType.FLOAT64)
    assert_true(rows.schema.field_arrow_type(3) == ArrowType.DATE32)
    assert_true(rows.schema.field_arrow_type(4) == ArrowType.STRING)
    _expect_ints(_ints(rows, 0), [1, 3, 4], "id")
    _expect_ints(_ints(rows, 1), [12, 30, 45], "qty")
    _expect_floats(_floats(rows, 2), [1.5, 0.25, 3.75], "price")
    # Mar 1, Apr 1 and Apr 12 of 2028 (a leap year).
    _expect_ints(
        _days(rows, 3),
        [_JAN_1_2028 + 60, _JAN_1_2028 + 91, _JAN_1_2028 + 102],
        "day",
    )
    _expect_strs(_strs(rows, 4), ["apple", "apple", "fig"], "name")
    var grouped = _fresh_answer(
        "select name, count(*) as n, min(qty) as lo, max(qty) as hi,"
        " sum(price) as total from read_csv('" + path
        + "') group by name order by name"
    )
    _expect_strs(_strs(grouped, 0), ["apple", "fig", "pear"], "group")
    _expect_ints(_ints(grouped, 1), [2, 1, 2], "n")
    _expect_ints(_ints(grouped, 2), [12, 45, 7], "lo")
    _expect_ints(_ints(grouped, 3), [30, 45, 8], "hi")
    _expect_floats(_floats(grouped, 4), [1.75, 3.75, 14.5], "total")


comptime _HEADERLESS_CSV: String = (
    '1,plain,10.5\n'
    '2,"comma, inside",20\n'
    '3,"say ""hi""",30.25\n'
)


def test_a_csv_with_no_header_names_its_columns_column0_on() raises:
    var path = _dir("csv") + "/headerless.csv"
    _write_text(path, String(_HEADERLESS_CSV))
    var rows = _fresh_answer(
        "select * from read_csv('" + path
        + "', header = false) order by column0"
    )
    assert_equal(rows.schema.num_columns(), 3)
    assert_equal(rows.schema.field_name(0), "column0")
    assert_equal(rows.schema.field_name(1), "column1")
    assert_equal(rows.schema.field_name(2), "column2")
    assert_true(rows.schema.field_arrow_type(2) == ArrowType.FLOAT64)
    _expect_ints(_ints(rows, 0), [1, 2, 3], "column0")
    _expect_strs(
        _strs(rows, 1), ["plain", "comma, inside", 'say "hi"'], "column1"
    )
    _expect_floats(_floats(rows, 2), [10.5, 20.0, 30.25], "column2")
    var kept = _fresh_answer(
        "select column1, column2 from read_csv('" + path
        + "', header = false) where column0 >= 2 order by column0"
    )
    _expect_strs(_strs(kept, 0), ["comma, inside", 'say "hi"'], "kept")
    _expect_floats(_floats(kept, 1), [20.0, 30.25], "kept amounts")


def test_a_gzip_csv_is_read_by_its_extension() raises:
    var path = _dir("csv") + "/typed_copy.csv.gz"
    var text = String(_TYPED_CSV)
    _write_bytes(path, Gzip.compress_gzip_file(text.as_bytes()))
    var rows = _fresh_answer(
        "select id, name from read_csv('" + path + "') order by id"
    )
    _expect_ints(_ints(rows, 0), [1, 2, 3, 4, 5], "id")
    _expect_strs(
        _strs(rows, 1), ["apple", "pear", "apple", "fig", "pear"], "name"
    )
    assert_equal(
        _count_of("select count(*) from read_csv('" + path + "')"), 5
    )


# ---------------------------------------------------------------------------
# Parquet trees and globs
# ---------------------------------------------------------------------------


def _hive_tree(name: String) raises -> String:
    """Three leaf files nested tag / yr: tag=a/yr=2028 ids 1..3, tag=b/yr=2028
    ids 4..6, tag=a/yr=2029 ids 7..9."""
    var root = _dir(name)
    makedirs(root + "/tag=a/yr=2028", exist_ok=True)
    makedirs(root + "/tag=b/yr=2028", exist_ok=True)
    makedirs(root + "/tag=a/yr=2029", exist_ok=True)
    _write_i64_parquet(root + "/tag=a/yr=2028/part-0.parquet", "id", [1, 2, 3])
    _write_i64_parquet(root + "/tag=b/yr=2028/part-0.parquet", "id", [4, 5, 6])
    _write_i64_parquet(root + "/tag=a/yr=2029/part-0.parquet", "id", [7, 8, 9])
    return root^


def test_a_hive_tree_projects_its_keys_after_the_data_columns() raises:
    var root = _hive_tree("hive_columns")
    var authoring = EngineContext(_options())
    register_parquet(authoring, "hv", root)
    var fresh = EngineContext(_options())
    var rows = _answer(fresh, _plan(authoring, "select * from hv order by id"))
    assert_equal(rows.schema.num_columns(), 3)
    assert_equal(rows.schema.field_name(0), "id")
    assert_equal(rows.schema.field_name(1), "tag")
    assert_equal(rows.schema.field_name(2), "yr")
    assert_true(rows.schema.field_arrow_type(1) == ArrowType.STRING)
    assert_true(rows.schema.field_arrow_type(2) == ArrowType.INT64)
    _expect_ints(_ints(rows, 0), [1, 2, 3, 4, 5, 6, 7, 8, 9], "id")
    _expect_strs(
        _strs(rows, 1), ["a", "a", "a", "b", "b", "b", "a", "a", "a"], "tag"
    )
    _expect_ints(
        _ints(rows, 2), [2028, 2028, 2028, 2028, 2028, 2028, 2029, 2029, 2029], "yr"
    )


def test_a_hive_key_filters_and_groups() raises:
    var root = _hive_tree("hive_group")
    var authoring = EngineContext(_options())
    register_parquet(authoring, "hv", root)
    var fresh = EngineContext(_options())
    var kept = _answer(
        fresh,
        _plan(authoring, "select id, yr from hv where yr = 2029 order by id"),
    )
    _expect_ints(_ints(kept, 0), [7, 8, 9], "yr = 2029")
    var tagged = _answer(
        fresh,
        _plan(
            authoring,
            "select id from hv where tag = 'a' and id > 1 order by id",
        ),
    )
    _expect_ints(_ints(tagged, 0), [2, 3, 7, 8, 9], "tag and id")
    var none = _answer(
        fresh, _plan(authoring, "select count(*) from hv where yr = 1999")
    )
    _expect_ints(_ints(none, 0), [0], "no partition")
    var by_yr = _answer(
        fresh,
        _plan(
            authoring,
            "select yr, count(*) as n from hv group by yr order by yr",
        ),
    )
    _expect_ints(_ints(by_yr, 0), [2028, 2029], "yr keys")
    _expect_ints(_ints(by_yr, 1), [6, 3], "yr counts")
    var by_tag = _answer(
        fresh,
        _plan(
            authoring,
            "select tag, count(*) as n from hv group by tag order by tag",
        ),
    )
    _expect_strs(_strs(by_tag, 0), ["a", "b"], "tag keys")
    _expect_ints(_ints(by_tag, 1), [6, 3], "tag counts")


def test_a_glob_and_a_brace_glob_read_the_files_they_match() raises:
    var dir = _dir("glob")
    _write_i64_parquet(dir + "/part-0.parquet", "id", [1, 2, 3, 4])
    _write_i64_parquet(dir + "/part-1.parquet", "id", [5, 6, 7, 8])
    _write_i64_parquet(dir + "/part-2.parquet", "id", [9, 10, 11, 12])
    _write_i64_parquet(dir + "/other.parquet", "id", [50, 51])
    var authoring = EngineContext(_options())
    var star = _plan(
        authoring,
        "select id from read_parquet('" + dir
        + "/part-*.parquet') order by id",
    )
    var fresh = EngineContext(_options())
    var out = run_plan_with(fresh, star^, LocalOnlyScanFs())
    assert_true(out.ok(), "the glob plan was refused")
    _expect_ints(
        _ints(out.batches[0], 0), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12], "star"
    )
    var brace = _plan(
        authoring,
        "select id from read_parquet('" + dir
        + "/part-{0,2}.parquet') order by id",
    )
    var braced = run_plan_with(fresh, brace^, LocalOnlyScanFs())
    assert_true(braced.ok(), "the brace plan was refused")
    _expect_ints(
        _ints(braced.batches[0], 0), [1, 2, 3, 4, 9, 10, 11, 12], "brace"
    )
    var counted = _plan(
        authoring,
        "select count(*) from '" + dir + "/*.parquet'",
    )
    var all = _answer(fresh, counted^)
    _expect_ints(_ints(all, 0), [14], "count of every file")


def test_a_replaced_file_is_refused_at_lower_naming_it() raises:
    var dir = _dir("replaced")
    _write_i64_parquet(dir + "/part-0.parquet", "id", [1, 2, 3])
    _write_i64_parquet(dir + "/part-1.parquet", "id", [4, 5, 6])
    var ctx = EngineContext(_options())
    register_parquet(ctx, "t", dir)
    var sql = String("select id from t order by id")
    var before = _answer(ctx, _plan(ctx, sql))
    _expect_ints(_ints(before, 0), [1, 2, 3, 4, 5, 6], "before")
    # The same schema and other rows: the next run reads the new file.
    remove(dir + "/part-1.parquet")
    _write_i64_parquet(dir + "/part-1.parquet", "id", [20, 21])
    var after = _answer(ctx, _plan(ctx, sql))
    _expect_ints(_ints(after, 0), [1, 2, 3, 20, 21], "after")
    # Another schema: the registered schema no longer fits.
    var bound = _plan(ctx, sql)
    remove(dir + "/part-1.parquet")
    _write_two_column_parquet(dir + "/part-1.parquet", [20, 21])
    var refused = _refusal_of(ctx, bound^)
    assert_equal(refused[0], String(STEP_LOWER))
    assert_true("part-1.parquet" in refused[1], refused[1])


# ---------------------------------------------------------------------------
# Iceberg
# ---------------------------------------------------------------------------


def _iceberg_table(name: String) raises -> String:
    """A table directory with metadata of format version 2, three columns (id
    BIGINT, name VARCHAR, amount DOUBLE) and no snapshot; its path."""
    var dir = _dir("ice_" + name)
    makedirs(dir + "/metadata", exist_ok=True)
    _write_text(dir + "/metadata/v1.metadata.json", String(_ICEBERG_METADATA))
    _write_text(dir + "/metadata/version-hint.text", "1")
    return dir^


def _expect_orders_schema(ref batch: RecordBatch) raises:
    ref schema = batch.schema
    assert_equal(schema.num_columns(), 3)
    assert_equal(schema.field_name(0), "id")
    assert_equal(schema.field_name(1), "name")
    assert_equal(schema.field_name(2), "amount")
    assert_true(schema.field_arrow_type(0) == ArrowType.INT64)
    assert_true(schema.field_arrow_type(1) == ArrowType.STRING)
    assert_true(schema.field_arrow_type(2) == ArrowType.FLOAT64)


def test_an_iceberg_table_has_its_schema_and_no_rows() raises:
    var dir = _iceberg_table("schema")
    var catalog = StorageBasedCatalog()
    catalog.register("db", "bare", dir + "/metadata/v1.metadata.json")
    catalog.register("db", "uri", "file://" + dir + "/metadata/v1.metadata.json")
    var authoring = EngineContext(_options())
    register_iceberg_table(authoring, "Orders", catalog, "db", "bare")
    register_iceberg_table(authoring, "orders_uri", catalog, "db", "uri")
    assert_true(authoring.catalog.has("orders"))
    assert_equal(len(authoring.tables), 0)
    var fresh = EngineContext(_options())
    var full = _answer(fresh, _plan(authoring, "select * from orders"))
    assert_equal(full.num_rows(), 0)
    _expect_orders_schema(full)
    var cut = _answer(
        fresh,
        _plan(
            authoring,
            "select name, id from ORDERS where id > 5 order by id",
        ),
    )
    assert_equal(cut.num_rows(), 0)
    assert_equal(cut.schema.num_columns(), 2)
    assert_equal(cut.schema.field_name(0), "name")
    assert_equal(cut.schema.field_name(1), "id")
    var counted = _answer(
        fresh,
        _plan(authoring, "select count(*) from orders_uri where amount < 1.5"),
    )
    _expect_ints(_ints(counted, 0), [0], "count")
    var scanned = _answer(
        fresh,
        _plan(authoring, "select * from iceberg_scan('" + dir + "')"),
    )
    assert_equal(scanned.num_rows(), 0)
    _expect_orders_schema(scanned)


def test_an_iceberg_table_joins_a_parquet_table() raises:
    var dir = _iceberg_table("join")
    var pq = _dir("ice_join_files") + "/p.parquet"
    _write_i64_parquet(pq, "id", [1, 2, 3, 4, 5])
    var authoring = EngineContext(_options())
    register_parquet(authoring, "p", pq)
    var fresh = EngineContext(_options())
    var plain = _answer(fresh, _plan(authoring, "select count(*) from p"))
    _expect_ints(_ints(plain, 0), [5], "parquet alone")
    var left = _answer(
        fresh,
        _plan(
            authoring,
            "select count(*) from p join iceberg_scan('" + dir
            + "') as i on p.id = i.id",
        ),
    )
    _expect_ints(_ints(left, 0), [0], "parquet first")
    var right = _answer(
        fresh,
        _plan(
            authoring,
            "select count(*) from iceberg_scan('" + dir
            + "') as i join p on p.id = i.id",
        ),
    )
    _expect_ints(_ints(right, 0), [0], "iceberg first")


def _registration_error(
    mut ctx: EngineContext, mut catalog: StorageBasedCatalog, table: String
) raises -> String:
    try:
        register_iceberg_table(ctx, table, catalog, "db", table)
    except e:
        return String(e)
    assert_true(False, "registration of " + table + " was accepted")
    return String("")


def test_iceberg_registration_refusals_register_nothing() raises:
    var dir = _iceberg_table("registration")
    var catalog = StorageBasedCatalog()
    catalog.register("db", "t", dir + "/metadata/v1.metadata.json")
    catalog.register(
        "db", "remote", "s3://bucket/db/remote/metadata/v1.metadata.json"
    )
    catalog.register("db", "host", "file://example/db/host/v1.metadata.json")
    var ctx = EngineContext(_options())
    register_iceberg_table(ctx, "plain", catalog, "db", "t")
    register_iceberg_table(ctx, "moved", catalog, "db", "t", True)
    assert_false(
        ctx.catalog.table_of("plain").source.binding_ref().params.get_bool(
            String("allow_moved_paths")
        )
    )
    assert_true(
        ctx.catalog.table_of("moved").source.binding_ref().params.get_bool(
            String("allow_moved_paths")
        )
    )
    assert_equal(
        _registration_error(ctx, catalog, "nope"),
        "IcebergCatalogError: no table registered for 'db.nope'"
        " (StorageBasedCatalog)",
    )
    assert_equal(
        _registration_error(ctx, catalog, "remote"),
        "ICEBERG_PATH_UNSUPPORTED:"
        " 's3://bucket/db/remote/metadata/v1.metadata.json' has the scheme"
        " 's3'; only local files (a bare path or a file: URI) are read",
    )
    assert_equal(
        _registration_error(ctx, catalog, "host"),
        "ICEBERG_PATH_UNSUPPORTED: 'file://example/db/host/v1.metadata.json'"
        " names a host; only local files are read",
    )
    assert_false(ctx.catalog.has("nope"))
    assert_false(ctx.catalog.has("remote"))
    assert_false(ctx.catalog.has("host"))


# ---------------------------------------------------------------------------
# In-memory sources, FROM-less plans, series
# ---------------------------------------------------------------------------


def test_a_from_less_plan_runs_on_its_resident_batch() raises:
    var one = _fresh_answer("select 1 as n")
    assert_equal(one.num_rows(), 1)
    assert_equal(one.schema.field_name(0), "n")
    assert_true(one.schema.field_arrow_type(0) == ArrowType.INT32)
    assert_equal(one.column_at(0).as_primitive[DType.int32]().get(0), Int32(1))
    var half = _fresh_answer("select 7 / 2 as q")
    assert_true(half.schema.field_arrow_type(0) == ArrowType.FLOAT64)
    assert_equal(half.column_at(0).as_primitive[DType.float64]().get(0), 3.5)
    var count = _fresh_answer("select count(*) as c")
    assert_true(count.schema.field_arrow_type(0) == ArrowType.INT64)
    _expect_ints(_ints(count, 0), [1], "count(*)")
    var none = _fresh_answer("select 1 as n where 1 = 0")
    assert_equal(none.num_rows(), 0)
    assert_equal(none.schema.field_name(0), "n")
    assert_true(none.schema.field_arrow_type(0) == ArrowType.INT32)


def _scan_of(var src: InMemorySource) raises -> LogicalPlan:
    var schema = src.schema()
    return LogicalPlan.scan_from_source(SourceVariant(src^), schema^)


def test_an_in_memory_scan_of_two_batches_is_read_whole() raises:
    var ctx = EngineContext(_options())
    var batches = Slab[RecordBatch]()
    batches.append(_i64_batch("v", [1, 2]))
    batches.append(_i64_batch("v", [30, 40, 50]))
    var two = _answer(
        ctx, _scan_of(InMemorySource.from_record_batches(batches^))
    )
    assert_equal(two.schema.field_name(0), "v")
    _expect_ints(_ints(two, 0), [1, 2, 30, 40, 50], "two batches")
    var empty = _answer(
        ctx,
        _scan_of(
            InMemorySource.from_shared_batches(
                ArcPointer(Slab[RecordBatch]()), _i64_schema("v")
            )
        ),
    )
    assert_equal(empty.num_rows(), 0)
    assert_equal(empty.num_columns(), 1)
    assert_equal(empty.schema.field_name(0), "v")
    assert_true(empty.schema.field_arrow_type(0) == ArrowType.INT64)


def test_generate_series_in_from_answers_its_values() raises:
    var inclusive = _fresh_answer(
        "select x from generate_series(1, 5) as t(x) order by x"
    )
    _expect_ints(_ints(inclusive, 0), [1, 2, 3, 4, 5], "generate_series")
    var exclusive = _fresh_answer(
        "select x from range(1, 5) as t(x) order by x"
    )
    _expect_ints(_ints(exclusive, 0), [1, 2, 3, 4], "range")
    var stepped = _fresh_answer(
        "select x from generate_series(0, 20, 7) as t(x) order by x"
    )
    _expect_ints(_ints(stepped, 0), [0, 7, 14], "step")
    var down = _fresh_answer(
        "select x from generate_series(5, 1, -2) as t(x) order by x desc"
    )
    _expect_ints(_ints(down, 0), [5, 3, 1], "negative step")
    var wrong_way = _fresh_answer(
        "select count(*) from generate_series(5, 1)"
    )
    _expect_ints(_ints(wrong_way, 0), [0], "wrong direction")
    var total = _fresh_answer(
        "select count(*) as n, min(x) as lo, max(x) as hi"
        " from range(0, 1000) as t(x) where x % 10 = 3"
    )
    _expect_ints(_ints(total, 0), [100], "count")
    _expect_ints(_ints(total, 1), [3], "min")
    _expect_ints(_ints(total, 2), [993], "max")
    var days = _fresh_answer(
        "select d from generate_series(DATE '2028-01-01', DATE '2028-01-04',"
        " INTERVAL '1' DAY) as t(d) order by d"
    )
    assert_true(days.schema.field_arrow_type(0) == ArrowType.TIMESTAMP_US)
    var day_us = 86400 * 1000000
    _expect_ints(
        _ints(days, 0),
        [
            _JAN_1_2028 * day_us,
            (_JAN_1_2028 + 1) * day_us,
            (_JAN_1_2028 + 2) * day_us,
            (_JAN_1_2028 + 3) * day_us,
        ],
        "date series",
    )


# ---------------------------------------------------------------------------
# Dates
# ---------------------------------------------------------------------------


def _write_date_parquet(path: String) raises:
    """A Parquet file of INT64 `id` (1, 2, 3) and DATE `d` holding 2028-01-31,
    2028-02-29 and NULL."""
    var ids = _i64_array([1, 2, 3])
    var d = PrimitiveArray[DType.int32].allocate_nullable(3)
    d.set(0, Int32(_JAN_1_2028 + 30))
    d.set(1, Int32(_JAN_1_2028 + 59))
    d._set_null(2)
    var sb = SchemaBuilder()
    var rbb = RecordBatchBuilder()
    sb.add_field(Field("id", ArrowType.INT64, False))
    rbb.add_column(Column.from_primitive[DType.int64](ids^))
    sb.add_field(Field("d", ArrowType.DATE32, True))
    rbb.add_column(
        Column.from_primitive_with_arrow_type[DType.int32](d^, ArrowType.DATE32)
    )
    _write_bytes(
        path, write_record_batch_to_parquet_bytes(rbb.build(sb.build()))
    )


def test_a_date_shifted_by_an_interval_or_an_integer() raises:
    var path = _dir("dates") + "/orders.parquet"
    _write_date_parquet(path)
    var authoring = EngineContext(_options())
    register_parquet(authoring, "orders", path)
    var fresh = EngineContext(_options())
    var by_month = _answer(
        fresh,
        _plan(
            authoring,
            "select id, d + interval '1' month as shifted from orders"
            " order by id",
        ),
    )
    assert_true(by_month.schema.field_arrow_type(1) == ArrowType.TIMESTAMP_US)
    var day_us = 86400 * 1000000
    var shifted = by_month.column_at(1).as_primitive[DType.int64]()
    # Jan 31 + 1 month clamps to Feb 29; Feb 29 + 1 month is Mar 29.
    assert_equal(Int(shifted.get(0)), (_JAN_1_2028 + 59) * day_us)
    assert_equal(Int(shifted.get(1)), (_JAN_1_2028 + 88) * day_us)
    assert_true(by_month.column_at(1).is_null_at(2))
    var by_days = _answer(
        fresh,
        _plan(
            authoring,
            "select d + 7 as later, d - 30 as earlier from orders order by id",
        ),
    )
    assert_true(by_days.schema.field_arrow_type(0) == ArrowType.DATE32)
    var later = by_days.column_at(0).as_primitive[DType.int32]()
    var earlier = by_days.column_at(1).as_primitive[DType.int32]()
    assert_equal(Int(later.get(0)), _JAN_1_2028 + 37)
    assert_equal(Int(later.get(1)), _JAN_1_2028 + 66)
    assert_equal(Int(earlier.get(0)), _JAN_1_2028)
    assert_equal(Int(earlier.get(1)), _JAN_1_2028 + 29)
    assert_true(by_days.column_at(0).is_null_at(2))
    assert_true(by_days.column_at(1).is_null_at(2))


def test_make_date_over_columns_answers_and_refuses_at_execute() raises:
    var dir = _dir("make_date")
    var good_path = dir + "/good.parquet"
    var bad_path = dir + "/bad.parquet"
    _write_i64_parquet(good_path, "k", [0, 0])
    _write_i64_parquet(bad_path, "k", [0, 1])
    var authoring = EngineContext(_options())
    register_parquet(authoring, "good", good_path)
    register_parquet(authoring, "bad", bad_path)
    var fresh = EngineContext(_options())
    var ok = _answer(
        fresh,
        _plan(
            authoring,
            "select make_date(2029, 2, k + 28) as d,"
            " make_date(NULL, 13, 1) as n from good",
        ),
    )
    assert_true(ok.schema.field_arrow_type(0) == ArrowType.DATE32)
    # 2029-02-28 is the 59th day of 2029.
    _expect_ints(_days(ok, 0), [_JAN_1_2029 + 58, _JAN_1_2029 + 58], "dates")
    assert_true(ok.column_at(1).is_null_at(0))
    assert_true(ok.column_at(1).is_null_at(1))
    # k = 1 gives February 29 of 2029, which does not exist.
    var refused = _refusal_of(
        fresh,
        _plan(authoring, "select make_date(2029, 2, k + 28) as d from bad"),
    )
    assert_equal(refused[0], String(STEP_EXECUTE))
    assert_true("make_date: Date out of range" in refused[1], refused[1])
    var month = _refusal_of(
        fresh,
        _plan(authoring, "select make_date(2029, k + 12, 1) as d from bad"),
    )
    assert_equal(month[0], String(STEP_EXECUTE))
    assert_true("make_date: Date out of range" in month[1], month[1])
    # The context runs a good plan after the refusals.
    var again = _answer(
        fresh, _plan(authoring, "select count(*) from good")
    )
    _expect_ints(_ints(again, 0), [2], "after the refusals")


# ---------------------------------------------------------------------------
# Set operations, star, expressions beside aggregates
# ---------------------------------------------------------------------------


def test_union_all_orders_limits_and_repeats_a_branch() raises:
    var dir = _dir("union")
    _write_i64_parquet(dir + "/a.parquet", "k", [1, 2, 3])
    _write_i64_parquet(dir + "/b.parquet", "k", [10, 20])
    var authoring = EngineContext(_options())
    register_parquet(authoring, "a", dir + "/a.parquet")
    register_parquet(authoring, "b", dir + "/b.parquet")
    var fresh = EngineContext(_options())
    var smallest = _answer(
        fresh,
        _plan(
            authoring,
            "select k from a union all select k from b order by k limit 4",
        ),
    )
    _expect_ints(_ints(smallest, 0), [1, 2, 3, 10], "limit")
    var every = _answer(
        fresh,
        _plan(
            authoring,
            "select k from a union all select k from b order by k desc",
        ),
    )
    _expect_ints(_ints(every, 0), [20, 10, 3, 2, 1], "all rows")
    var twice = _answer(
        fresh,
        _plan(
            authoring,
            "select count(*) as n, sum(k) as s from"
            " (select k from a union all select k from a) u",
        ),
    )
    _expect_ints(_ints(twice, 0), [6], "count of a branch twice")


def test_star_exclude_drops_the_named_column() raises:
    var path = _dir("star") + "/t.parquet"
    _write_two_column_parquet(path, [4, 5])
    var authoring = EngineContext(_options())
    register_parquet(authoring, "t", path)
    var fresh = EngineContext(_options())
    var rows = _answer(
        fresh,
        _plan(authoring, "select * exclude (extra) from t order by id"),
    )
    assert_equal(rows.schema.num_columns(), 1)
    assert_equal(rows.schema.field_name(0), "id")
    _expect_ints(_ints(rows, 0), [4, 5], "id")
    var other = _answer(
        fresh,
        _plan(authoring, "select * exclude (id) from t order by extra"),
    )
    assert_equal(other.schema.num_columns(), 1)
    assert_equal(other.schema.field_name(0), "extra")
    _expect_ints(_ints(other, 0), [0, 0], "extra")


def test_an_expression_beside_an_aggregate() raises:
    var path = _dir("beside") + "/k.parquet"
    _write_i64_parquet(path, "k", [1, 2, 3, 4, 5])
    var authoring = EngineContext(_options())
    register_parquet(authoring, "t", path)
    var fresh = EngineContext(_options())
    var rows = _answer(
        fresh,
        _plan(
            authoring,
            "select k % 2 as g, max(k) - min(k) as spread,"
            " count(*) + 100 as c from t group by k % 2 order by g",
        ),
    )
    _expect_ints(_ints(rows, 0), [0, 1], "g")
    _expect_ints(_ints(rows, 1), [2, 4], "spread")
    _expect_ints(_ints(rows, 2), [102, 103], "c")


def main() raises:
    var suite = TestSuite()
    suite.test[test_read_csv_types_its_columns_and_filters_and_groups]()
    suite.test[test_a_csv_with_no_header_names_its_columns_column0_on]()
    suite.test[test_a_gzip_csv_is_read_by_its_extension]()
    suite.test[test_a_hive_tree_projects_its_keys_after_the_data_columns]()
    suite.test[test_a_hive_key_filters_and_groups]()
    suite.test[test_a_glob_and_a_brace_glob_read_the_files_they_match]()
    suite.test[test_a_replaced_file_is_refused_at_lower_naming_it]()
    suite.test[test_an_iceberg_table_has_its_schema_and_no_rows]()
    suite.test[test_an_iceberg_table_joins_a_parquet_table]()
    suite.test[test_iceberg_registration_refusals_register_nothing]()
    suite.test[test_a_from_less_plan_runs_on_its_resident_batch]()
    suite.test[test_an_in_memory_scan_of_two_batches_is_read_whole]()
    suite.test[test_generate_series_in_from_answers_its_values]()
    suite.test[test_a_date_shifted_by_an_interval_or_an_integer]()
    suite.test[test_make_date_over_columns_answers_and_refuses_at_execute]()
    suite.test[test_union_all_orders_limits_and_repeats_a_branch]()
    suite.test[test_star_exclude_drops_the_named_column]()
    suite.test[test_an_expression_beside_an_aggregate]()
    suite^.run()
