# =============================================================================
# run_sql: COPY cases that need the engine linked into the test
# =============================================================================
#
# Covers: the COPY ... TO cases of the Parquet, CSV and JSON writers that a
# test running through the published libkomira cannot reach. A TIME column
# exists only in an in-memory table (a Parquet file has no TIME column here
# and a plan that scans memory is not accepted by libkomira), and a full disk
# is injected through the file system's test seam, a C function of this
# process that libkomira, a separate library, does not read. So these cases
# run through run_sql of an EngineContext, which compiles the engine. The
# other COPY cases are in test_run_sql_copy_parquet and test_run_sql_copy_text,
# which run through libkomira.
#
# Each test writes into its own directory under test_tmpdir() and lists it
# afterwards, so a temporary file left behind, or a file a refused COPY should
# not have made, fails the test. The Parquet file is read back through run_sql
# and compared with the query that wrote it as canonical text; a CSV file is
# read back as bytes.
#
# The table `t` of the Parquet tests is 50 rows in row groups of 16: k BIGINT
# NOT NULL 0..49, and nullable v DOUBLE, s VARCHAR (NULL and the empty string
# both occur), b BOOLEAN, d DATE (before and after the epoch) and m
# DECIMAL(12, 2). The table `t` of the text tests is a Parquet file of 4
# rows: k BIGINT NOT NULL 0..3, and nullable v DOUBLE, s VARCHAR, b BOOLEAN,
# d DATE and m DECIMAL(12, 2), each NULL in one row.
#
# What each test proves (the file it was in is in brackets):
#   * test_refused_copies_touch_no_file [test_run_sql_copy_parquet]: `.txt` at
#     `parse` (COPY_FORMAT_NOT_INFERRED), an `s3://` URL at `bind`
#     (STORAGE_URL_REFUSED), CREATE TABLE AS at `bind`
#     (STATEMENT_NOT_A_QUERY), a TIME column at `execute`
#     (COPY_TYPE_UNSUPPORTED) and a TIMESTAMP_S value whose microseconds do
#     not fit in an INT64 at `execute`, each by exact message, and the
#     directory stays empty.
#   * test_a_failed_parquet_write_leaves_the_old_file
#     [test_run_sql_copy_parquet, as test_a_failed_write_leaves_the_old_file]:
#     a full disk injected through the file system's test seam gives
#     STORAGE_IO at `execute`, the old file reads back unchanged, no temporary
#     file is left, and the next COPY writes.
#   * test_refused_text_copies_touch_no_file [test_run_sql_copy_text]:
#     COMPRESSION lz4 for CSV and for JSON at `bind`
#     (COPY_COMPRESSION_UNSUPPORTED), a TIME column to CSV and to JSON at
#     `execute` (COPY_TYPE_UNSUPPORTED) and two columns of one name at
#     `execute` (COPY_DUPLICATE_COLUMN), each by exact message; the directory
#     stays empty and the next COPY writes.
#   * test_a_failed_text_write_leaves_the_old_file [test_run_sql_copy_text, as
#     test_a_failed_write_leaves_the_old_file]: a full disk injected through
#     the file system's test seam gives STORAGE_IO at `execute`, the old CSV
#     file keeps its bytes, no temporary file is left, and the next COPY
#     writes; a missing directory is STORAGE_NOT_FOUND and creates nothing.

from std.ffi import external_call
from std.os import listdir, makedirs
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.boolean_array import BooleanArray
from arrow.column import Column
from arrow.decimal_array import Decimal128Array
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from arrow.string_array import StringArray
from fs.atomic_write import STORAGE_IO, STORAGE_NOT_FOUND
from komira_plan_harness import CanonPolicy, render_batch
from parquet_writer.record_batch_writer import write_record_batch_to_parquet_bytes
from runtime_paths import test_tmpdir
from sdk_exec.engine_catalog import register_parquet
from sdk_exec.engine_context import EngineContext
from sdk_exec.engine_options import EngineOptions
from sdk_exec.engine_sql import (
    STATEMENT_NOT_A_QUERY,
    STEP_BIND,
    STEP_EXECUTE,
    STEP_PARSE,
    run_sql,
)
from sdk_exec.engine_write import (
    COPY_COMPRESSION_UNSUPPORTED,
    COPY_COUNT_COLUMN,
    COPY_DUPLICATE_COLUMN,
    COPY_TYPE_UNSUPPORTED,
    STORAGE_URL_REFUSED,
)
from sql.sql_copy_format import COPY_FORMAT_NOT_INFERRED

comptime _ROWS = 50

# KOMIRA_FS_INJECT_* in src/fs/_fs_shim.c.
comptime _INJECT_NONE: Int32 = 0
comptime _INJECT_WRITE: Int32 = 2

comptime _CSV = (
    "k,v,s,b,d,m\n"
    '0,3.0,"x,y",true,1970-01-01,12.50\n'
    '1,,"",,1969-12-31,-0.05\n'
    "2,1e+16,,false,,0.00\n"
    '3,-0.5,"say ""hi""",true,2022-01-08,\n'
)

comptime _JSON = (
    '{"k":0,"v":3.0,"s":"x,y","b":true,"d":"1970-01-01","m":12.5}\n'
    '{"k":1,"v":null,"s":"","b":null,"d":"1969-12-31","m":-0.05}\n'
    '{"k":2,"v":10000000000000000.0,"s":null,"b":false,"d":null,"m":0.0}\n'
    '{"k":3,"v":-0.5,"s":"say \\"hi\\"","b":true,"d":"2022-01-08","m":null}\n'
)

comptime _ALL = "(SELECT * FROM t ORDER BY k)"

def _dir(name: String) raises -> String:
    var d = test_tmpdir() + "/copy_" + name
    makedirs(d, exist_ok=True)
    return d^


def _entries(dir: String) raises -> List[String]:
    var names = listdir(dir)
    sort(names)
    return names^


def _assert_only(dir: String, want: List[String]) raises:
    var got = _entries(dir)
    assert_equal(len(got), len(want), "entries of " + dir)
    for i in range(len(want)):
        assert_equal(got[i], want[i])


def _read(path: String) raises -> List[UInt8]:
    var fh = open(path, "r")
    var bytes = fh.read_bytes()
    fh^.close()
    return bytes^


def _file_text(path: String) raises -> String:
    return String(unsafe_from_utf8=Span(_read(path)))



def _new_context() raises -> EngineContext:
    return EngineContext(EngineOptions(worker_count=2))


def _parquet_table() raises -> RecordBatch:
    var n = _ROWS
    var k = PrimitiveArray[DType.int64].allocate(n)
    var v = PrimitiveArray[DType.float64].allocate_nullable(n)
    var strs = List[String]()
    var valid = List[Bool]()
    var b = BooleanArray.allocate_nullable(n)
    var d = PrimitiveArray[DType.int32].allocate_nullable(n)
    var m = Decimal128Array.allocate_nullable(n, 12, 2)
    for x in range(n):
        k.set(x, Int64(x))
        if x % 7 == 3:
            v._set_null(x)
        else:
            v.set(x, Float64(x) * 0.5 - 3.25)
        strs.append(String("") if x % 9 == 4 else String("s") + String(x % 11))
        valid.append(x % 5 != 1)
        if x % 6 == 0:
            b._set_null(x)
        else:
            b.set(x, x % 4 < 2)
        if x % 8 == 5:
            d._set_null(x)
        else:
            d.set(x, Int32((x - 20) * 37))
        if x % 10 == 7:
            m.set_null(x)
        else:
            m.set_i128(x, Scalar[DType.int64]((x - 25) * 1234 + 7).cast[DType.int128]())
    var sb = SchemaBuilder()
    var rb = RecordBatchBuilder()
    sb.add_field(Field("k", ArrowType.INT64, False))
    rb.add_column(Column.from_primitive[DType.int64](k^))
    sb.add_field(Field("v", ArrowType.FLOAT64, True))
    rb.add_column(Column.from_primitive[DType.float64](v^))
    sb.add_field(Field("s", ArrowType.STRING, True))
    rb.add_column(Column.from_string(StringArray.from_strings_with_validity(strs, valid)))
    sb.add_field(Field("b", ArrowType.BOOL, True))
    rb.add_column(Column.from_boolean(b))
    sb.add_field(Field("d", ArrowType.DATE32, True))
    rb.add_column(
        Column.from_primitive_with_arrow_type[DType.int32](d^, ArrowType.DATE32)
    )
    sb.add_field(Field.decimal128("m", 12, 2, True))
    rb.add_column(Column.from_decimal128(m^))
    return rb.build(sb.build())


def _put(path: String, batch: RecordBatch, rows_per_group: Int) raises:
    var bytes = write_record_batch_to_parquet_bytes(batch, max_rows_per_rg=rows_per_group)
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()




def _parquet_context() raises -> EngineContext:
    var ctx = _new_context()
    var path = _dir("input") + "/t.parquet"
    _put(path, _parquet_table(), 16)
    register_parquet(ctx, "t", path)
    return ctx^


def _ok(mut ctx: EngineContext, sql: String) raises -> RecordBatch:
    var out = run_sql(ctx, sql)
    if out.refusal:
        assert_true(
            False,
            "refused at " + out.refusal.value().step + ": "
            + out.refusal.value().reason + " -- " + sql,
        )
    assert_equal(len(out.batches), 1)
    return out.batches.pop(0)


def _query_text(mut ctx: EngineContext, sql: String) raises -> String:
    return render_batch(_ok(ctx, sql), CanonPolicy()).to_text()


def _copy_parquet(mut ctx: EngineContext, sql: String, rows: Int) raises:
    """Run the COPY `sql` and check its answer: one row, one BIGINT NOT NULL
    column `Count` holding `rows`."""
    var batch = _ok(ctx, sql)
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.num_columns(), 1)
    assert_equal(batch.schema.field_name(0), String(COPY_COUNT_COLUMN))
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.INT64)
    assert_true(not batch.schema.field_nullable(0))
    assert_equal(Int(batch.column_at(0).as_primitive[DType.int64]().get(0)), rows)


def _refusal(mut ctx: EngineContext, sql: String, step: String, reason: String) raises:
    var out = run_sql(ctx, sql)
    assert_true(Bool(out.refusal), "not refused: " + sql)
    assert_equal(out.refusal.value().step, step, sql)
    assert_equal(out.refusal.value().reason, reason, sql)


def _text_table() raises -> RecordBatch:
    var k = PrimitiveArray[DType.int64].allocate(4)
    var v = PrimitiveArray[DType.float64].allocate_nullable(4)
    var b = BooleanArray.allocate_nullable(4)
    var d = PrimitiveArray[DType.int32].allocate_nullable(4)
    var m = Decimal128Array.allocate_nullable(4, 12, 2)
    for x in range(4):
        k.set(x, Int64(x))
    v.set(0, 3.0)
    v._set_null(1)
    v.set(2, 1e16)
    v.set(3, -0.5)
    var strs = List[String]()
    strs.append("x,y")
    strs.append("")
    strs.append("")
    strs.append('say "hi"')
    var valid = List[Bool]()
    valid.append(True)
    valid.append(True)
    valid.append(False)
    valid.append(True)
    b.set(0, True)
    b._set_null(1)
    b.set(2, False)
    b.set(3, True)
    d.set(0, 0)
    d.set(1, -1)
    d._set_null(2)
    d.set(3, 19000)
    m.set_i128(0, Scalar[DType.int128](1250))
    m.set_i128(1, Scalar[DType.int128](-5))
    m.set_i128(2, Scalar[DType.int128](0))
    m.set_null(3)
    var sb = SchemaBuilder()
    var rb = RecordBatchBuilder()
    sb.add_field(Field("k", ArrowType.INT64, False))
    rb.add_column(Column.from_primitive[DType.int64](k^))
    sb.add_field(Field("v", ArrowType.FLOAT64, True))
    rb.add_column(Column.from_primitive[DType.float64](v^))
    sb.add_field(Field("s", ArrowType.STRING, True))
    rb.add_column(Column.from_string(StringArray.from_strings_with_validity(strs, valid)))
    sb.add_field(Field("b", ArrowType.BOOL, True))
    rb.add_column(Column.from_boolean(b))
    sb.add_field(Field("d", ArrowType.DATE32, True))
    rb.add_column(
        Column.from_primitive_with_arrow_type[DType.int32](d^, ArrowType.DATE32)
    )
    sb.add_field(Field.decimal128("m", 12, 2, True))
    rb.add_column(Column.from_decimal128(m^))
    return rb.build(sb.build())


# The table `times`, 5 rows, k BIGINT NOT NULL 0..4 and nullable columns,
# all NULL in row 0: us TIMESTAMP_US, ms TIMESTAMP_MS, ns TIMESTAMP_NS,
# s TIMESTAMP_S, utc TIMESTAMP_US with the time zone "UTC", i8 TINYINT and
# u64 UBIGINT. Rows 1..4 hold the epoch, a tick before it, fractions, year 1
# BC, each unit's extremes as DuckDB holds them, and INT64's largest and its
# negation (DuckDB's infinity and -infinity).


def _text_context() raises -> EngineContext:
    var ctx = EngineContext(EngineOptions(worker_count=2))
    var path = _dir("text_input") + "/t.parquet"
    var bytes = write_record_batch_to_parquet_bytes(_text_table())
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()
    register_parquet(ctx, "t", path)
    return ctx^


def _copy_csv(mut ctx: EngineContext, sql: String, rows: Int) raises:
    """Run the COPY `sql` and check its answer: one row, one BIGINT NOT NULL
    column `Count` holding `rows`."""
    var out = run_sql(ctx, sql)
    if out.refusal:
        assert_true(
            False,
            "refused at " + out.refusal.value().step + ": "
            + out.refusal.value().reason + " -- " + sql,
        )
    assert_equal(len(out.batches), 1)
    ref batch = out.batches[0]
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.schema.field_name(0), String(COPY_COUNT_COLUMN))
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.INT64)
    assert_equal(Int(batch.column_at(0).as_primitive[DType.int64]().get(0)), rows)



def test_refused_copies_touch_no_file() raises:
    var ctx = _parquet_context()
    var d = _dir("refused")
    var txt = d + "/out.txt"
    _refusal(
        ctx, "COPY t TO '" + txt + "'", String(STEP_PARSE),
        String(COPY_FORMAT_NOT_INFERRED) + ": COPY ... TO '" + txt
        + "' has no FORMAT, and its extension is not .parquet, .csv, .json,"
        " .jsonl or .ndjson; add (FORMAT parquet), (FORMAT csv) or"
        " (FORMAT json)",
    )
    _refusal(
        ctx, "COPY t TO 's3://bucket/out.parquet'", String(STEP_BIND),
        String(STORAGE_URL_REFUSED)
        + ": COPY ... TO 's3://bucket/out.parquet': only a local file path is written",
    )
    _refusal(
        ctx, "CREATE TABLE c AS SELECT k FROM t", String(STEP_BIND),
        String(STATEMENT_NOT_A_QUERY)
        + ": CREATE TABLE AS writes into a catalog table, and no catalog is"
        " bound; write COPY (<query>) TO '<file>.parquet' to write a file",
    )
    var tm = PrimitiveArray[DType.int64].allocate(2)
    tm.set(0, 0)
    tm.set(1, 45_045_000_000)
    var sb = SchemaBuilder()
    sb.add_field(Field("tm", ArrowType.TIME64_US, False))
    var rb = RecordBatchBuilder()
    rb.add_column(
        Column.from_primitive_with_arrow_type[DType.int64](tm^, ArrowType.TIME64_US)
    )
    ctx.catalog.add_in_memory("clock", rb.build(sb.build()))
    var tmp = d + "/tm.parquet"
    _refusal(
        ctx, "COPY clock TO '" + tmp + "'", String(STEP_EXECUTE),
        String(COPY_TYPE_UNSUPPORTED) + ": COPY ... TO '" + tmp
        + "': column 'tm' has type " + String(ArrowType.TIME64_US)
        + ", which is not written to Parquet yet",
    )
    var big = Int64.MAX // 1_000_000 + 1
    var secs = PrimitiveArray[DType.int64].from_list([Int64(0), big])
    var ssb = SchemaBuilder()
    ssb.add_field(Field("at", ArrowType.TIMESTAMP_S, False))
    var srb = RecordBatchBuilder()
    srb.add_column(
        Column.from_primitive_with_arrow_type[DType.int64](secs^, ArrowType.TIMESTAMP_S)
    )
    ctx.catalog.add_in_memory("far", srb.build(ssb.build()))
    var farp = d + "/far.parquet"
    _refusal(
        ctx, "COPY far TO '" + farp + "'", String(STEP_EXECUTE),
        String("parquet writer: column 'at' row 1 holds the TIMESTAMP_S value ")
        + String(big) + ", whose microseconds do not fit in an INT64 (a Parquet"
        " timestamp has no seconds unit, so seconds are written as"
        " microseconds)",
    )
    _assert_only(d, List[String]())
    _copy_parquet(ctx, "COPY t TO '" + d + "/after.parquet'", _ROWS)


def test_a_failed_parquet_write_leaves_the_old_file() raises:
    var ctx = _parquet_context()
    var d = _dir("full")
    var f = d + "/out.parquet"
    _copy_parquet(ctx, "COPY (SELECT * FROM t WHERE k < 10) TO '" + f + "'", 10)
    var old = _query_text(ctx, "SELECT * FROM '" + f + "' ORDER BY k")
    external_call["komira_fs_test_inject_write_failure", NoneType](_INJECT_WRITE)
    var out = run_sql(ctx, "COPY t TO '" + f + "'")
    external_call["komira_fs_test_inject_write_failure", NoneType](_INJECT_NONE)
    assert_true(Bool(out.refusal))
    assert_equal(out.refusal.value().step, String(STEP_EXECUTE))
    assert_equal(
        out.refusal.value().reason,
        String(STORAGE_IO) + ": write '" + f + "': write failed: errno 28 (ENOSPC)",
    )
    assert_equal(_query_text(ctx, "SELECT * FROM '" + f + "' ORDER BY k"), old)
    _assert_only(d, ["out.parquet"])
    _copy_parquet(ctx, "COPY t TO '" + f + "'", _ROWS)
    assert_equal(
        _query_text(ctx, "SELECT * FROM '" + f + "' ORDER BY k"),
        _query_text(ctx, "SELECT * FROM t ORDER BY k"),
    )




def test_refused_text_copies_touch_no_file() raises:
    var ctx = _text_context()
    var d = _dir("text_refused")
    var lz = d + "/out.csv.lz4"
    _refusal(
        ctx, "COPY t TO '" + lz + "' (FORMAT csv, COMPRESSION lz4)", String(STEP_BIND),
        String(COPY_COMPRESSION_UNSUPPORTED) + ": COPY ... TO '" + lz
        + "' (FORMAT csv, COMPRESSION lz4): CSV and JSON are written"
        " uncompressed, with gzip or with zstd",
    )
    var jlz = d + "/out.json"
    _refusal(
        ctx, "COPY t TO '" + jlz + "' (COMPRESSION lz4)", String(STEP_BIND),
        String(COPY_COMPRESSION_UNSUPPORTED) + ": COPY ... TO '" + jlz
        + "' (FORMAT json, COMPRESSION lz4): CSV and JSON are written"
        " uncompressed, with gzip or with zstd",
    )
    var tm = PrimitiveArray[DType.int64].allocate(2)
    tm.set(0, 0)
    tm.set(1, 45_045_000_000)
    var sb = SchemaBuilder()
    sb.add_field(Field("tm", ArrowType.TIME64_US, False))
    var rb = RecordBatchBuilder()
    rb.add_column(
        Column.from_primitive_with_arrow_type[DType.int64](tm^, ArrowType.TIME64_US)
    )
    ctx.catalog.add_in_memory("clock", rb.build(sb.build()))
    var tc = d + "/tm.csv"
    _refusal(
        ctx, "COPY clock TO '" + tc + "'", String(STEP_EXECUTE),
        String(COPY_TYPE_UNSUPPORTED) + ": COPY ... TO '" + tc
        + "': column 'tm' has type " + String(ArrowType.TIME64_US)
        + ", which is not written to CSV yet",
    )
    var tj = d + "/tm.json"
    _refusal(
        ctx, "COPY clock TO '" + tj + "'", String(STEP_EXECUTE),
        String(COPY_TYPE_UNSUPPORTED) + ": COPY ... TO '" + tj
        + "': column 'tm' has type " + String(ArrowType.TIME64_US)
        + ", which is not written to JSON yet",
    )
    var dup = d + "/dup.json"
    _refusal(
        ctx, "COPY (SELECT k, s, k FROM t) TO '" + dup + "'", String(STEP_EXECUTE),
        String(COPY_DUPLICATE_COLUMN) + ": COPY ... TO '" + dup
        + "': the result has two columns named 'k'; give each column of a"
        " JSON file its own name (AS)",
    )
    _assert_only(d, List[String]())
    _copy_csv(ctx, "COPY " + _ALL + " TO '" + d + "/after.csv'", 4)
    assert_equal(_file_text(d + "/after.csv"), String(_CSV))


def test_a_failed_text_write_leaves_the_old_file() raises:
    var ctx = _text_context()
    var d = _dir("text_full")
    var f = d + "/out.csv"
    _copy_csv(ctx, "COPY (SELECT k FROM t ORDER BY k) TO '" + f + "'", 4)
    external_call["komira_fs_test_inject_write_failure", NoneType](_INJECT_WRITE)
    var out = run_sql(ctx, "COPY " + _ALL + " TO '" + f + "'")
    external_call["komira_fs_test_inject_write_failure", NoneType](_INJECT_NONE)
    assert_true(Bool(out.refusal))
    assert_equal(out.refusal.value().step, String(STEP_EXECUTE))
    assert_equal(
        out.refusal.value().reason,
        String(STORAGE_IO) + ": write '" + f + "': write failed: errno 28 (ENOSPC)",
    )
    assert_equal(_file_text(f), String("k\n0\n1\n2\n3\n"))
    _assert_only(d, ["out.csv"])
    _copy_csv(ctx, "COPY " + _ALL + " TO '" + f + "'", 4)
    assert_equal(_file_text(f), String(_CSV))
    var missing = d + "/no_such_dir/out.json"
    _refusal(
        ctx, "COPY t TO '" + missing + "'", String(STEP_EXECUTE),
        String(STORAGE_NOT_FOUND) + ": write '" + missing + "': the directory '"
        + d + "/no_such_dir' does not exist",
    )
    _assert_only(d, ["out.csv"])




def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
