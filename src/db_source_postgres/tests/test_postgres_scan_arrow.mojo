# A decoded COPY batch as an Arrow RecordBatch: the schema of each column
# kind, and every value and NULL of every kind compared one by one. The batch
# is built through PgCopyBatch's own push methods, the way the COPY frame
# fills it.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from db_postgres.wire.pg_copy_frame import PgCopyBatch
from db_postgres.wire.pg_copy_types import (
    I128,
    PG_COL_BIGINT,
    PG_COL_BLOB,
    PG_COL_BOOLEAN,
    PG_COL_DATE,
    PG_COL_DECIMAL,
    PG_COL_DOUBLE,
    PG_COL_FLOAT,
    PG_COL_INTEGER,
    PG_COL_SMALLINT,
    PG_COL_TIME,
    PG_COL_TIMESTAMP,
    PG_COL_TIMESTAMPTZ,
    PG_COL_VARCHAR,
    PgCopyColumn,
)
from db_source_postgres import pg_batch_to_record_batch, pg_columns_schema


def _columns() -> List[PgCopyColumn]:
    var c = List[PgCopyColumn]()
    c.append(PgCopyColumn("c_bool", 16, PG_COL_BOOLEAN))
    c.append(PgCopyColumn("c_int2", 21, PG_COL_SMALLINT))
    c.append(PgCopyColumn("c_int4", 23, PG_COL_INTEGER))
    c.append(PgCopyColumn("c_int8", 20, PG_COL_BIGINT))
    c.append(PgCopyColumn("c_float4", 700, PG_COL_FLOAT))
    c.append(PgCopyColumn("c_float8", 701, PG_COL_DOUBLE))
    c.append(PgCopyColumn("c_numeric", 1700, PG_COL_DECIMAL, 12, 2))
    c.append(PgCopyColumn("c_text", 25, PG_COL_VARCHAR))
    c.append(PgCopyColumn("c_bytea", 17, PG_COL_BLOB))
    c.append(PgCopyColumn("c_date", 1082, PG_COL_DATE))
    c.append(PgCopyColumn("c_time", 1083, PG_COL_TIME))
    c.append(PgCopyColumn("c_timestamp", 1114, PG_COL_TIMESTAMP))
    c.append(PgCopyColumn("c_timestamptz", 1184, PG_COL_TIMESTAMPTZ))
    return c^


def _batch() -> PgCopyBatch:
    var b = PgCopyBatch(13)
    # Row 0: a value in every column.
    b.push_int(1)
    b.push_int(7)
    b.push_int(-8)
    b.push_int(9000000000)
    b.push_float(1.5)
    b.push_float(-2.25)
    b.push_decimal(I128(1234567))
    var text = String("héllo")
    b.push_bytes(text.as_bytes())
    var blob: List[UInt8] = [1, 2, 255]
    b.push_bytes(Span(blob))
    b.push_int(1)
    b.push_int(3600000000)
    b.push_int(1000000)
    b.push_int(2000000)
    # Row 1: a NULL in every column.
    for _ in range(13):
        b.push_null()
    # Row 2: the other side of the booleans and a negative decimal.
    b.push_int(0)
    b.push_int(-32768)
    b.push_int(2147483647)
    b.push_int(-1)
    b.push_float(0.0)
    b.push_float(0.0)
    b.push_decimal(I128(-5))
    b.push_bytes(String("").as_bytes())
    b.push_bytes(Span(List[UInt8]()))
    b.push_int(-1)
    b.push_int(0)
    b.push_int(-1)
    b.push_int(1)
    return b^


def test_the_schema_maps_each_column_kind_to_its_arrow_type() raises:
    var s = pg_columns_schema(_columns())
    assert_equal(s.num_columns(), 13)
    var names: List[String] = [
        "c_bool", "c_int2", "c_int4", "c_int8", "c_float4", "c_float8",
        "c_numeric", "c_text", "c_bytea", "c_date", "c_time", "c_timestamp",
        "c_timestamptz",
    ]
    for i in range(13):
        assert_equal(s.field_name(i), names[i])
    assert_true(s.field_arrow_type(0) == ArrowType.BOOL)
    assert_true(s.field_arrow_type(1) == ArrowType.INT16)
    assert_true(s.field_arrow_type(2) == ArrowType.INT32)
    assert_true(s.field_arrow_type(3) == ArrowType.INT64)
    assert_true(s.field_arrow_type(4) == ArrowType.FLOAT32)
    assert_true(s.field_arrow_type(5) == ArrowType.FLOAT64)
    assert_true(s.field_arrow_type(6) == ArrowType.DECIMAL128)
    assert_true(s.field_arrow_type(7) == ArrowType.STRING)
    assert_true(s.field_arrow_type(8) == ArrowType.BINARY)
    assert_true(s.field_arrow_type(9) == ArrowType.DATE32)
    assert_true(s.field_arrow_type(10) == ArrowType.TIME64_US)
    assert_true(s.field_arrow_type(11) == ArrowType.TIMESTAMP_US)
    assert_true(s.field_arrow_type(12) == ArrowType.TIMESTAMP_US)
    assert_equal(s.field_at_unchecked(6).decimal_precision, 12)
    assert_equal(s.field_at_unchecked(6).decimal_scale, 2)
    assert_equal(s.field_at_unchecked(11).timezone(), "")
    assert_equal(s.field_at_unchecked(12).timezone(), "UTC")


def test_every_value_and_null_reaches_its_column() raises:
    var batch = pg_batch_to_record_batch(_batch(), _columns())
    assert_equal(batch.num_rows(), 3)
    assert_equal(batch.num_columns(), 13)

    var bools = batch.column_as_boolean(0)
    assert_true(bools.get(0))
    assert_false(bools.get(2))
    var i2 = batch.column_as_primitive[DType.int16](1)
    assert_equal(i2.get(0), Int16(7))
    assert_equal(i2.get(2), Int16(-32768))
    var i4 = batch.column_as_primitive[DType.int32](2)
    assert_equal(i4.get(0), Int32(-8))
    assert_equal(i4.get(2), Int32(2147483647))
    var i8 = batch.column_as_primitive[DType.int64](3)
    assert_equal(i8.get(0), Int64(9000000000))
    assert_equal(i8.get(2), Int64(-1))
    var f4 = batch.column_as_primitive[DType.float32](4)
    assert_equal(f4.get(0), Float32(1.5))
    var f8 = batch.column_as_primitive[DType.float64](5)
    assert_equal(f8.get(0), Float64(-2.25))
    var dec = batch.column_as_decimal128(6)
    assert_equal(dec.get_i128(0), I128(1234567))
    assert_equal(dec.get_i128(2), I128(-5))
    assert_equal(dec.precision, 12)
    assert_equal(dec.scale, 2)
    var text = batch.column_as_string(7)
    assert_equal(text.get(0), "héllo")
    assert_equal(text.get(2), "")
    var blob = batch.column_as_binary(8)
    assert_equal(len(blob.get(0)), 3)
    assert_equal(blob.get(0)[2], UInt8(255))
    assert_equal(len(blob.get(2)), 0)
    var date = batch.column_as_primitive[DType.int32](9)
    assert_equal(date.get(0), Int32(1))
    assert_equal(date.get(2), Int32(-1))
    var time = batch.column_as_primitive[DType.int64](10)
    assert_equal(time.get(0), Int64(3600000000))
    var ts = batch.column_as_primitive[DType.int64](11)
    assert_equal(ts.get(0), Int64(1000000))
    assert_equal(ts.get(2), Int64(-1))
    var tz = batch.column_as_primitive[DType.int64](12)
    assert_equal(tz.get(0), Int64(2000000))
    assert_equal(tz.get(2), Int64(1))

    for c in range(13):
        assert_false(batch.column_at(c).is_null_at(0), String(c))
        assert_true(batch.column_at(c).is_null_at(1), String(c))
        assert_false(batch.column_at(c).is_null_at(2), String(c))


def test_the_column_types_of_the_batch_are_the_schemas() raises:
    var batch = pg_batch_to_record_batch(_batch(), _columns())
    assert_true(batch.column_arrow_type(0) == ArrowType.BOOL)
    assert_true(batch.column_arrow_type(1) == ArrowType.INT16)
    assert_true(batch.column_arrow_type(4) == ArrowType.FLOAT32)
    assert_true(batch.column_arrow_type(6) == ArrowType.DECIMAL128)
    assert_true(batch.column_arrow_type(7) == ArrowType.STRING)
    assert_true(batch.column_arrow_type(8) == ArrowType.BINARY)
    assert_true(batch.column_arrow_type(9) == ArrowType.DATE32)
    assert_true(batch.column_arrow_type(10) == ArrowType.TIME64_US)
    assert_true(batch.column_arrow_type(11) == ArrowType.TIMESTAMP_US)
    assert_true(batch.column_arrow_type(12) == ArrowType.TIMESTAMP_US)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
