# The rows of a MySQL text resultset as Arrow batches: every type's text as
# its value, each integer type's limits, an unsigned 64-bit maximum, a
# DECIMAL(38, s) of 38 digits, negative decimals, fractions of 1 to 6 digits,
# a NULL in every kind, the empty string against NULL, rows past one batch,
# and each refused text by its full message (the column, the row counted over
# the whole read, and never the value).

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.record_batch import RecordBatch
from db_source_mysql import (
    MysqlColumnInfo,
    MysqlRowReader,
    mysql_columns_schema,
)
from db_source_mysql.mysql_types import (
    MY_COL_BINARY,
    MY_COL_BOOLEAN_BIT,
    MY_COL_BOOLEAN_TINYINT,
    MY_COL_DATE,
    MY_COL_DATETIME,
    MY_COL_DECIMAL,
    MY_COL_FLOAT32,
    MY_COL_FLOAT64,
    MY_COL_INT16,
    MY_COL_INT32,
    MY_COL_INT64,
    MY_COL_INT8,
    MY_COL_STRING,
    MY_COL_TIMESTAMP,
    MY_COL_UINT16,
    MY_COL_UINT32,
    MY_COL_UINT64,
    MY_COL_UINT8,
    MY_COL_YEAR,
)
from mysql_wire import MysqlTextRow
from mysql_wire.packets import parse_text_row

comptime _WHERE = "mysql://127.0.0.1:3306/shop table=t"
comptime _NULL = "<NULL>"
comptime _I128 = Scalar[DType.int128]


def _packet(values: List[String]) -> List[UInt8]:
    """The payload of a text row: each value a length-encoded string, and the
    marker `_NULL` the one byte 0xFB."""
    var out = List[UInt8]()
    for i in range(len(values)):
        if values[i] == _NULL:
            out.append(UInt8(0xFB))
            continue
        var b = values[i].as_bytes()
        out.append(UInt8(len(b)))
        for k in range(len(b)):
            out.append(b[k])
    return out^


def _row(values: List[String]) raises -> MysqlTextRow:
    return parse_text_row(_packet(values), len(values))


def _column(kind: Int, precision: Int = 0, scale: Int = 0) -> List[MysqlColumnInfo]:
    var c = List[MysqlColumnInfo]()
    c.append(MysqlColumnInfo("c", kind, precision, scale))
    return c^


def _read(
    kind: Int, values: List[String], precision: Int = 0, scale: Int = 0
) raises -> RecordBatch:
    """One column of `kind`, a row per value."""
    var reader = MysqlRowReader(String(_WHERE), _column(kind, precision, scale))
    for i in range(len(values)):
        var one: List[String] = [values[i]]
        reader.append(_row(one))
    return reader.take()


def _error(
    kind: Int, values: List[String], precision: Int = 0, scale: Int = 0
) raises -> String:
    """The refusal reading `values` as one column of `kind`."""
    try:
        _ = _read(kind, values, precision, scale)
    except e:
        return String(e)
    return String("<no error>")


def _malformed(row: Int, what: String) -> String:
    return (
        "STORAGE_MALFORMED: read "
        + _WHERE
        + " column=c row="
        + String(row)
        + ": the text is not "
        + what
    )


def _unrepresentable(row: Int, what: String) -> String:
    return (
        "DATABASE_VALUE_UNREPRESENTABLE: read "
        + _WHERE
        + " column=c row="
        + String(row)
        + ": "
        + what
    )


def test_every_signed_integer_type_holds_its_limits() raises:
    var a: List[String] = ["-128", "127", "0", _NULL]
    var b8 = _read(MY_COL_INT8, a)
    var i8 = b8.column_as_primitive[DType.int8](0)
    assert_equal(i8.get(0), Int8(-128))
    assert_equal(i8.get(1), Int8(127))
    assert_equal(i8.get(2), Int8(0))
    assert_true(b8.column_at(0).is_null_at(3))
    var b: List[String] = ["-32768", "32767"]
    var i16 = _read(MY_COL_INT16, b).column_as_primitive[DType.int16](0)
    assert_equal(i16.get(0), Int16(-32768))
    assert_equal(i16.get(1), Int16(32767))
    var c: List[String] = ["-2147483648", "2147483647", "-8388608", "8388607"]
    var i32 = _read(MY_COL_INT32, c).column_as_primitive[DType.int32](0)
    assert_equal(i32.get(0), Int32(-2147483648))
    assert_equal(i32.get(1), Int32(2147483647))
    assert_equal(i32.get(2), Int32(-8388608))
    assert_equal(i32.get(3), Int32(8388607))
    var d: List[String] = ["-9223372036854775808", "9223372036854775807"]
    var i64 = _read(MY_COL_INT64, d).column_as_primitive[DType.int64](0)
    assert_equal(i64.get(0), Int64.MIN)
    assert_equal(i64.get(1), Int64.MAX)


def test_every_unsigned_integer_type_holds_its_limits() raises:
    var a: List[String] = ["0", "255"]
    var u8 = _read(MY_COL_UINT8, a).column_as_primitive[DType.uint8](0)
    assert_equal(u8.get(0), UInt8(0))
    assert_equal(u8.get(1), UInt8(255))
    var b: List[String] = ["0", "65535"]
    var u16 = _read(MY_COL_UINT16, b).column_as_primitive[DType.uint16](0)
    assert_equal(u16.get(1), UInt16(65535))
    var c: List[String] = ["0", "4294967295", "16777215"]
    var u32 = _read(MY_COL_UINT32, c).column_as_primitive[DType.uint32](0)
    assert_equal(u32.get(1), UInt32(4294967295))
    assert_equal(u32.get(2), UInt32(16777215))
    var d: List[String] = ["0", "9223372036854775808", "18446744073709551615"]
    var u64 = _read(MY_COL_UINT64, d).column_as_primitive[DType.uint64](0)
    assert_equal(u64.get(0), UInt64(0))
    assert_equal(u64.get(1), UInt64(9223372036854775808))
    assert_equal(u64.get(2), UInt64.MAX)


def test_an_integer_out_of_its_type_or_not_an_integer_is_malformed() raises:
    var what = "an integer of its type"
    var bad8: List[String] = ["1", "128"]
    assert_equal(_error(MY_COL_INT8, bad8), _malformed(2, what))
    var low8: List[String] = ["-129"]
    assert_equal(_error(MY_COL_INT8, low8), _malformed(1, what))
    var u8: List[String] = ["256"]
    assert_equal(_error(MY_COL_UINT8, u8), _malformed(1, what))
    var neg: List[String] = ["-1"]
    assert_equal(_error(MY_COL_UINT16, neg), _malformed(1, what))
    var big: List[String] = ["18446744073709551616"]
    assert_equal(_error(MY_COL_UINT64, big), _malformed(1, what))
    var huge: List[String] = ["999999999999999999999"]
    assert_equal(_error(MY_COL_INT64, huge), _malformed(1, what))
    var past: List[String] = ["9223372036854775808"]
    assert_equal(_error(MY_COL_INT64, past), _malformed(1, what))
    var shapes: List[String] = ["", "-", "abc", "1.5", "+1", "1 ", "0x1"]
    for i in range(len(shapes)):
        var one: List[String] = [shapes[i]]
        assert_equal(_error(MY_COL_INT32, one), _malformed(1, what), shapes[i])


def test_a_zerofill_integer_with_leading_zeros_is_read() raises:
    var v: List[String] = ["0000000007", "0000004294967295"]
    var u32 = _read(MY_COL_UINT32, v).column_as_primitive[DType.uint32](0)
    assert_equal(u32.get(0), UInt32(7))
    assert_equal(u32.get(1), UInt32(4294967295))


def test_a_tinyint_1_boolean_is_zero_or_one() raises:
    var v: List[String] = ["0", "1", _NULL]
    var b = _read(MY_COL_BOOLEAN_TINYINT, v)
    var col = b.column_as_boolean(0)
    assert_false(col.get(0))
    assert_true(col.get(1))
    assert_true(b.column_at(0).is_null_at(2))
    var two: List[String] = ["1", "2"]
    assert_equal(
        _error(MY_COL_BOOLEAN_TINYINT, two),
        _unrepresentable(
            2, "a TINYINT(1) value other than 0 or 1, which a BOOLEAN does not hold"
        ),
    )
    var neg: List[String] = ["-1"]
    assert_equal(
        _error(MY_COL_BOOLEAN_TINYINT, neg),
        _unrepresentable(
            1, "a TINYINT(1) value other than 0 or 1, which a BOOLEAN does not hold"
        ),
    )
    var junk: List[String] = ["x"]
    assert_equal(
        _error(MY_COL_BOOLEAN_TINYINT, junk),
        _malformed(1, "an integer of its type"),
    )


def test_a_bit_1_boolean_is_the_byte_zero_or_one() raises:
    var v: List[String] = [String(chr(0)), String(chr(1)), _NULL]
    var b = _read(MY_COL_BOOLEAN_BIT, v)
    var col = b.column_as_boolean(0)
    assert_false(col.get(0))
    assert_true(col.get(1))
    assert_true(b.column_at(0).is_null_at(2))
    var message = (
        "a BIT(1) value other than 0 or 1, which a BOOLEAN does not hold"
    )
    var two: List[String] = [String(chr(1)), String(chr(2))]
    assert_equal(_error(MY_COL_BOOLEAN_BIT, two), _unrepresentable(2, message))
    var wide: List[String] = [String(chr(0)) + String(chr(1))]
    assert_equal(_error(MY_COL_BOOLEAN_BIT, wide), _unrepresentable(1, message))
    var empty: List[String] = [""]
    assert_equal(_error(MY_COL_BOOLEAN_BIT, empty), _unrepresentable(1, message))


def test_floats_are_the_nearest_value_of_their_text() raises:
    var v: List[String] = ["1.5", "-2e-07", "1e30", "0", "-0.25", "3E+2", "1e308", _NULL]
    var b = _read(MY_COL_FLOAT64, v)
    var f = b.column_as_primitive[DType.float64](0)
    assert_equal(f.get(0), Float64(1.5))
    assert_equal(f.get(1), Float64(-2e-07))
    assert_equal(f.get(2), Float64(1e30))
    assert_equal(f.get(3), Float64(0))
    assert_equal(f.get(4), Float64(-0.25))
    assert_equal(f.get(5), Float64(300))
    assert_equal(f.get(6), Float64(1e308))
    assert_true(b.column_at(0).is_null_at(7))
    var w: List[String] = ["1.5", "-2e-07", "3.4028235e38"]
    var g = _read(MY_COL_FLOAT32, w).column_as_primitive[DType.float32](0)
    assert_equal(g.get(0), Float32(1.5))
    assert_equal(g.get(1), Float32(-2e-07))
    assert_equal(g.get(2), Float32.MAX_FINITE)


def test_a_float_text_of_another_shape_is_malformed() raises:
    var shapes: List[String] = [
        "", "-", "abc", "nan", "inf", "1.", ".5", "1e", "1e+", "1.5x", "1,5",
        "--1", "1e999", "-1e999", " 1",
    ]
    for i in range(len(shapes)):
        var one: List[String] = [shapes[i]]
        assert_equal(_error(MY_COL_FLOAT64, one), _malformed(1, "a float"), shapes[i])


def test_decimals_hold_their_scale_sign_and_width() raises:
    var v: List[String] = [
        "12345678.90", "-0.05", "0.00", "-12345678.90", "0000012.50", _NULL,
    ]
    var b = _read(MY_COL_DECIMAL, v, 10, 2)
    var d = b.column_as_decimal128(0)
    assert_equal(d.get_i128(0), _I128(1234567890))
    assert_equal(d.get_i128(1), _I128(-5))
    assert_equal(d.get_i128(2), _I128(0))
    assert_equal(d.get_i128(3), _I128(-1234567890))
    assert_equal(d.get_i128(4), _I128(1250))
    assert_true(b.column_at(0).is_null_at(5))
    assert_equal(d.precision, 10)
    assert_equal(d.scale, 2)


def test_a_decimal_of_38_digits_is_read_exactly() raises:
    var digits = String("")
    for _ in range(38):
        digits += "9"
    var v: List[String] = [digits, String("-") + digits]
    var d = _read(MY_COL_DECIMAL, v, 38, 0).column_as_decimal128(0)
    var max = _I128(10)
    for _ in range(37):
        max = max * _I128(10)
    max = max - _I128(1)
    assert_equal(d.get_i128(0), max)
    assert_equal(d.get_i128(1), -max)
    var fraction = String("")
    for _ in range(28):
        fraction += "9"
    fraction += ".9999999999"
    var w: List[String] = [fraction]
    var e = _read(MY_COL_DECIMAL, w, 38, 10).column_as_decimal128(0)
    assert_equal(e.get_i128(0), max)
    var small: List[String] = ["-12345"]
    var f = _read(MY_COL_DECIMAL, small, 5, 0).column_as_decimal128(0)
    assert_equal(f.get_i128(0), _I128(-12345))


def test_a_decimal_of_another_shape_or_width_is_malformed() raises:
    var what = "a DECIMAL(10,2)"
    var shapes: List[String] = [
        "", "-", "1", "1.5", "1.500", "abc", "1.2.3", "1,50", ".50", "1.5x",
        "123456789.00", "-123456789.00", "+1.00",
    ]
    for i in range(len(shapes)):
        var one: List[String] = [shapes[i]]
        assert_equal(
            _error(MY_COL_DECIMAL, one, 10, 2), _malformed(1, what), shapes[i]
        )
    var whole: List[String] = ["1.0"]
    assert_equal(
        _error(MY_COL_DECIMAL, whole, 5, 0), _malformed(1, "a DECIMAL(5,0)")
    )
    var wide: List[String] = ["123456"]
    assert_equal(
        _error(MY_COL_DECIMAL, wide, 5, 0), _malformed(1, "a DECIMAL(5,0)")
    )


def test_dates_are_days_from_1970() raises:
    var v: List[String] = [
        "2026-10-01", "1970-01-01", "1969-12-31", "2024-02-29", "0001-01-01",
        "9999-12-31", "2000-03-01", _NULL,
    ]
    var b = _read(MY_COL_DATE, v)
    var d = b.column_as_primitive[DType.int32](0)
    assert_equal(d.get(0), Int32(20727))
    assert_equal(d.get(1), Int32(0))
    assert_equal(d.get(2), Int32(-1))
    assert_equal(d.get(3), Int32(19782))
    assert_equal(d.get(4), Int32(-719162))
    assert_equal(d.get(5), Int32(2932896))
    assert_equal(d.get(6), Int32(11017))
    assert_true(b.column_at(0).is_null_at(7))
    assert_true(b.column_arrow_type(0) == ArrowType.DATE32)


def test_a_zero_or_incomplete_date_is_unrepresentable() raises:
    var message = "a zero or incomplete date, which komira has no value for"
    var cases: List[String] = ["0000-00-00", "2026-00-10", "2026-10-00", "0000-01-00"]
    for i in range(len(cases)):
        var ok: List[String] = ["2026-10-01", cases[i]]
        assert_equal(_error(MY_COL_DATE, ok), _unrepresentable(2, message), cases[i])


def test_a_date_of_another_shape_is_malformed() raises:
    var shapes: List[String] = [
        "", "20261001", "2026-10-1", "2026-13-01", "2027-02-30", "2027-02-29",
        "2026/10/01", "2026-10-01 ", "abcd-ef-gh", "2026-10-011", "2100-02-29",
        "2027-04-31",
    ]
    for i in range(len(shapes)):
        var one: List[String] = [shapes[i]]
        assert_equal(_error(MY_COL_DATE, one), _malformed(1, "a date"), shapes[i])


def test_a_leap_day_is_a_date_in_a_leap_year_only() raises:
    var v: List[String] = ["2000-02-29", "2024-02-29"]
    var d = _read(MY_COL_DATE, v).column_as_primitive[DType.int32](0)
    assert_equal(d.get(0), Int32(11016))
    assert_equal(d.get(1), Int32(19782))


def test_timestamps_are_microseconds_from_1970() raises:
    var v: List[String] = [
        "2026-10-01 12:34:56",
        "2026-10-01 12:34:56.5",
        "2026-10-01 12:34:56.000001",
        "2026-10-01 12:34:56.123456",
        "2026-10-01 12:34:56.12",
        "1970-01-01 00:00:00",
        "1969-12-31 23:59:59.999999",
        _NULL,
    ]
    var first = 1790858096
    for kind in [MY_COL_DATETIME, MY_COL_TIMESTAMP]:
        var b = _read(kind, v)
        var t = b.column_as_primitive[DType.int64](0)
        assert_equal(t.get(0), Int64(first) * 1000000)
        assert_equal(t.get(1), Int64(first) * 1000000 + 500000)
        assert_equal(t.get(2), Int64(first) * 1000000 + 1)
        assert_equal(t.get(3), Int64(first) * 1000000 + 123456)
        assert_equal(t.get(4), Int64(first) * 1000000 + 120000)
        assert_equal(t.get(5), Int64(0))
        assert_equal(t.get(6), Int64(-1))
        assert_true(b.column_at(0).is_null_at(7))
        assert_true(b.column_arrow_type(0) == ArrowType.TIMESTAMP_US)


def test_a_zero_or_incomplete_timestamp_is_unrepresentable() raises:
    var message = "a zero or incomplete date, which komira has no value for"
    var cases: List[String] = [
        "0000-00-00 00:00:00", "2026-00-10 01:02:03", "2026-10-00 01:02:03.5",
    ]
    for kind in [MY_COL_DATETIME, MY_COL_TIMESTAMP]:
        for i in range(len(cases)):
            var one: List[String] = [cases[i]]
            assert_equal(_error(kind, one), _unrepresentable(1, message), cases[i])


def test_a_timestamp_of_another_shape_is_malformed() raises:
    var shapes: List[String] = [
        "", "2026-10-01", "2026-10-01 12:34", "2026-10-01T12:34:56",
        "2026-10-01 24:00:00", "2026-10-01 12:60:00", "2026-10-01 12:34:60",
        "2026-10-01 12:34:56.", "2026-10-01 12:34:56.1234567",
        "2026-10-01 12:34:56,5", "2026-10-01 12:34:56.1x", "2026-13-01 00:00:00",
        "2026-10-01 1a:00:00", "2026-10-01 12-34-56", "2026-10-01 12:34:5x",
    ]
    for kind in [MY_COL_DATETIME, MY_COL_TIMESTAMP]:
        for i in range(len(shapes)):
            var one: List[String] = [shapes[i]]
            assert_equal(
                _error(kind, one), _malformed(1, "a timestamp"), shapes[i]
            )


def test_a_year_is_its_digits() raises:
    var v: List[String] = ["2026", "0000", "1901", "2155", _NULL]
    var b = _read(MY_COL_YEAR, v)
    var y = b.column_as_primitive[DType.int32](0)
    assert_equal(y.get(0), Int32(2026))
    assert_equal(y.get(1), Int32(0))
    assert_equal(y.get(2), Int32(1901))
    assert_equal(y.get(3), Int32(2155))
    assert_true(b.column_at(0).is_null_at(4))
    var shapes: List[String] = ["", "abc", "-1", "10000", "20.5"]
    for i in range(len(shapes)):
        var one: List[String] = [shapes[i]]
        assert_equal(_error(MY_COL_YEAR, one), _malformed(1, "a year"), shapes[i])


def test_text_and_binary_are_the_bytes_as_sent_and_empty_is_not_null() raises:
    var v: List[String] = ["héllo", "", _NULL, "a b"]
    var b = _read(MY_COL_STRING, v)
    var s = b.column_as_string(0)
    assert_equal(s.get(0), "héllo")
    assert_equal(s.get(1), "")
    assert_equal(s.get(3), "a b")
    assert_false(b.column_at(0).is_null_at(1))
    assert_true(b.column_at(0).is_null_at(2))
    assert_true(b.column_arrow_type(0) == ArrowType.STRING)
    var w: List[String] = [String(chr(1)) + String(chr(255)), "", _NULL]
    var c = _read(MY_COL_BINARY, w)
    var blob = c.column_as_binary(0)
    assert_equal(len(blob.get(0)), 3)
    assert_equal(blob.get(0)[0], UInt8(1))
    assert_equal(len(blob.get(1)), 0)
    assert_false(c.column_at(0).is_null_at(1))
    assert_true(c.column_at(0).is_null_at(2))
    assert_true(c.column_arrow_type(0) == ArrowType.BINARY)


def test_a_row_of_every_kind_reads_into_its_column_and_a_null_row_into_nulls() raises:
    var kinds: List[Int] = [
        MY_COL_BOOLEAN_TINYINT, MY_COL_INT8, MY_COL_UINT16, MY_COL_INT32,
        MY_COL_UINT64, MY_COL_FLOAT32, MY_COL_FLOAT64, MY_COL_DECIMAL,
        MY_COL_STRING, MY_COL_BINARY, MY_COL_DATE, MY_COL_DATETIME,
        MY_COL_TIMESTAMP, MY_COL_YEAR, MY_COL_BOOLEAN_BIT,
    ]
    var infos = List[MysqlColumnInfo]()
    for i in range(len(kinds)):
        infos.append(MysqlColumnInfo("c" + String(i), kinds[i], 9, 3))
    var reader = MysqlRowReader(String(_WHERE), infos.copy())
    var values: List[String] = [
        "1", "-5", "65535", "7", "42", "1.5", "2.5", "123456.789", "text",
        "bin", "2026-10-01", "2026-10-01 00:00:01", "2026-10-01 00:00:02",
        "2026", String(chr(1)),
    ]
    reader.append(_row(values))
    var nulls = List[String]()
    for _ in range(len(kinds)):
        nulls.append(_NULL)
    reader.append(_row(nulls))
    assert_equal(reader.rows(), 2)
    var b = reader.take()
    assert_equal(b.num_rows(), 2)
    assert_equal(b.num_columns(), len(kinds))
    for c in range(len(kinds)):
        assert_false(b.column_at(c).is_null_at(0), String(c))
        assert_true(b.column_at(c).is_null_at(1), String(c))
    var schema = mysql_columns_schema(infos)
    for c in range(len(kinds)):
        assert_true(b.column_arrow_type(c) == schema.field_arrow_type(c), String(c))
    assert_equal(b.column_as_decimal128(7).get_i128(0), _I128(123456789))
    assert_equal(reader.rows(), 0)


def test_rows_are_counted_over_batches_and_a_refusal_names_its_row() raises:
    var reader = MysqlRowReader(String(_WHERE), _column(MY_COL_INT32))
    var rows = 16384
    for i in range(rows):
        var one: List[String] = [String(i)]
        reader.append(_row(one))
    assert_equal(reader.rows(), rows)
    var first = reader.take()
    assert_equal(first.num_rows(), rows)
    assert_equal(first.column_as_primitive[DType.int32](0).get(rows - 1), Int32(rows - 1))
    assert_equal(reader.rows(), 0)
    for i in range(3616):
        var one: List[String] = [String(i)]
        reader.append(_row(one))
    var second = reader.take()
    assert_equal(second.num_rows(), 3616)
    var bad: List[String] = ["x"]
    var message = String("")
    try:
        reader.append(_row(bad))
    except e:
        message = String(e)
    assert_equal(message, _malformed(20001, "an integer of its type"))


def test_a_refusal_names_the_column_and_no_value() raises:
    var infos = List[MysqlColumnInfo]()
    infos.append(MysqlColumnInfo("id", MY_COL_INT64))
    infos.append(MysqlColumnInfo("d", MY_COL_DATE))
    var reader = MysqlRowReader(String("mysql://[::1]:3306/shop"), infos^)
    var good: List[String] = ["1", "2026-10-01"]
    reader.append(_row(good))
    var bad: List[String] = ["2", "0000-00-00"]
    var message = String("")
    try:
        reader.append(_row(bad))
    except e:
        message = String(e)
    assert_equal(
        message,
        "DATABASE_VALUE_UNREPRESENTABLE: read mysql://[::1]:3306/shop column=d"
        " row=2: a zero or incomplete date, which komira has no value for",
    )


def test_an_empty_reader_takes_an_empty_batch() raises:
    var reader = MysqlRowReader(String(_WHERE), _column(MY_COL_INT8))
    var b = reader.take()
    assert_equal(b.num_rows(), 0)
    assert_equal(b.num_columns(), 1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
