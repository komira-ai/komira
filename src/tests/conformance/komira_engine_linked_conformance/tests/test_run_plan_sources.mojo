# =============================================================================
# libkomira runs plans over every kind of source: files, trees, Iceberg, series
# =============================================================================
#
# Covers: plans bound from SQL in this process and run by the published
# libkomira (`komira_plan_stream`), which no table is registered with, over each
# kind of source a plan's bytes name: a CSV file read with read_csv (typed
# columns, a file with no header line whose columns are column0, column1, ...,
# and a gzip copy of a file); a Hive tree of Parquet files whose directory keys
# are columns, used as a filter and as a group key; a glob and a brace glob over
# several files; a registered directory whose file is replaced; an Iceberg table
# read by iceberg_scan (schema, no rows, a filter, a join with a Parquet table);
# generate_series in FROM; a DATE shifted by an INTERVAL and by an integer;
# make_date over columns, refused at execute on a row out of range; a UNION ALL,
# a star with EXCLUDE and an expression beside an aggregate. What a plan's bytes
# cannot carry (an in-memory table, the one-row relation of a query with no
# FROM, a NULL literal in arithmetic, as make_date(NULL, 13, 1) binds to) and
# the registration of an Iceberg table are sdk_exec's test_run_plan. So is a
# file replaced by one of another schema, which the engine refuses from its own
# registered table and a plan's bytes do not name.
#
# Every file is written by the test under `test_tmpdir()` with a name that
# starts with this file's stem, and the expected answers are computed here from
# the rows written, never from the engine.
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
#     `*` glob and of a `{a,b}` glob answer the matched files' rows only.
#   * test_a_replaced_file_is_read_as_it_is_now: a registered directory whose
#     file is replaced by one of the same schema answers the new file's rows.
#   * test_an_iceberg_scan_has_the_tables_schema_and_no_rows: `iceberg_scan` of
#     a table with no snapshot answers its three columns in schema order with
#     their types and no row, under a projection, a filter and count(*).
#   * test_an_iceberg_table_joins_a_parquet_table: the join of a five-row
#     Parquet table with an Iceberg table answers no row, on either side.
#   * test_generate_series_in_from_answers_its_values: integer series, with a
#     step and downwards, a range that stops before its bound, an aggregate
#     over a series and a DATE series by day answering TIMESTAMP values.
#   * test_a_date_shifted_by_an_interval_or_an_integer: a month added to a
#     January 31 clamps to February 29 and answers a TIMESTAMP, an integer
#     added answers a DATE, and a NULL date stays NULL.
#   * test_make_date_over_columns_answers_and_refuses_at_execute: valid rows
#     give their day numbers, and a row that is out of range is refused at
#     `execute` with `make_date: Date out of range`.
#   * test_union_all_orders_limits_and_repeats_a_branch: a UNION ALL under
#     ORDER BY and LIMIT answers the smallest rows of both branches; the same
#     branch twice doubles a count.
#   * test_star_exclude_drops_the_named_column: `SELECT * EXCLUDE (b)` keeps the
#     other columns in order.
#   * test_an_expression_beside_an_aggregate: a difference of two aggregates and
#     an aggregate plus a constant, per group of an expression key.
#   * test_a_wrong_library_fails_every_check: each test above fails on
#     the wrong-row stand-in, once answering every call and once refusing it.
from std.os import makedirs, remove
from std.testing import TestSuite, assert_equal, assert_true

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
from komira_so_door import (
    LIBKOMIRA,
    REFUSED_AT_EXECUTE,
    Check,
    require_each_fails,
)
from komira_sql_door import SqlDoor, only_batch, open_sql_door
from parquet_writer.record_batch_writer import (
    write_record_batch_to_parquet_bytes,
)
from runtime_paths import test_tmpdir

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


def _dir(name: String) raises -> String:
    """A directory of its own under the scratch directory, made."""
    var dir = test_tmpdir() + "/" + String(_STEM) + "_" + name
    makedirs(dir, exist_ok=True)
    return dir^


def _write_text(path: String, text: String) raises:
    var fh = open(path, "w")
    fh.write(text)
    fh^.close()


def _write_bytes(path: String, bytes: List[UInt8]) raises:
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()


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


def _answer(mut door: SqlDoor, sql: String) raises -> RecordBatch:
    """The one batch of the answer of `sql`, bound here and run by the library."""
    return only_batch(door.run(door.bind(sql)))


def _fresh_answer(library: Int, sql: String) raises -> RecordBatch:
    """`_answer` on a session of its own, with no table."""
    var door = open_sql_door(library)
    return _answer(door, sql)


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


def _count_of(library: Int, sql: String) raises -> Int:
    var batch = _fresh_answer(library, sql)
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


def _read_csv_types_its_columns_and_filters_and_groups(library: Int) raises:
    var path = _dir("csv") + "/typed.csv"
    _write_text(path, String(_TYPED_CSV))
    var rows = _fresh_answer(
        library,
        "select id, qty, price, day, name from read_csv('" + path
        + "') where qty >= 12 order by id"
    )
    assert_equal(rows.schema.num_columns(), 5)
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
        library,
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


def _a_csv_with_no_header_names_its_columns_column0_on(library: Int) raises:
    var path = _dir("csv") + "/headerless.csv"
    _write_text(path, String(_HEADERLESS_CSV))
    var rows = _fresh_answer(
        library,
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
        library,
        "select column1, column2 from read_csv('" + path
        + "', header = false) where column0 >= 2 order by column0"
    )
    _expect_strs(_strs(kept, 0), ["comma, inside", 'say "hi"'], "kept")
    _expect_floats(_floats(kept, 1), [20.0, 30.25], "kept amounts")


def _a_gzip_csv_is_read_by_its_extension(library: Int) raises:
    var path = _dir("csv") + "/typed_copy.csv.gz"
    var text = String(_TYPED_CSV)
    _write_bytes(path, Gzip.compress_gzip_file(text.as_bytes()))
    var rows = _fresh_answer(
        library,
        "select id, name from read_csv('" + path + "') order by id"
    )
    _expect_ints(_ints(rows, 0), [1, 2, 3, 4, 5], "id")
    _expect_strs(
        _strs(rows, 1), ["apple", "pear", "apple", "fig", "pear"], "name"
    )
    assert_equal(
        _count_of(library, "select count(*) from read_csv('" + path + "')"), 5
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


def _a_hive_tree_projects_its_keys_after_the_data_columns(library: Int) raises:
    var root = _hive_tree("hive_columns")
    var door = open_sql_door(library)
    door.register_parquet("hv", root)
    var rows = _answer(door, "select * from hv order by id")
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


def _a_hive_key_filters_and_groups(library: Int) raises:
    var root = _hive_tree("hive_group")
    var door = open_sql_door(library)
    door.register_parquet("hv", root)
    var kept = _answer(
        door,
        "select id, yr from hv where yr = 2029 order by id",
    )
    _expect_ints(_ints(kept, 0), [7, 8, 9], "yr = 2029")
    var tagged = _answer(
        door,
        "select id from hv where tag = 'a' and id > 1 order by id",
    )
    _expect_ints(_ints(tagged, 0), [2, 3, 7, 8, 9], "tag and id")
    var none = _answer(
        door, "select count(*) from hv where yr = 1999"
    )
    _expect_ints(_ints(none, 0), [0], "no partition")
    var by_yr = _answer(
        door,
        "select yr, count(*) as n from hv group by yr order by yr",
    )
    _expect_ints(_ints(by_yr, 0), [2028, 2029], "yr keys")
    _expect_ints(_ints(by_yr, 1), [6, 3], "yr counts")
    var by_tag = _answer(
        door,
        "select tag, count(*) as n from hv group by tag order by tag",
    )
    _expect_strs(_strs(by_tag, 0), ["a", "b"], "tag keys")
    _expect_ints(_ints(by_tag, 1), [6, 3], "tag counts")


def _a_glob_and_a_brace_glob_read_the_files_they_match(library: Int) raises:
    var dir = _dir("glob")
    _write_i64_parquet(dir + "/part-0.parquet", "id", [1, 2, 3, 4])
    _write_i64_parquet(dir + "/part-1.parquet", "id", [5, 6, 7, 8])
    _write_i64_parquet(dir + "/part-2.parquet", "id", [9, 10, 11, 12])
    _write_i64_parquet(dir + "/other.parquet", "id", [50, 51])
    var door = open_sql_door(library)
    var star = _answer(
        door,
        "select id from read_parquet('" + dir
        + "/part-*.parquet') order by id",
    )
    _expect_ints(
        _ints(star, 0), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12], "star"
    )
    var brace = _answer(
        door,
        "select id from read_parquet('" + dir
        + "/part-{0,2}.parquet') order by id",
    )
    _expect_ints(_ints(brace, 0), [1, 2, 3, 4, 9, 10, 11, 12], "brace")
    var all = _answer(door, "select count(*) from '" + dir + "/*.parquet'")
    _expect_ints(_ints(all, 0), [14], "count of every file")


def _a_replaced_file_is_read_as_it_is_now(library: Int) raises:
    var dir = _dir("replaced")
    _write_i64_parquet(dir + "/part-0.parquet", "id", [1, 2, 3])
    _write_i64_parquet(dir + "/part-1.parquet", "id", [4, 5, 6])
    var door = open_sql_door(library)
    door.register_parquet("t", dir)
    var sql = String("select id from t order by id")
    var before = _answer(door, sql)
    _expect_ints(_ints(before, 0), [1, 2, 3, 4, 5, 6], "before")
    # The same schema and other rows: the next run reads the new file.
    remove(dir + "/part-1.parquet")
    _write_i64_parquet(dir + "/part-1.parquet", "id", [20, 21])
    var after = _answer(door, sql)
    _expect_ints(_ints(after, 0), [1, 2, 3, 20, 21], "after")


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


def _an_iceberg_scan_has_the_tables_schema_and_no_rows(library: Int) raises:
    var orders = "iceberg_scan('" + _iceberg_table("schema") + "')"
    var door = open_sql_door(library)
    var full = _answer(door, "select * from " + orders)
    assert_equal(full.num_rows(), 0)
    _expect_orders_schema(full)
    var cut = _answer(
        door, "select name, id from " + orders + " where id > 5 order by id"
    )
    assert_equal(cut.num_rows(), 0)
    assert_equal(cut.schema.num_columns(), 2)
    assert_equal(cut.schema.field_name(0), "name")
    assert_equal(cut.schema.field_name(1), "id")
    var counted = _answer(
        door, "select count(*) from " + orders + " where amount < 1.5"
    )
    _expect_ints(_ints(counted, 0), [0], "count")


def _an_iceberg_table_joins_a_parquet_table(library: Int) raises:
    var dir = _iceberg_table("join")
    var pq = _dir("ice_join_files") + "/p.parquet"
    _write_i64_parquet(pq, "id", [1, 2, 3, 4, 5])
    var door = open_sql_door(library)
    door.register_parquet("p", pq)
    var plain = _answer(door, "select count(*) from p")
    _expect_ints(_ints(plain, 0), [5], "parquet alone")
    var left = _answer(
        door,
        "select count(*) from p join iceberg_scan('" + dir
        + "') as i on p.id = i.id",
    )
    _expect_ints(_ints(left, 0), [0], "parquet first")
    var right = _answer(
        door,
        "select count(*) from iceberg_scan('" + dir
        + "') as i join p on p.id = i.id",
    )
    _expect_ints(_ints(right, 0), [0], "iceberg first")


# ---------------------------------------------------------------------------
# Series
# ---------------------------------------------------------------------------


def _generate_series_in_from_answers_its_values(library: Int) raises:
    var inclusive = _fresh_answer(
        library,
        "select x from generate_series(1, 5) as t(x) order by x"
    )
    _expect_ints(_ints(inclusive, 0), [1, 2, 3, 4, 5], "generate_series")
    var exclusive = _fresh_answer(
        library,
        "select x from range(1, 5) as t(x) order by x"
    )
    _expect_ints(_ints(exclusive, 0), [1, 2, 3, 4], "range")
    var stepped = _fresh_answer(
        library,
        "select x from generate_series(0, 20, 7) as t(x) order by x"
    )
    _expect_ints(_ints(stepped, 0), [0, 7, 14], "step")
    var down = _fresh_answer(
        library,
        "select x from generate_series(5, 1, -2) as t(x) order by x desc"
    )
    _expect_ints(_ints(down, 0), [5, 3, 1], "negative step")
    var wrong_way = _fresh_answer(
        library,
        "select count(*) from generate_series(5, 1)"
    )
    _expect_ints(_ints(wrong_way, 0), [0], "wrong direction")
    var total = _fresh_answer(
        library,
        "select count(*) as n, min(x) as lo, max(x) as hi"
        " from range(0, 1000) as t(x) where x % 10 = 3"
    )
    _expect_ints(_ints(total, 0), [100], "count")
    _expect_ints(_ints(total, 1), [3], "min")
    _expect_ints(_ints(total, 2), [993], "max")
    var days = _fresh_answer(
        library,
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


def _a_date_shifted_by_an_interval_or_an_integer(library: Int) raises:
    var path = _dir("dates") + "/orders.parquet"
    _write_date_parquet(path)
    var door = open_sql_door(library)
    door.register_parquet("orders", path)
    var by_month = _answer(
        door,
        "select id, d + interval '1' month as shifted from orders"
        " order by id",
    )
    assert_true(by_month.schema.field_arrow_type(1) == ArrowType.TIMESTAMP_US)
    var day_us = 86400 * 1000000
    var shifted = by_month.column_at(1).as_primitive[DType.int64]()
    # Jan 31 + 1 month clamps to Feb 29; Feb 29 + 1 month is Mar 29.
    assert_equal(Int(shifted.get(0)), (_JAN_1_2028 + 59) * day_us)
    assert_equal(Int(shifted.get(1)), (_JAN_1_2028 + 88) * day_us)
    assert_true(by_month.column_at(1).is_null_at(2))
    var by_days = _answer(
        door,
        "select d + 7 as later, d - 30 as earlier from orders order by id",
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


def _make_date_over_columns_answers_and_refuses_at_execute(library: Int) raises:
    var dir = _dir("make_date")
    var good_path = dir + "/good.parquet"
    var bad_path = dir + "/bad.parquet"
    _write_i64_parquet(good_path, "k", [0, 0])
    _write_i64_parquet(bad_path, "k", [0, 1])
    var door = open_sql_door(library)
    door.register_parquet("good", good_path)
    door.register_parquet("bad", bad_path)
    var ok = _answer(
        door,
        "select make_date(2029, 2, k + 28) as d from good",
    )
    assert_true(ok.schema.field_arrow_type(0) == ArrowType.DATE32)
    # 2029-02-28 is the 59th day of 2029.
    _expect_ints(_days(ok, 0), [_JAN_1_2029 + 58, _JAN_1_2029 + 58], "dates")
    # k = 1 gives February 29 of 2029, which does not exist.
    var refused = door.refusal(
        door.bind("select make_date(2029, 2, k + 28) as d from bad")
    )
    assert_equal(refused.step, REFUSED_AT_EXECUTE)
    assert_true("make_date: Date out of range" in refused.message, refused.message)
    var month = door.refusal(
        door.bind("select make_date(2029, k + 12, 1) as d from bad")
    )
    assert_equal(month.step, REFUSED_AT_EXECUTE)
    assert_true("make_date: Date out of range" in month.message, month.message)
    # The session runs a good plan after the refusals.
    var again = _answer(
        door, "select count(*) from good"
    )
    _expect_ints(_ints(again, 0), [2], "after the refusals")


# ---------------------------------------------------------------------------
# Set operations, star, expressions beside aggregates
# ---------------------------------------------------------------------------


def _union_all_orders_limits_and_repeats_a_branch(library: Int) raises:
    var dir = _dir("union")
    _write_i64_parquet(dir + "/a.parquet", "k", [1, 2, 3])
    _write_i64_parquet(dir + "/b.parquet", "k", [10, 20])
    var door = open_sql_door(library)
    door.register_parquet("a", dir + "/a.parquet")
    door.register_parquet("b", dir + "/b.parquet")
    var smallest = _answer(
        door,
        "select k from a union all select k from b order by k limit 4",
    )
    _expect_ints(_ints(smallest, 0), [1, 2, 3, 10], "limit")
    var every = _answer(
        door,
        "select k from a union all select k from b order by k desc",
    )
    _expect_ints(_ints(every, 0), [20, 10, 3, 2, 1], "all rows")
    var twice = _answer(
        door,
        "select count(*) as n, sum(k) as s from"
        " (select k from a union all select k from a) u",
    )
    _expect_ints(_ints(twice, 0), [6], "count of a branch twice")


def _star_exclude_drops_the_named_column(library: Int) raises:
    var path = _dir("star") + "/t.parquet"
    _write_two_column_parquet(path, [4, 5])
    var door = open_sql_door(library)
    door.register_parquet("t", path)
    var rows = _answer(
        door,
        "select * exclude (extra) from t order by id",
    )
    assert_equal(rows.schema.num_columns(), 1)
    assert_equal(rows.schema.field_name(0), "id")
    _expect_ints(_ints(rows, 0), [4, 5], "id")
    var other = _answer(
        door,
        "select * exclude (id) from t order by extra",
    )
    assert_equal(other.schema.num_columns(), 1)
    assert_equal(other.schema.field_name(0), "extra")
    _expect_ints(_ints(other, 0), [0, 0], "extra")


def _an_expression_beside_an_aggregate(library: Int) raises:
    var path = _dir("beside") + "/k.parquet"
    _write_i64_parquet(path, "k", [1, 2, 3, 4, 5])
    var door = open_sql_door(library)
    door.register_parquet("t", path)
    var rows = _answer(
        door,
        "select k % 2 as g, max(k) - min(k) as spread,"
        " count(*) + 100 as c from t group by k % 2 order by g",
    )
    _expect_ints(_ints(rows, 0), [0, 1], "g")
    _expect_ints(_ints(rows, 1), [2, 4], "spread")
    _expect_ints(_ints(rows, 2), [102, 103], "c")


def test_read_csv_types_its_columns_and_filters_and_groups() raises:
    _read_csv_types_its_columns_and_filters_and_groups(LIBKOMIRA)


def test_a_csv_with_no_header_names_its_columns_column0_on() raises:
    _a_csv_with_no_header_names_its_columns_column0_on(LIBKOMIRA)


def test_a_gzip_csv_is_read_by_its_extension() raises:
    _a_gzip_csv_is_read_by_its_extension(LIBKOMIRA)


def test_a_hive_tree_projects_its_keys_after_the_data_columns() raises:
    _a_hive_tree_projects_its_keys_after_the_data_columns(LIBKOMIRA)


def test_a_hive_key_filters_and_groups() raises:
    _a_hive_key_filters_and_groups(LIBKOMIRA)


def test_a_glob_and_a_brace_glob_read_the_files_they_match() raises:
    _a_glob_and_a_brace_glob_read_the_files_they_match(LIBKOMIRA)


def test_a_replaced_file_is_read_as_it_is_now() raises:
    _a_replaced_file_is_read_as_it_is_now(LIBKOMIRA)


def test_an_iceberg_scan_has_the_tables_schema_and_no_rows() raises:
    _an_iceberg_scan_has_the_tables_schema_and_no_rows(LIBKOMIRA)


def test_an_iceberg_table_joins_a_parquet_table() raises:
    _an_iceberg_table_joins_a_parquet_table(LIBKOMIRA)


def test_generate_series_in_from_answers_its_values() raises:
    _generate_series_in_from_answers_its_values(LIBKOMIRA)


def test_a_date_shifted_by_an_interval_or_an_integer() raises:
    _a_date_shifted_by_an_interval_or_an_integer(LIBKOMIRA)


def test_make_date_over_columns_answers_and_refuses_at_execute() raises:
    _make_date_over_columns_answers_and_refuses_at_execute(LIBKOMIRA)


def test_union_all_orders_limits_and_repeats_a_branch() raises:
    _union_all_orders_limits_and_repeats_a_branch(LIBKOMIRA)


def test_star_exclude_drops_the_named_column() raises:
    _star_exclude_drops_the_named_column(LIBKOMIRA)


def test_an_expression_beside_an_aggregate() raises:
    _an_expression_beside_an_aggregate(LIBKOMIRA)


def test_a_wrong_library_fails_every_check() raises:
    var names = List[String]()
    var checks = List[Check]()
    names.append("read_csv_types_its_columns_and_filters_and_groups")
    checks.append(_read_csv_types_its_columns_and_filters_and_groups)
    names.append("a_csv_with_no_header_names_its_columns_column0_on")
    checks.append(_a_csv_with_no_header_names_its_columns_column0_on)
    names.append("a_gzip_csv_is_read_by_its_extension")
    checks.append(_a_gzip_csv_is_read_by_its_extension)
    names.append("a_hive_tree_projects_its_keys_after_the_data_columns")
    checks.append(_a_hive_tree_projects_its_keys_after_the_data_columns)
    names.append("a_hive_key_filters_and_groups")
    checks.append(_a_hive_key_filters_and_groups)
    names.append("a_glob_and_a_brace_glob_read_the_files_they_match")
    checks.append(_a_glob_and_a_brace_glob_read_the_files_they_match)
    names.append("a_replaced_file_is_read_as_it_is_now")
    checks.append(_a_replaced_file_is_read_as_it_is_now)
    names.append("an_iceberg_scan_has_the_tables_schema_and_no_rows")
    checks.append(_an_iceberg_scan_has_the_tables_schema_and_no_rows)
    names.append("an_iceberg_table_joins_a_parquet_table")
    checks.append(_an_iceberg_table_joins_a_parquet_table)
    names.append("generate_series_in_from_answers_its_values")
    checks.append(_generate_series_in_from_answers_its_values)
    names.append("a_date_shifted_by_an_interval_or_an_integer")
    checks.append(_a_date_shifted_by_an_interval_or_an_integer)
    names.append("make_date_over_columns_answers_and_refuses_at_execute")
    checks.append(_make_date_over_columns_answers_and_refuses_at_execute)
    names.append("union_all_orders_limits_and_repeats_a_branch")
    checks.append(_union_all_orders_limits_and_repeats_a_branch)
    names.append("star_exclude_drops_the_named_column")
    checks.append(_star_exclude_drops_the_named_column)
    names.append("an_expression_beside_an_aggregate")
    checks.append(_an_expression_beside_an_aggregate)
    require_each_fails(names, checks)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
