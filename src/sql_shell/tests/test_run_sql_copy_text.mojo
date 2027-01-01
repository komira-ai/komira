# =============================================================================
# libkomira: COPY ... TO a local CSV or newline-delimited JSON file
# =============================================================================
#
# Each COPY is parsed and bound in this process (`parse_sql`, `bind_statement`
# against the catalog of komira_sql_door's `SqlDoor`), its plan is encoded with
# the statement's write target (`plan_to_bytes_with_write_target`) and the bytes
# are run by the published libkomira (`komira_plan_stream`).
#
# Covers: COPY ... TO a local CSV or newline-delimited JSON file through
# libkomira writes the bytes DuckDB writes for a table of BIGINT, DOUBLE,
# VARCHAR, BOOLEAN, DATE and DECIMAL columns with NULLs (the empty string,
# quoting) and for a filtered query; the format from .csv, .json, .ndjson,
# .jsonl or FORMAT; gzip and zstd from the extension or COMPRESSION; an empty
# result as DuckDB writes it; timestamps of every unit, a zoned one, TINYINT
# and UBIGINT as DuckDB writes them; a query with no FROM.
#
# Two cases are in test_run_sql_copy_failures, a test of run_sql_tests:
# test_refused_text_copies_touch_no_file (its TIME
# column exists only in memory, and a linked test cannot register one) and
# test_a_failed_text_write_leaves_the_old_file (it injects a full disk into the
# engine's own process).
#
# Each test writes into its own directory under test_tmpdir() and lists it
# afterwards, so a temporary file left behind fails the test. Each file is
# read back as bytes and compared with the exact text DuckDB's COPY writes for
# the same rows
# (`engine_write_text` says how each value is written;
# `test_copy_text_encoding` holds every rule, `test_copy_readback_duckdb` has
# the pinned DuckDB read komira's files).
#
# The table `t` is a Parquet file of 4 rows: k BIGINT NOT NULL 0..3, and
# nullable v DOUBLE, s VARCHAR (a comma, the empty string, NULL and quotes),
# b BOOLEAN, d DATE (before and after the epoch) and m DECIMAL(12, 2), each
# NULL in one row.
#
# What each test proves:
#   * test_a_table_as_csv_and_json: `COPY (SELECT * FROM t ORDER BY k)` to
#     `.csv` and `.json` answers `Count` 4 and writes DuckDB's bytes; `.ndjson`
#     and `.jsonl` are JSON; FORMAT csv and FORMAT json write those bytes to a
#     destination whose extension names no format. Catches a format taken
#     from the wrong place and any cell, separator or line end that differs.
#   * test_a_filtered_query: a WHERE and a projection: only the rows and
#     columns the query answers, `Count` 2. Catches a selection mask ignored.
#   * test_compression_from_the_destination_and_the_option: `.csv.gz` and
#     `.json.gz` are gzip, `.csv.zst` and `.json.zst` zstd, each
#     decompressing to the uncompressed file's bytes; COMPRESSION gzip on a
#     `.csv` destination is gzip and COMPRESSION none on a `.csv.gz` one is
#     plain text.
#   * test_a_query_with_no_from_as_csv: a COPY of a SELECT with no FROM
#     answers `Count` 1 and writes the header and its one row, a cell holding a
#     comma quoted (`n,s\n1,"a,b"\n`), and a TIMESTAMP literal with
#     microseconds `.120000` as `2015-09-04 12:30:45.12`. Catches a microsecond
#     fraction written with its trailing zeros.
#   * test_an_empty_result: `Count` 0; the CSV file is the header row and the
#     JSON file is empty, as DuckDB writes them.
#   * test_timestamps_and_narrow_integers_as_csv_and_json: the table `times`
#     (below) to `.csv` and `.json` answers `Count` 5 and writes the bytes the
#     pinned DuckDB writes for the same values: each unit's fraction with its
#     trailing zeros removed and none when it is zero, a time before 1970 as
#     the day before, `(BC)` after the date, seconds with no fraction, `+00`
#     after a zoned timestamp, `infinity` and `-infinity` with no `+00`, the
#     extremes of each unit, a JSON timestamp as a string, and TINYINT and
#     UBIGINT at their minimum and maximum. Catches a fraction padded or cut,
#     a unit read off by 1000, a negative time of day, and a zoned value
#     written without its offset.

from std.os import listdir, makedirs
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.boolean_array import BooleanArray
from arrow.column import Column
from arrow.decimal_array import Decimal128Array
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, RecordBatchBuilder, SchemaBuilder
from arrow.string_array import StringArray
from arrow.table import Table
from arrow.write_target import WriteTarget
from compression.compression_codecs import Gzip
from compression.zstd_frame import zstd_decompress_into
from komira_sql_door import SqlDoor, only_batch
from parquet_footers.parquet_footers import ParquetFooters
from parquet_writer.record_batch_writer import write_record_batch_to_parquet_bytes
from plan_wire import plan_to_bytes_with_write_target
from runtime_paths import test_tmpdir
from sql.sql_binder import bind_statement
from sql.sql_parser import parse_sql
from sql.sql_token import tokenize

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

# What the pinned DuckDB writes for the rows of `times`.
comptime _TIMES_CSV = (
    "k,us,ms,ns,s,utc,i8,u64\n"
    "0,,,,,,,\n"
    "1,1970-01-01 00:00:00,1969-12-31 23:59:59.999,"
    "2015-09-04 12:30:45.123456789,1969-12-31 23:59:59,"
    "2015-09-04 12:30:45.123456+00,-128,18446744073709551615\n"
    "2,0001-12-31 (BC) 00:00:00,2015-09-04 12:30:45.12,"
    "1969-12-31 23:59:59.999999999,294247-01-10 04:00:54,"
    "1969-12-31 23:59:59.999999+00,127,9223372036854775808\n"
    "3,294247-01-10 04:00:54.775806,infinity,-infinity,"
    "290309-12-22 (BC) 00:00:00,infinity,0,0\n"
    "4,290309-12-22 (BC) 00:00:00,290309-12-22 (BC) 00:00:00,"
    "2262-04-11 00:00:00,1970-01-01 00:00:00,"
    "0001-12-31 (BC) 00:00:00+00,-1,1\n"
)

comptime _TIMES_JSON = (
    '{"k":0,"us":null,"ms":null,"ns":null,"s":null,"utc":null,"i8":null,"u64":null}\n'
    '{"k":1,"us":"1970-01-01 00:00:00","ms":"1969-12-31 23:59:59.999",'
    '"ns":"2015-09-04 12:30:45.123456789","s":"1969-12-31 23:59:59",'
    '"utc":"2015-09-04 12:30:45.123456+00","i8":-128,"u64":18446744073709551615}\n'
    '{"k":2,"us":"0001-12-31 (BC) 00:00:00","ms":"2015-09-04 12:30:45.12",'
    '"ns":"1969-12-31 23:59:59.999999999","s":"294247-01-10 04:00:54",'
    '"utc":"1969-12-31 23:59:59.999999+00","i8":127,"u64":9223372036854775808}\n'
    '{"k":3,"us":"294247-01-10 04:00:54.775806","ms":"infinity","ns":"-infinity",'
    '"s":"290309-12-22 (BC) 00:00:00","utc":"infinity","i8":0,"u64":0}\n'
    '{"k":4,"us":"290309-12-22 (BC) 00:00:00","ms":"290309-12-22 (BC) 00:00:00",'
    '"ns":"2262-04-11 00:00:00","s":"1970-01-01 00:00:00",'
    '"utc":"0001-12-31 (BC) 00:00:00+00","i8":-1,"u64":1}\n'
)


def _dir(name: String) raises -> String:
    var d = test_tmpdir() + "/copy_text_" + name
    makedirs(d, exist_ok=True)
    return d^


def _assert_only(dir: String, want: List[String]) raises:
    var got = listdir(dir)
    sort(got)
    assert_equal(len(got), len(want), "entries of " + dir)
    for i in range(len(want)):
        assert_equal(got[i], want[i])


def _read(path: String) raises -> List[UInt8]:
    var fh = open(path, "r")
    var bytes = fh.read_bytes()
    fh^.close()
    return bytes^


def _text(path: String) raises -> String:
    return String(unsafe_from_utf8=Span(_read(path)))


def _gunzip(path: String, size: Int) raises -> String:
    var raw = _read(path)
    assert_equal(raw[0], UInt8(0x1F), path)
    assert_equal(raw[1], UInt8(0x8B), path)
    return String(unsafe_from_utf8=Span(Gzip[6].decompress(Span(raw), size)))


def _unzstd(path: String, size: Int) raises -> String:
    var raw = _read(path)
    assert_equal(raw[0], UInt8(0x28), path)
    assert_equal(raw[3], UInt8(0xFD), path)
    var out = List[UInt8](capacity=size + 1)
    out.resize(size + 1, UInt8(0))
    var n = zstd_decompress_into(Span(out), Span(raw))
    out.resize(n, UInt8(0))
    return String(unsafe_from_utf8=Span(out))


def _table() raises -> RecordBatch:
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


# The table `times`, written as a Parquet file, 5 rows, k BIGINT NOT NULL 0..4 and nullable columns,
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


def _write_parquet(path: String, batch: RecordBatch) raises:
    var bytes = write_record_batch_to_parquet_bytes(batch)
    var fh = open(path, "w")
    fh.write_bytes(Span(bytes))
    fh^.close()


def _context_with_t() raises -> SqlDoor:
    var door = SqlDoor.open(workers=2)
    var path = _dir("input") + "/t.parquet"
    _write_parquet(path, _table())
    door.register_parquet("t", path)
    return door^


def _copy(mut door: SqlDoor, sql: String, rows: Int) raises:
    """Run the COPY `sql` through libkomira and check its answer: one row, one
    BIGINT NOT NULL column `Count` holding `rows`. The COPY is bound here and
    its plan is encoded with the statement's write target."""
    var statement = parse_sql(tokenize(sql))
    var bound = bind_statement(statement, door.catalog, ParquetFooters())
    var target = WriteTarget(
        bound.dest_path, bound.fmt, bound.codec, bound.partition_by.copy()
    )
    var bytes = plan_to_bytes_with_write_target(bound.take_plan(), target)
    var answer: Optional[Table] = None
    var why = String("")
    try:
        answer = door.door.run(bytes)
    except e:
        why = String(e)
    if not answer:
        assert_true(False, "refused: " + why + " -- " + sql)
    var table = answer.take()
    assert_equal(table.num_chunks(), 1)
    var batch = only_batch(table^)
    assert_equal(batch.num_rows(), 1)
    assert_equal(batch.schema.field_name(0), "Count")
    assert_true(batch.schema.field_arrow_type(0) == ArrowType.INT64)
    assert_equal(Int(batch.column_at(0).as_primitive[DType.int64]().get(0)), rows)


def test_a_table_as_csv_and_json() raises:
    var door = _context_with_t()
    var d = _dir("table")
    _copy(door, "COPY " + _ALL + " TO '" + d + "/t.csv'", 4)
    assert_equal(_text(d + "/t.csv"), String(_CSV))
    _copy(door, "COPY " + _ALL + " TO '" + d + "/t.json'", 4)
    assert_equal(_text(d + "/t.json"), String(_JSON))
    _copy(door, "COPY " + _ALL + " TO '" + d + "/t.ndjson'", 4)
    assert_equal(_text(d + "/t.ndjson"), String(_JSON))
    _copy(door, "COPY " + _ALL + " TO '" + d + "/t.jsonl'", 4)
    assert_equal(_text(d + "/t.jsonl"), String(_JSON))
    _copy(door, "COPY " + _ALL + " TO '" + d + "/csv.txt' (FORMAT csv)", 4)
    assert_equal(_text(d + "/csv.txt"), String(_CSV))
    _copy(door, "COPY " + _ALL + " TO '" + d + "/json.parquet' (FORMAT json)", 4)
    assert_equal(_text(d + "/json.parquet"), String(_JSON))
    _assert_only(d, ["csv.txt", "json.parquet", "t.csv", "t.json", "t.jsonl", "t.ndjson"])


def test_a_filtered_query() raises:
    var door = _context_with_t()
    var d = _dir("filtered")
    _copy(door, "COPY (SELECT k, s FROM t WHERE k >= 2 ORDER BY k) TO '" + d + "/f.csv'", 2)
    assert_equal(_text(d + "/f.csv"), String('k,s\n2,\n3,"say ""hi"""\n'))
    _copy(door, "COPY (SELECT k, s FROM t WHERE k >= 2 ORDER BY k) TO '" + d + "/f.json'", 2)
    assert_equal(
        _text(d + "/f.json"),
        String('{"k":2,"s":null}\n{"k":3,"s":"say \\"hi\\""}\n'),
    )


def test_compression_from_the_destination_and_the_option() raises:
    var door = _context_with_t()
    var d = _dir("compressed")
    var csv_len = String(_CSV).byte_length()
    var json_len = String(_JSON).byte_length()
    _copy(door, "COPY " + _ALL + " TO '" + d + "/t.csv.gz'", 4)
    assert_equal(_gunzip(d + "/t.csv.gz", csv_len), String(_CSV))
    _copy(door, "COPY " + _ALL + " TO '" + d + "/t.json.gz'", 4)
    assert_equal(_gunzip(d + "/t.json.gz", json_len), String(_JSON))
    _copy(door, "COPY " + _ALL + " TO '" + d + "/t.csv.zst'", 4)
    assert_equal(_unzstd(d + "/t.csv.zst", csv_len), String(_CSV))
    _copy(door, "COPY " + _ALL + " TO '" + d + "/t.json.zst'", 4)
    assert_equal(_unzstd(d + "/t.json.zst", json_len), String(_JSON))
    _copy(door, "COPY " + _ALL + " TO '" + d + "/named.csv' (COMPRESSION gzip)", 4)
    assert_equal(_gunzip(d + "/named.csv", csv_len), String(_CSV))
    _copy(door, "COPY " + _ALL + " TO '" + d + "/plain.csv.gz' (COMPRESSION none)", 4)
    assert_equal(_text(d + "/plain.csv.gz"), String(_CSV))
    _copy(door, "COPY " + _ALL + " TO '" + d + "/z.json' (FORMAT json, COMPRESSION zstd)", 4)
    assert_equal(_unzstd(d + "/z.json", json_len), String(_JSON))


def test_a_query_with_no_from_as_csv() raises:
    var door = SqlDoor.open(workers=1)
    var d = _dir("no_from")
    _copy(door, "COPY (SELECT 1 AS n, 'a,b' AS s) TO '" + d + "/n.csv'", 1)
    assert_equal(_text(d + "/n.csv"), String('n,s\n1,"a,b"\n'))
    _copy(
        door,
        "COPY (SELECT TIMESTAMP '2015-09-04 12:30:45.120' AS at) TO '" + d + "/at.csv'",
        1,
    )
    assert_equal(_text(d + "/at.csv"), String("at\n2015-09-04 12:30:45.12\n"))
    _assert_only(d, ["at.csv", "n.csv"])


def test_an_empty_result() raises:
    var door = _context_with_t()
    var d = _dir("empty")
    _copy(door, "COPY (SELECT * FROM t WHERE k < 0) TO '" + d + "/e.csv'", 0)
    assert_equal(_text(d + "/e.csv"), String("k,v,s,b,d,m\n"))
    _copy(door, "COPY (SELECT * FROM t WHERE k < 0) TO '" + d + "/e.json'", 0)
    assert_equal(len(_read(d + "/e.json")), 0)
    _assert_only(d, ["e.csv", "e.json"])


def test_timestamps_and_narrow_integers_as_csv_and_json() raises:
    var d = _dir("times")
    var door = SqlDoor.open(workers=2)
    # The input is staged apart, so that `d` holds only what the COPYs write.
    var src = _dir("times_input") + "/times.parquet"
    _write_parquet(src, _times())
    door.register_parquet("times", src)
    _copy(door, "COPY (SELECT * FROM times ORDER BY k) TO '" + d + "/times.csv'", 5)
    _copy(door, "COPY (SELECT * FROM times ORDER BY k) TO '" + d + "/times.json'", 5)
    assert_equal(_text(d + "/times.csv"), String(_TIMES_CSV))
    assert_equal(_text(d + "/times.json"), String(_TIMES_JSON))
    _assert_only(d, ["times.csv", "times.json"])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
