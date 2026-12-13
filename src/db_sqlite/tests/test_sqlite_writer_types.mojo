# The SQLite value SqliteTableWriter writes for every Arrow type it holds: the
# declared type its new table's column gets, the storage class and the text of
# the value (`typeof(c)`, `quote(c)`), a NULL in every column, and the text
# spellings by value (a date before the year 1, an infinite timestamp, a
# zone, fractions of a second, a decimal's scale). The same mapping is held
# against the pinned DuckDB by test_sqlite_types_match_duckdb in
# tests/conformance/komira_sqlite_scan_conformance.

from std.tempfile import mkdtemp
from std.testing import TestSuite, assert_equal

from arrow.arrow_types import ArrowType
from arrow.bitmap import Bitmap
from arrow.column import Column
from arrow.column_builder import ColumnBuilder
from arrow.decimal_array import Decimal128Array
from arrow.large_binary_array import LargeBinaryArray
from arrow.large_string_array import LargeStringArray
from arrow.primitive_array import PrimitiveArray
from arrow.dictionary_array import StringDictionaryArray
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, SchemaBuilder
from arrow.string_array import StringArray
from arrow.string_builder import ArrowStringBuilder
from byte_buffer.heap_region import HeapRegion
from db_sqlite import SqliteTableReader, SqliteTableWriter, TABLE_WRITE_CREATE
from db_sqlite.writer_cells import (
    _date_text,
    _decimal_text,
    _time_text,
    _timestamp_text,
)


struct _Frame(Movable):
    """Two rows: a value, then NULL."""

    var columns: RecordBatchBuilder
    var schema: SchemaBuilder

    def __init__(out self):
        self.columns = RecordBatchBuilder()
        self.schema = SchemaBuilder()

    def ints[
        dtype: DType
    ](mut self, name: String, at: ArrowType, value: Int, zone: String = "") raises:
        var b = ColumnBuilder[dtype].with_capacity(2)
        b.append(Scalar[dtype](value))
        b.append_null()
        var col = b^.materialize()
        col.arrow_type = at
        self.columns.add_column(col^)
        if zone != "":
            self.schema.add_field(Field.timestamp(name, at, zone, True))
        else:
            self.schema.add_field(Field(name, at, True))

    def floats[dtype: DType](mut self, name: String, value: Float64) raises:
        var b = ColumnBuilder[dtype].with_capacity(2)
        b.append(Scalar[dtype](value))
        b.append_null()
        self.columns.add_column(b^.materialize())
        self.schema.add_field(Field(name, ArrowType.from_dtype(dtype), True))

    def boolean(mut self, name: String, value: Bool) raises:
        var b = ColumnBuilder[DType.bool].with_capacity(2)
        b.append(value)
        b.append_null()
        self.columns.add_column(b^.materialize())
        self.schema.add_field(Field(name, ArrowType.BOOL, True))

    def text(mut self, name: String, value: String) raises:
        var b = ArrowStringBuilder()
        b.push_bytes(Span(value.as_bytes()))
        b.push_null()
        self.columns.add_column(b^.build())
        self.schema.add_field(Field(name, ArrowType.STRING, True))

    def blob(mut self, name: String, value: List[UInt8]) raises:
        var b = ArrowStringBuilder()
        b.push_bytes(Span(value))
        b.push_null()
        self.columns.add_column(b^.build_binary())
        self.schema.add_field(Field(name, ArrowType.BINARY, True))

    def large_text(mut self, name: String, value: String) raises:
        var arr = LargeStringArray.from_strings_with_validity(
            [value, String("")], [True, False]
        )
        self.columns.add_column(Column.from_large_string(arr^))
        self.schema.add_field(Field(name, ArrowType.LARGE_STRING, True))

    def large_blob(mut self, name: String, value: List[UInt8]) raises:
        var arr = LargeBinaryArray.from_bytes_list([value.copy(), List[UInt8]()])
        var bm = Bitmap.create(2)
        bm.set(0)
        bm.clear(1)
        arr.validity = Optional[Bitmap[HeapRegion]](bm^)
        arr.null_count = 1
        self.columns.add_column(Column.from_large_binary(arr^))
        self.schema.add_field(Field(name, ArrowType.LARGE_BINARY, True))

    def dictionary(mut self, name: String, value: String) raises:
        var indices = PrimitiveArray[DType.int32].allocate_nullable(2)
        indices.set(0, Int32(1))
        indices._set_null(1)
        var dict = StringArray.from_strings([String("zero"), value])
        var arr = StringDictionaryArray.from_parts(indices^, dict^)
        self.columns.add_column(Column.from_dictionary(arr^))
        self.schema.add_field(Field(name, ArrowType.DICTIONARY, True))

    def decimal(mut self, name: String, precision: Int, scale: Int, value: Int) raises:
        var arr = Decimal128Array.allocate_nullable(2, precision, scale)
        arr.set_i128(0, Int128(value))
        arr.set_null(1)
        self.columns.add_column(Column.from_decimal128(arr^))
        self.schema.add_field(Field.decimal128(name, precision, scale, True))


def _written() raises -> String:
    """Write the frame below to a new table `t` and return the file's path."""
    var f = _Frame()
    f.boolean("c_bool", True)
    f.ints[DType.int8]("c_i8", ArrowType.INT8, -8)
    f.ints[DType.int16]("c_i16", ArrowType.INT16, -16)
    f.ints[DType.int32]("c_i32", ArrowType.INT32, -32)
    f.ints[DType.int64]("c_i64", ArrowType.INT64, -64)
    f.ints[DType.uint8]("c_u8", ArrowType.UINT8, 8)
    f.ints[DType.uint16]("c_u16", ArrowType.UINT16, 16)
    f.ints[DType.uint32]("c_u32", ArrowType.UINT32, 4294967295)
    f.floats[DType.float32]("c_f32", 0.5)
    f.floats[DType.float64]("c_f64", 2.25)
    f.decimal("c_dec", 9, 2, -150)
    f.text("c_str", "it's")
    f.large_text("c_large", "L")
    f.dictionary("c_dict", "d")
    f.blob("c_blob", [UInt8(171), UInt8(1)])
    f.large_blob("c_lblob", [UInt8(0), UInt8(255)])
    f.ints[DType.int32]("c_date", ArrowType.DATE32, 20698)
    f.ints[DType.int32]("c_time_s", ArrowType.TIME32_S, 45296)
    f.ints[DType.int32]("c_time_ms", ArrowType.TIME32_MS, 45296500)
    f.ints[DType.int64]("c_time_us", ArrowType.TIME64_US, 45296500000)
    f.ints[DType.int64]("c_ts_s", ArrowType.TIMESTAMP_S, 1788310923)
    f.ints[DType.int64]("c_ts_ms", ArrowType.TIMESTAMP_MS, 1788310923123)
    f.ints[DType.int64]("c_ts_us", ArrowType.TIMESTAMP_US, 1788310923250000)
    f.ints[DType.int64]("c_ts_legacy", ArrowType.TIMESTAMP, 1788310923250000)
    f.ints[DType.int64]("c_ts_ns", ArrowType.TIMESTAMP_NS, 1788310923123456789)
    f.ints[DType.int64]("c_tstz", ArrowType.TIMESTAMP_US, 1788310923500000, "UTC")
    var batch = f.columns.build(f.schema.build())
    var path = mkdtemp() + "/types.db"
    var w = SqliteTableWriter.begin(
        path, "t", TABLE_WRITE_CREATE, batch.schema.copy(), 0
    )
    w.append(batch)
    assert_equal(w.commit(), 2)
    return path


def _cells(path: String, sql: String) raises -> List[String]:
    """The first row of `sql`, each cell as text."""
    var r = SqliteTableReader(path, query=sql, batch_rows=10, busy_timeout_ms=0)
    var b = r.next_batch()
    var batch = b.take()
    var out = List[String]()
    for c in range(batch.num_columns()):
        out.append(
            String(unsafe_from_utf8=Span(batch.column_at(c).as_binary().get(0)))
        )
    return out^


def test_each_type_gets_its_declared_type_storage_class_and_text() raises:
    var path = _written()
    var names: List[String] = [
        "c_bool", "c_i8", "c_i16", "c_i32", "c_i64", "c_u8", "c_u16", "c_u32",
        "c_f32", "c_f64", "c_dec", "c_str", "c_large", "c_dict", "c_blob",
        "c_lblob", "c_date", "c_time_s", "c_time_ms", "c_time_us", "c_ts_s",
        "c_ts_ms", "c_ts_us", "c_ts_legacy", "c_ts_ns", "c_tstz",
    ]
    var declared: List[String] = [
        "BIGINT", "BIGINT", "BIGINT", "BIGINT", "BIGINT", "BIGINT", "BIGINT",
        "BIGINT", "DOUBLE", "DOUBLE", "VARCHAR", "VARCHAR", "VARCHAR", "VARCHAR",
        "BLOB", "BLOB", "VARCHAR", "VARCHAR", "VARCHAR", "VARCHAR", "VARCHAR",
        "VARCHAR", "VARCHAR", "VARCHAR", "VARCHAR", "VARCHAR",
    ]
    var storage: List[String] = [
        "integer", "integer", "integer", "integer", "integer", "integer",
        "integer", "integer", "real", "real", "text", "text", "text", "text",
        "blob", "blob", "text", "text", "text", "text", "text", "text", "text",
        "text", "text", "text",
    ]
    var quoted: List[String] = [
        "1", "-8", "-16", "-32", "-64", "8", "16", "4294967295", "0.5", "2.25",
        "'-1.50'", "'it''s'", "'L'", "'d'", "X'AB01'", "X'00FF'",
        "'2026-09-02'", "'12:34:56'", "'12:34:56.5'", "'12:34:56.5'",
        "'2026-09-02 01:02:03'", "'2026-09-02 01:02:03.123'",
        "'2026-09-02 01:02:03.25'", "'2026-09-02 01:02:03.25'",
        "'2026-09-02 01:02:03.123456789'", "'2026-09-02 01:02:03.5+00'",
    ]
    var info = _rows_of_info(path)
    assert_equal(len(info), len(names))
    for i in range(len(names)):
        assert_equal(info[i], names[i] + "|" + declared[i], "declared type of " + names[i])
        var got = _cells(
            path,
            'SELECT typeof("' + names[i] + '"), quote("' + names[i] + '") FROM t ORDER BY rowid',
        )
        assert_equal(got[0], storage[i], "storage class of " + names[i])
        assert_equal(got[1], quoted[i], "value of " + names[i])
        var null_row = _cells(
            path,
            'SELECT typeof("' + names[i] + '"), quote("' + names[i]
            + '") FROM t ORDER BY rowid DESC',
        )
        assert_equal(null_row[0], "null", "NULL of " + names[i])
        assert_equal(null_row[1], "NULL")


def _rows_of_info(path: String) raises -> List[String]:
    var out = List[String]()
    var r = SqliteTableReader(
        path,
        query="SELECT name || '|' || type FROM pragma_table_info('t') ORDER BY cid",
        batch_rows=100,
        busy_timeout_ms=0,
    )
    var b = r.next_batch()
    var batch = b.take()
    for row in range(batch.num_rows()):
        out.append(
            String(unsafe_from_utf8=Span(batch.column_at(0).as_binary().get(row)))
        )
    return out^


def test_a_date_is_four_digits_of_year_and_a_year_before_one_is_bc() raises:
    assert_equal(_date_text(0), "1970-01-01")
    assert_equal(_date_text(20698), "2026-09-02")
    assert_equal(_date_text(-719162), "0001-01-01")
    assert_equal(_date_text(-719163), "0001-12-31 (BC)")
    assert_equal(_date_text(-719528), "0001-01-01 (BC)")


def test_an_infinite_date_is_written_as_duckdb_casts_it() raises:
    assert_equal(_date_text(2147483647), "infinity")
    assert_equal(_date_text(-2147483647), "-infinity")
    assert_equal(_date_text(2147483646), "5881580-07-10")


def test_a_timestamp_shows_its_fraction_without_trailing_zeros_and_its_zone() raises:
    assert_equal(_timestamp_text(0, ArrowType.TIMESTAMP_US, False), "1970-01-01 00:00:00")
    assert_equal(
        _timestamp_text(-1, ArrowType.TIMESTAMP_US, False),
        "1969-12-31 23:59:59.999999",
    )
    assert_equal(
        _timestamp_text(1500000, ArrowType.TIMESTAMP_US, False),
        "1970-01-01 00:00:01.5",
    )
    assert_equal(
        _timestamp_text(-1, ArrowType.TIMESTAMP_MS, False), "1969-12-31 23:59:59.999"
    )
    assert_equal(
        _timestamp_text(-1, ArrowType.TIMESTAMP_NS, False),
        "1969-12-31 23:59:59.999999999",
    )
    assert_equal(
        _timestamp_text(-1, ArrowType.TIMESTAMP_S, False), "1969-12-31 23:59:59"
    )
    assert_equal(
        _timestamp_text(0, ArrowType.TIMESTAMP_US, True), "1970-01-01 00:00:00+00"
    )
    assert_equal(_timestamp_text(Int64.MAX, ArrowType.TIMESTAMP_US, False), "infinity")
    assert_equal(_timestamp_text(-Int64.MAX, ArrowType.TIMESTAMP_US, True), "-infinity")
    assert_equal(
        _timestamp_text(-62135596800000000, ArrowType.TIMESTAMP_US, False),
        "0001-01-01 00:00:00",
    )


def test_a_time_shows_its_fraction_without_trailing_zeros() raises:
    assert_equal(_time_text(0, ArrowType.TIME64_US), "00:00:00")
    assert_equal(_time_text(86399999999, ArrowType.TIME64_US), "23:59:59.999999")
    assert_equal(_time_text(45296500, ArrowType.TIME32_MS), "12:34:56.5")
    assert_equal(_time_text(45296, ArrowType.TIME32_S), "12:34:56")


def test_a_decimal_keeps_all_of_its_scale() raises:
    assert_equal(_decimal_text(Int128(-150), 2), "-1.50")
    assert_equal(_decimal_text(Int128(0), 2), "0.00")
    assert_equal(_decimal_text(Int128(42), 0), "42")
    assert_equal(_decimal_text(Int128(-1), 10), "-0.0000000001")
    assert_equal(_decimal_text(Int128(5), 1), "0.5")
    assert_equal(
        _decimal_text(
            Int128(123456789012345678) * Int128(1000000000000) + Int128(901234567890), 10
        ),
        "12345678901234567890.1234567890",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
