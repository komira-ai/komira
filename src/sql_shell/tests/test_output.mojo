# =============================================================================
# The shell's output formats, on answers built in this process
# =============================================================================
#
# Covers `sql_shell.output`: `format_table`, `format_csv` and `arrow_stream`
# over Tables built here, with no library.
#
# What each test proves:
#   * test_table_text_is_exact: a table of an integer, a string and a float
#     column with NULLs, a non-ASCII string and a negative number is written
#     with the exact rules, alignment and row count; one row says `(1 row)`;
#     an answer with no rows has no row lines and says `(0 rows)`.
#   * test_csv_text_is_exact: the header, a NULL as an empty field, and
#     fields holding a comma, a quote and a newline quoted with their quotes
#     doubled, header names included.
#   * test_cells_of_each_printed_type: booleans, every integer width, float32,
#     dates before and after 1970 and before year 1000, timestamps in each
#     unit with and without a time zone, decimals of scales 0, 2 and 3 with
#     negative values, and a dictionary-encoded string column are each written as the module header says.
#   * test_a_type_it_does_not_print_is_refused: a BINARY column is refused by
#     table and by csv with the exact OUTPUT_TYPE_UNSUPPORTED text.
#   * test_arrow_stream_reads_back: the Arrow stream of a two-chunk answer
#     reads back (an IPC stream reader written apart from these encoders)
#     to the same rows; a dictionary column comes back as plain strings; an
#     answer with no chunk is its schema and the end-of-stream marker.
from std.testing import TestSuite, assert_equal, assert_true

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.dictionary_array import StringDictionaryArray
from arrow.primitive_array import PrimitiveArray
from arrow.schema import Field, RecordBatch, SchemaBuilder
from arrow.string_array import StringArray
from arrow.table import Table
from byte_buffer.heap_region import HeapRegion
from komira_plan_harness import CanonPolicy, decode_ipc_stream, render_table
from komira_plan_harness.fixtures import (
    BatchBuilder,
    bool_column,
    decimal_column,
    fixed_column,
    ints,
    small_decimal,
    string_column,
    varlen_column,
)
from sql_shell import OUTPUT_TYPE_UNSUPPORTED, arrow_stream, format_csv, format_table
from sql_shell.output import date_text, decimal_text, timestamp_text


def _valid(n: Int) -> List[Bool]:
    var out = List[Bool]()
    for _ in range(n):
        out.append(True)
    return out^


def _f64(values: List[Float64]) -> List[UInt64]:
    var out = List[UInt64]()
    for v in values:
        out.append(UInt64(v.to_bits()))
    return out^


def _three() raises -> RecordBatch:
    """k INT64 [1, 22, NULL], name STRING [north, NULL, süd], x FLOAT64
    [1.5, -2.0, 0.25]."""
    var bb = BatchBuilder()
    bb.add(Field("k", ArrowType.INT64, True), fixed_column(ArrowType.INT64, 8, ints([1, 22, 0]), [True, True, False]))
    bb.add(Field("name", ArrowType.STRING, True), string_column(["north", "", "süd"], [True, False, True]))
    bb.add(Field("x", ArrowType.FLOAT64, True), fixed_column(ArrowType.FLOAT64, 8, _f64([1.5, -2.0, 0.25]), _valid(3)))
    return bb.build()


def test_table_text_is_exact() raises:
    assert_equal(
        format_table(Table.from_batch(_three())),
        "+------+-------+------+\n"
        + "| k    | name  | x    |\n"
        + "+------+-------+------+\n"
        + "|    1 | north |  1.5 |\n"
        + "|   22 | NULL  | -2.0 |\n"
        + "| NULL | süd   | 0.25 |\n"
        + "+------+-------+------+\n"
        + "(3 rows)\n",
    )
    var one = BatchBuilder()
    one.add(Field("total", ArrowType.INT64, False), fixed_column(ArrowType.INT64, 8, ints([7]), _valid(1)))
    assert_equal(
        format_table(Table.from_batch(one.build())),
        "+-------+\n| total |\n+-------+\n|     7 |\n+-------+\n(1 row)\n",
    )
    var none = BatchBuilder()
    none.add(Field("z", ArrowType.STRING, True), string_column(List[String](), List[Bool]()))
    assert_equal(
        format_table(Table.from_batch(none.build())),
        "+---+\n| z |\n+---+\n(0 rows)\n",
    )


def test_csv_text_is_exact() raises:
    assert_equal(
        format_csv(Table.from_batch(_three())),
        "k,name,x\n1,north,1.5\n22,,-2.0\n,süd,0.25\n",
    )
    var bb = BatchBuilder()
    bb.add(
        Field("a,b", ArrowType.STRING, True),
        string_column(["x,y", 'say "hi"', "two\nlines", "plain", "cr\r"], _valid(5)),
    )
    assert_equal(
        format_csv(Table.from_batch(bb.build())),
        '"a,b"\n"x,y"\n"say ""hi"""\n"two\nlines"\nplain\n"cr\r"\n',
    )


def test_cells_of_each_printed_type() raises:
    assert_equal(date_text(0), "1970-01-01")
    assert_equal(date_text(-1), "1969-12-31")
    assert_equal(date_text(19000), "2022-01-08")
    assert_equal(date_text(-719162), "0001-01-01")
    assert_equal(date_text(11016), "2000-02-29")
    assert_equal(timestamp_text(1500000000123000, 1000000), "2017-07-14 02:40:00.123")
    assert_equal(timestamp_text(-1, 1000000), "1969-12-31 23:59:59.999999")
    assert_equal(timestamp_text(86400, 1), "1970-01-02 00:00:00")
    assert_equal(decimal_text(SIMD[DType.int128, 1](12345), 2), "123.45")
    assert_equal(decimal_text(SIMD[DType.int128, 1](-5), 3), "-0.005")
    assert_equal(decimal_text(SIMD[DType.int128, 1](7), 0), "7")

    var bb = BatchBuilder()
    bb.add(Field("b", ArrowType.BOOL, True), bool_column([True, False], [True, False]))
    bb.add(Field("i8", ArrowType.INT8, True), fixed_column(ArrowType.INT8, 1, ints([-128, 127]), _valid(2)))
    bb.add(Field("i16", ArrowType.INT16, True), fixed_column(ArrowType.INT16, 2, ints([-1, 300]), _valid(2)))
    bb.add(Field("i32", ArrowType.INT32, True), fixed_column(ArrowType.INT32, 4, ints([-7, 70000]), _valid(2)))
    bb.add(Field("u8", ArrowType.UINT8, True), fixed_column(ArrowType.UINT8, 1, ints([255, 0]), _valid(2)))
    bb.add(Field("u16", ArrowType.UINT16, True), fixed_column(ArrowType.UINT16, 2, ints([65535, 1]), _valid(2)))
    bb.add(Field("u32", ArrowType.UINT32, True), fixed_column(ArrowType.UINT32, 4, ints([4294967295, 2]), _valid(2)))
    bb.add(Field("u64", ArrowType.UINT64, True), fixed_column(ArrowType.UINT64, 8, [UInt64(18446744073709551615), UInt64(3)], _valid(2)))
    var f32 = List[UInt64]()
    f32.append(UInt64(Float32(0.5).to_bits()))
    f32.append(UInt64(Float32(-3.0).to_bits()))
    bb.add(Field("f32", ArrowType.FLOAT32, True), fixed_column(ArrowType.FLOAT32, 4, f32, _valid(2)))
    bb.add(Field("d", ArrowType.DATE32, True), fixed_column(ArrowType.DATE32, 4, ints([0, -1]), _valid(2)))
    bb.add(
        Field.timestamp("ts", ArrowType.TIMESTAMP_S, "", True),
        fixed_column(ArrowType.TIMESTAMP_S, 8, ints([0, 86399]), _valid(2)),
    )
    bb.add(
        Field.timestamp("tms", ArrowType.TIMESTAMP_MS, "UTC", True),
        fixed_column(ArrowType.TIMESTAMP_MS, 8, ints([1500, 0]), _valid(2)),
    )
    bb.add(
        Field.timestamp("tns", ArrowType.TIMESTAMP_NS, "", True),
        fixed_column(ArrowType.TIMESTAMP_NS, 8, ints([1, 0]), _valid(2)),
    )
    bb.add(
        Field.timestamp("tus", ArrowType.TIMESTAMP_US, "", True),
        fixed_column(ArrowType.TIMESTAMP_US, 8, ints([10, 0]), _valid(2)),
    )
    var limbs = List[List[UInt64]]()
    limbs.append(small_decimal(-12345, 2))
    limbs.append(small_decimal(100, 2))
    bb.add(Field.decimal128("dec", 10, 2, True), decimal_column(ArrowType.DECIMAL128, limbs, 2, _valid(2)))
    assert_equal(
        format_csv(Table.from_batch(bb.build())),
        "b,i8,i16,i32,u8,u16,u32,u64,f32,d,ts,tms,tns,tus,dec\n"
        + "true,-128,-1,-7,255,65535,4294967295,18446744073709551615,0.5,1970-01-01,"
        + "1970-01-01 00:00:00,1970-01-01 00:00:01.5+00,1970-01-01 00:00:00.000000001,"
        + "1970-01-01 00:00:00.00001,-123.45\n"
        + ",127,300,70000,0,1,2,3,-3.0,1969-12-31,1970-01-01 23:59:59,"
        + "1970-01-01 00:00:00+00,1970-01-01 00:00:00,1970-01-01 00:00:00,1.00\n",
    )

    var dict_bb = BatchBuilder()
    dict_bb.add(Field.dictionary("zone", ArrowType.INT32, True), _zones())
    assert_equal(
        format_table(Table.from_batch(dict_bb.build())),
        "+-------+\n| zone  |\n+-------+\n| south |\n| north |\n| NULL  |\n| south |\n+-------+\n(4 rows)\n",
    )


def _zones() raises -> Column[HeapRegion]:
    """A dictionary-encoded string column: south, north, NULL, south."""
    var idx = PrimitiveArray[DType.int32].allocate_nullable(4)
    idx.set(0, 1)
    idx.set(1, 0)
    idx.set_null(2)
    idx.set(3, 1)
    var words: List[String] = ["north", "south"]
    return Column.from_dictionary(
        StringDictionaryArray.from_parts(idx^, StringArray.from_strings(words))
    )


def test_a_type_it_does_not_print_is_refused() raises:
    var raw = List[List[UInt8]]()
    raw.append([UInt8(1), UInt8(2)])
    var bb = BatchBuilder()
    bb.add(Field("k", ArrowType.INT64, False), fixed_column(ArrowType.INT64, 8, ints([1]), _valid(1)))
    bb.add(Field("blob", ArrowType.BINARY, True), varlen_column(ArrowType.BINARY, raw, _valid(1)))
    var table = Table.from_batch(bb.build())
    var want = (
        String(OUTPUT_TYPE_UNSUPPORTED)
        + ": column 'blob' has Arrow type id 14, which --format table and csv do"
        " not print; --format arrow writes it"
    )
    var got = String("")
    try:
        _ = format_table(table)
    except e:
        got = String(e)
    assert_equal(got, want)
    got = String("")
    try:
        _ = format_csv(table)
    except e:
        got = String(e)
    assert_equal(got, want)


def _canon(table: Table) raises -> String:
    return render_table(table, CanonPolicy.total()).to_text()


def test_arrow_stream_reads_back() raises:
    var chunks = List[RecordBatch]()
    chunks.append(_three())
    chunks.append(_three())
    var schema = chunks[0].schema.copy()
    var two = Table.from_chunks(chunks^, schema^)
    var want = _canon(two)
    var bytes = arrow_stream(two^)
    assert_equal(bytes[0], UInt8(0xFF))
    var back = decode_ipc_stream(bytes)
    assert_equal(back.num_rows(), 6)
    assert_equal(_canon(back), want)

    var dict_bb = BatchBuilder()
    dict_bb.add(Field.dictionary("zone", ArrowType.INT32, True), _zones())
    var plain = decode_ipc_stream(arrow_stream(Table.from_batch(dict_bb.build())))
    assert_equal(plain.schema().field_arrow_type(0), ArrowType.STRING)
    assert_equal(format_csv(plain), "zone\nsouth\nnorth\n\nsouth\n")

    var sb = SchemaBuilder()
    sb.add_field(Field("k", ArrowType.INT64, True))
    var empty = decode_ipc_stream(arrow_stream(Table.from_chunks(List[RecordBatch](), sb.build())))
    assert_equal(empty.num_rows(), 0)
    assert_equal(empty.schema().field_name(0), "k")
    assert_true(empty.num_columns() == 1)


def main() raises:
    var suite = TestSuite()
    suite.test[test_table_text_is_exact]()
    suite.test[test_csv_text_is_exact]()
    suite.test[test_cells_of_each_printed_type]()
    suite.test[test_a_type_it_does_not_print_is_refused]()
    suite.test[test_arrow_stream_reads_back]()
    suite^.run()
