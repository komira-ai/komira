# =============================================================================
# libkomira: COPY ... TO a local Parquet file
# =============================================================================
#
# Covers: COPY ... TO a local Parquet file, run by the published libkomira,
# answers one BIGINT NOT NULL row `Count`; the file read back equals the query
# that wrote it (a table of BIGINT, DOUBLE, VARCHAR, BOOLEAN, DATE and
# DECIMAL columns with NULLs, a query, an empty result, 130,000 rows in two row
# groups, a COPY over the file it reads, a relative path), and its footer names
# the codec asked for, for each of the six (every codec as the footer names
# it); TIMESTAMP_US, _MS, _NS and _S columns, a zoned one, TINYINT and UBIGINT
# read back with their types (seconds as microseconds), time zone and values,
# and the footer carries each timestamp's unit and UTC flag; a missing
# directory and a directory at the path are named refusals of libkomira at its
# execute step that leave no temporary file.
#
# Each COPY is parsed and bound in this process (`parse_sql`, `bind_statement`
# against the catalog of komira_sql_door's `SqlDoor`), its plan is encoded with
# the statement's write target (`plan_to_bytes_with_write_target`) and the
# bytes are run by libkomira (`komira_plan_stream`). A query that reads a file
# back goes through `SqlDoor.ask`. A refusal of libkomira is compared by its
# step and its whole message, which has the step's name in front.
#
# Each test writes into its own directory under test_tmpdir() and lists it
# afterwards, so a temporary file left behind, or a file a refused COPY should
# not have made, fails the test. A file is read back through the door (a table
# registered on the file, or the path in FROM) and compared with the query that
# wrote it as canonical text: names, types and every row, in ORDER BY k.
# DuckDB reading the same files is `test_copy_readback_duckdb`.
#
# A linked test cannot register an in-memory table, so the table `times` is
# written to a Parquet file first and the COPY reads that file. A TIMESTAMP_S
# column is written to that file as microseconds (Parquet has no seconds unit),
# so the COPY under test reads it as TIMESTAMP_US and its own seconds unit is
# not reached here.
#
# Cases that stay in test_run_sql_copy_failures, which runs the engine in the
# test's process: the refused COPYs that touch no file (a TIME column exists
# only in memory, and so does a TIMESTAMP_S value past the microsecond range),
# and the full disk injected through the file system's test seam.
#
# The table `t` is 50 rows in row groups of 16: k BIGINT NOT NULL 0..49, and
# nullable v DOUBLE, s VARCHAR (NULL and the empty string both occur), b
# BOOLEAN, d DATE (before and after the epoch) and m DECIMAL(12, 2).
#
# What each test proves:
#   * test_a_copied_table_reads_back_equal: `COPY t TO '<dir>/all.parquet'`
#     answers one row, one BIGINT NOT NULL column `Count` holding 50; the file
#     read back equals `SELECT * FROM t`, by table name and by path.
#   * test_a_copied_query_reads_back_equal: the rows, names and types of
#     `COPY (SELECT k, v * 2 AS w, s FROM t WHERE k >= 30)`, and `Count` 20.
#   * test_every_codec_is_the_footers_codec: no option and snappy, uncompressed,
#     zstd, gzip, lz4 and lz4_raw each read back equal, and every column chunk
#     of the footer names the codec asked for (lz4 is LZ4_RAW).
#   * test_an_empty_result_writes_the_schema: `Count` 0, and the file reads
#     back as no rows with every column's name and type.
#   * test_a_result_past_one_row_group: 130,000 rows give `Count` 130000, a
#     footer of two row groups and the same count, min and max read back.
#   * test_a_copy_replaces_the_file_it_reads: a COPY from `'<f>'` to `'<f>'`
#     answers its rows, the next query reads the new file, and the directory
#     holds only it.
#   * test_a_relative_destination_is_the_working_directory: `TO 'rel.parquet'`
#     is written where the process runs.
#   * test_timestamps_and_narrow_integers_read_back: the table `times`
#     (below) written to a Parquet file, copied from it and read back: each column
#     keeps its type (TIMESTAMP_US, _MS and _NS, TINYINT, UBIGINT; the zoned
#     column keeps its time zone) and every value and NULL, including the
#     epoch, a tick before it, year 1 BC, each unit's extremes and INT64's
#     largest and its negation; a TIMESTAMP_S column reads back as
#     TIMESTAMP_US holding each second times a million.
#   * test_the_footer_carries_each_unit: the same file's footer gives each
#     timestamp leaf its LogicalType unit (MICROS, MILLIS, NANOS, MICROS for
#     seconds, MICROS), isAdjustedToUTC only on the zoned column, and the
#     ConvertedType TIMESTAMP_MICROS or TIMESTAMP_MILLIS (none for
#     nanoseconds); TINYINT is INT_8 and UBIGINT UINT_64. Catches a unit off
#     by 1000, which no reader can tell from the values alone.
#   * test_a_missing_directory_and_a_directory_at_the_path: STORAGE_NOT_FOUND
#     and STORAGE_IO (rename, EISDIR) at `execute` by exact message; nothing is
#     created and the directory at the path stays; the context runs on.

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
from arrow.write_target import WriteTarget
from byte_buffer.byte_view import ByteView
from komira_plan_harness import CanonPolicy, render_batch
from komira_so_door import REFUSED_AT_EXECUTE
from komira_sql_door import SqlDoor, only_batch
from parquet.metadata_parser import parse_full_metadata
from parquet_api.metadata import FileMetaData
from parquet_api.types import CompressionCodec
from parquet_footers.parquet_footers import ParquetFooters
from parquet_writer.record_batch_writer import write_record_batch_to_parquet_bytes
from plan_wire import plan_to_bytes_with_write_target
from runtime_paths import test_tmpdir
from sql.sql_binder import bind_statement
from sql.sql_parser import parse_sql
from sql.sql_token import tokenize

comptime _STORAGE_IO = "STORAGE_IO"
comptime _STORAGE_NOT_FOUND = "STORAGE_NOT_FOUND"

comptime _ROWS = 50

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


def _new_door() raises -> SqlDoor:
    return SqlDoor.open(workers=2)


def _table() raises -> RecordBatch:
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


def _keys(n: Int) raises -> RecordBatch:
    var k = PrimitiveArray[DType.int64].allocate(n)
    for x in range(n):
        k.set(x, Int64(x))
    var sb = SchemaBuilder()
    sb.add_field(Field("k", ArrowType.INT64, False))
    var rb = RecordBatchBuilder()
    rb.add_column(Column.from_primitive[DType.int64](k^))
    return rb.build(sb.build())


def _put(path: String, batch: RecordBatch, rows_per_group: Int) raises:
    var bytes = write_record_batch_to_parquet_bytes(batch, max_rows_per_rg=rows_per_group)
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()


# The table `times`, 5 rows, k BIGINT NOT NULL 0..4 and nullable columns,
# all NULL in row 0: us TIMESTAMP_US, ms TIMESTAMP_MS, ns TIMESTAMP_NS,
# s TIMESTAMP_S, utc TIMESTAMP_US with the time zone "UTC", i8 TINYINT and
# u64 UBIGINT. Rows 1..4 hold the epoch, a tick before it, fractions, year 1
# BC, each unit's extremes as DuckDB holds them, and INT64's largest and its
# negation (DuckDB's infinity and -infinity).
comptime _TIMES_ROWS = 5


def _times_column(
    mut sb: SchemaBuilder,
    mut rb: RecordBatchBuilder,
    name: String,
    at: ArrowType,
    tz: String,
    values: List[Int64],
) raises:
    var arr = PrimitiveArray[DType.int64].allocate_nullable(_TIMES_ROWS)
    arr._set_null(0)
    for r in range(1, _TIMES_ROWS):
        arr.set(r, values[r - 1])
    sb.add_field(Field.timestamp(name, at, tz, True))
    rb.add_column(Column.from_primitive_with_arrow_type[DType.int64](arr^, at))


def _times() raises -> RecordBatch:
    var sb = SchemaBuilder()
    var rb = RecordBatchBuilder()
    var k = PrimitiveArray[DType.int64].allocate(_TIMES_ROWS)
    for x in range(_TIMES_ROWS):
        k.set(x, Int64(x))
    sb.add_field(Field("k", ArrowType.INT64, False))
    rb.add_column(Column.from_primitive[DType.int64](k^))
    _times_column(sb, rb, "us", ArrowType.TIMESTAMP_US, "", [
        0, -62135683200000000, 9223372036854775806, -9223372022400000000,
    ])
    _times_column(sb, rb, "ms", ArrowType.TIMESTAMP_MS, "", [
        -1, 1441369845120, Int64.MAX, -9223372022400000,
    ])
    _times_column(sb, rb, "ns", ArrowType.TIMESTAMP_NS, "", [
        1441369845123456789, -1, -Int64.MAX, 9223286400000000000,
    ])
    _times_column(sb, rb, "s", ArrowType.TIMESTAMP_S, "", [
        -1, 9223372036854, -9223372022400, 0,
    ])
    _times_column(sb, rb, "utc", ArrowType.TIMESTAMP_US, "UTC", [
        1441369845123456, -1, Int64.MAX, -62135683200000000,
    ])
    var i8 = PrimitiveArray[DType.int8].allocate_nullable(_TIMES_ROWS)
    var u64 = PrimitiveArray[DType.uint64].allocate_nullable(_TIMES_ROWS)
    i8._set_null(0)
    u64._set_null(0)
    var i8s: List[Int8] = [-128, 127, 0, -1]
    var u64s: List[UInt64] = [UInt64.MAX, 9223372036854775808, 0, 1]
    for r in range(1, _TIMES_ROWS):
        i8.set(r, i8s[r - 1])
        u64.set(r, u64s[r - 1])
    sb.add_field(Field("i8", ArrowType.INT8, True))
    rb.add_column(Column.from_primitive[DType.int8](i8^))
    sb.add_field(Field("u64", ArrowType.UINT64, True))
    rb.add_column(Column.from_primitive[DType.uint64](u64^))
    return rb.build(sb.build())


def _context_with_t() raises -> SqlDoor:
    var door = _new_door()
    var path = _dir("input") + "/t.parquet"
    _put(path, _table(), 16)
    door.register_parquet("t", path)
    return door^


def _ok(mut door: SqlDoor, sql: String) raises -> RecordBatch:
    var out = door.ask(sql)
    if out.refused():
        assert_true(
            False,
            "refused at " + out.step + ": " + out.reason + " -- " + sql,
        )
    assert_equal(out.table.value().num_chunks(), 1)
    return only_batch(out.table.take())


def _text(mut door: SqlDoor, sql: String) raises -> String:
    return render_batch(_ok(door, sql), CanonPolicy()).to_text()


def _copy_bytes(mut door: SqlDoor, sql: String) raises -> List[UInt8]:
    """The plan of the COPY `sql`, bound here and encoded with the
    statement's write target."""
    var statement = parse_sql(tokenize(sql))
    var bound = bind_statement(statement, door.catalog, ParquetFooters())
    var target = WriteTarget(
        bound.dest_path, bound.fmt, bound.codec, bound.partition_by.copy()
    )
    return plan_to_bytes_with_write_target(bound.take_plan(), target)


def _run_copy(mut door: SqlDoor, sql: String) raises -> RecordBatch:
    return only_batch(door.door.run(_copy_bytes(door, sql)))


def _copy(mut door: SqlDoor, sql: String, rows: Int) raises:
    """Run the COPY `sql` and check its answer: one row, one BIGINT NOT NULL
    column `Count` holding `rows`."""
    var batch = _run_copy(door, sql)
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.num_columns(), 1)
    assert_equal(batch.schema.field_name(0), "Count")
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.INT64)
    assert_true(not batch.schema.field_nullable(0))
    assert_equal(Int(batch.column_at(0).as_primitive[DType.int64]().get(0)), rows)


def _refusal(mut door: SqlDoor, sql: String, reason: String) raises:
    """libkomira refuses the COPY `sql` at its execute step; its message is
    the step's name, then `reason`."""
    var r = door.door.refusal(_copy_bytes(door, sql))
    assert_true(r.status < 0, "not refused: " + sql)
    assert_equal(r.step, REFUSED_AT_EXECUTE, sql)
    assert_equal(r.message, "execute: " + reason, sql)


def _footer(path: String) raises -> FileMetaData:
    var fh = open(path, "r")
    var bytes = fh.read_bytes()
    fh^.close()
    var n = len(bytes)
    var flen = (
        Int(bytes[n - 8])
        | (Int(bytes[n - 7]) << 8)
        | (Int(bytes[n - 6]) << 16)
        | (Int(bytes[n - 5]) << 24)
    )
    # SAFETY: the view covers the `flen` footer bytes inside `bytes`, which
    # outlives the parse; the parser copies what it keeps.
    var view = ByteView(bytes.unsafe_ptr() + (n - 8 - flen), flen)
    return parse_full_metadata(view)


def test_a_copied_table_reads_back_equal() raises:
    var door = _context_with_t()
    var d = _dir("table")
    _copy(door, "COPY t TO '" + d + "/all.parquet'", _ROWS)
    _assert_only(d, ["all.parquet"])
    door.register_parquet("back", d + "/all.parquet")
    var want = _text(door, "SELECT * FROM t ORDER BY k")
    assert_equal(_text(door, "SELECT * FROM back ORDER BY k"), want)
    assert_equal(_text(door, "SELECT * FROM '" + d + "/all.parquet' ORDER BY k"), want)


def test_a_copied_query_reads_back_equal() raises:
    var door = _context_with_t()
    var d = _dir("query")
    var q = String("SELECT k, v * 2 AS w, s FROM t WHERE k >= 30")
    _copy(door, "COPY (" + q + ") TO '" + d + "/q.parquet'", 20)
    assert_equal(
        _text(door, "SELECT * FROM '" + d + "/q.parquet' ORDER BY k"),
        _text(door, q + " ORDER BY k"),
    )
    _assert_only(d, ["q.parquet"])


def test_every_codec_is_the_footers_codec() raises:
    var door = _context_with_t()
    var d = _dir("codecs")
    var options: List[String] = [
        "", "(COMPRESSION snappy)", "(FORMAT parquet, COMPRESSION uncompressed)",
        "(COMPRESSION zstd)", "(COMPRESSION gzip)", "(COMPRESSION lz4)",
        "(COMPRESSION lz4_raw)",
    ]
    var codecs: List[CompressionCodec] = [
        CompressionCodec.SNAPPY, CompressionCodec.SNAPPY,
        CompressionCodec.UNCOMPRESSED, CompressionCodec.ZSTD,
        CompressionCodec.GZIP, CompressionCodec.LZ4_RAW, CompressionCodec.LZ4_RAW,
    ]
    var want = _text(door, "SELECT * FROM t ORDER BY k")
    for i in range(len(options)):
        var path = d + "/c" + String(i) + ".parquet"
        _copy(door, "COPY t TO '" + path + "' " + options[i], _ROWS)
        assert_equal(_text(door, "SELECT * FROM '" + path + "' ORDER BY k"), want, options[i])
        var meta = _footer(path)
        assert_true(len(meta.row_groups) >= 1)
        for rg in range(len(meta.row_groups)):
            for c in range(len(meta.row_groups[rg].columns)):
                assert_true(
                    meta.row_groups[rg].columns[c].meta_data.codec == codecs[i],
                    options[i] + ": codec of column " + String(c),
                )


def test_an_empty_result_writes_the_schema() raises:
    var door = _context_with_t()
    var d = _dir("empty")
    var q = String("SELECT * FROM t WHERE k < 0")
    _copy(door, "COPY (" + q + ") TO '" + d + "/none.parquet'", 0)
    var back = _ok(door, "SELECT * FROM '" + d + "/none.parquet'")
    assert_equal(back.num_rows(), 0)
    assert_equal(render_batch(back, CanonPolicy()).to_text(), _text(door, q))
    _assert_only(d, ["none.parquet"])


def test_a_result_past_one_row_group() raises:
    var door = _new_door()
    var d = _dir("big")
    var src = d + "/src.parquet"
    _put(src, _keys(130_000), 50_000)
    _copy(door, "COPY (SELECT k FROM '" + src + "') TO '" + d + "/big.parquet'", 130_000)
    assert_equal(len(_footer(d + "/big.parquet").row_groups), 2)
    var q = String(" SELECT count(*) AS n, min(k) AS lo, max(k) AS hi FROM '")
    assert_equal(_text(door, q + d + "/big.parquet'"), _text(door, q + src + "'"))
    _assert_only(d, ["big.parquet", "src.parquet"])


def test_a_copy_replaces_the_file_it_reads() raises:
    var door = _new_door()
    var d = _dir("self")
    var f = d + "/self.parquet"
    _put(f, _keys(50), 16)
    _copy(door, "COPY (SELECT k FROM '" + f + "' WHERE k < 10) TO '" + f + "'", 10)
    var back = _ok(door, "SELECT count(*) AS n, max(k) AS hi FROM '" + f + "'")
    assert_equal(Int(back.column_at(0).as_primitive[DType.int64]().get(0)), 10)
    assert_equal(Int(back.column_at(1).as_primitive[DType.int64]().get(0)), 9)
    _assert_only(d, ["self.parquet"])


def test_a_relative_destination_is_the_working_directory() raises:
    var door = _context_with_t()
    var d = _dir("relative")
    var c = d.copy()
    # SAFETY: `c` is a local that outlives the call; chdir copies the path.
    assert_equal(external_call["chdir", Int32](c.as_c_string_span().ptr()), 0)
    var out = _run_copy(door, "COPY t TO 'rel.parquet'")
    var back = test_tmpdir()
    # SAFETY: as above.
    assert_equal(external_call["chdir", Int32](back.as_c_string_span().ptr()), 0)
    assert_equal(out.num_rows(), 1)
    _assert_only(d, ["rel.parquet"])
    assert_equal(
        _text(door, "SELECT * FROM '" + d + "/rel.parquet' ORDER BY k"),
        _text(door, "SELECT * FROM t ORDER BY k"),
    )


def _times_file(mut door: SqlDoor, name: String) raises -> String:
    """Write the table `times` to a Parquet file, COPY it from there to
    `<dir name>/times.parquet` and return that file's path."""
    var src = _dir(name + "_src") + "/times.parquet"
    _put(src, _times(), 16)
    var d = _dir(name)
    var f = d + "/times.parquet"
    _copy(door, "COPY (SELECT * FROM '" + src + "') TO '" + f + "'", _TIMES_ROWS)
    _assert_only(d, ["times.parquet"])
    return f^


def test_timestamps_and_narrow_integers_read_back() raises:
    var door = _new_door()
    var f = _times_file(door, "times")
    var back = _ok(door, "SELECT * FROM '" + f + "' ORDER BY k")
    var want = _times()
    assert_equal(back.num_rows(), _TIMES_ROWS)
    assert_equal(back.num_columns(), want.num_columns())
    var types: List[ArrowType] = [
        ArrowType.INT64, ArrowType.TIMESTAMP_US, ArrowType.TIMESTAMP_MS,
        ArrowType.TIMESTAMP_NS, ArrowType.TIMESTAMP_US, ArrowType.TIMESTAMP_US,
        ArrowType.INT8, ArrowType.UINT64,
    ]
    for c in range(back.num_columns()):
        var w = back.schema.field_name(c)
        assert_equal(w, want.schema.field_name(c))
        assert_true(back.schema.field_arrow_type(c) == types[c], w)
        assert_equal(back.schema.field_tz(c), String("UTC") if w == "utc" else String(""), w)
    for c in range(1, 6):
        var w = back.schema.field_name(c)
        var got = back.column_at(c).as_primitive[DType.int64]()
        var put = want.column_at(c).as_primitive[DType.int64]()
        assert_true(got.is_null(0), w)
        for r in range(1, _TIMES_ROWS):
            var scale = Int64(1_000_000) if w == "s" else Int64(1)
            assert_equal(got.get(r), put.get(r) * scale, w + " row " + String(r))
    var i8 = back.column_at(6).as_primitive[DType.int8]()
    var u64 = back.column_at(7).as_primitive[DType.uint64]()
    var i8_put = want.column_at(6).as_primitive[DType.int8]()
    var u64_put = want.column_at(7).as_primitive[DType.uint64]()
    assert_true(i8.is_null(0))
    assert_true(u64.is_null(0))
    for r in range(1, _TIMES_ROWS):
        assert_equal(i8.get(r), i8_put.get(r), "i8 row " + String(r))
        assert_equal(u64.get(r), u64_put.get(r), "u64 row " + String(r))


def test_the_footer_carries_each_unit() raises:
    var door = _new_door()
    var meta = _footer(_times_file(door, "footer"))
    # Leaf c + 1 is column c: k, us, ms, ns, s, utc, i8, u64.
    var units: List[Int] = [2, 1, 3, 2, 2]
    var converted: List[Int] = [10, 9, -1, 10, 10]
    for c in range(1, 6):
        ref leaf = meta.schema[c + 1]
        assert_equal(leaf.logical_timestamp_unit.value(), units[c - 1], leaf.name)
        assert_equal(leaf.logical_timestamp_is_utc.value(), leaf.name == "utc", leaf.name)
        if converted[c - 1] < 0:
            assert_true(not leaf.converted_type, leaf.name)
        else:
            assert_equal(leaf.converted_type.value(), converted[c - 1], leaf.name)
    assert_true(not meta.schema[1].logical_timestamp_unit)
    assert_equal(meta.schema[7].converted_type.value(), 15)
    assert_equal(meta.schema[8].converted_type.value(), 14)


def test_a_missing_directory_and_a_directory_at_the_path() raises:
    var door = _context_with_t()
    var d = _dir("paths")
    var missing = d + "/no_such_dir/out.parquet"
    _refusal(
        door, "COPY t TO '" + missing + "'",
        String(_STORAGE_NOT_FOUND) + ": write '" + missing + "': the directory '"
        + d + "/no_such_dir' does not exist",
    )
    var at_dir = d + "/taken.parquet"
    makedirs(at_dir, exist_ok=True)
    _refusal(
        door, "COPY t TO '" + at_dir + "'",
        String(_STORAGE_IO) + ": write '" + at_dir + "': rename failed: errno 21 (EISDIR)",
    )
    _assert_only(d, ["taken.parquet"])
    _assert_only(at_dir, List[String]())
    _copy(door, "COPY t TO '" + d + "/fine.parquet'", _ROWS)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
