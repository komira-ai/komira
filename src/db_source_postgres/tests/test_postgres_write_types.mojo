# The type plan of a Postgres write (postgres_write_types.mojo) and what it
# sends: the Postgres type a CREATE TABLE gives every Arrow type, the types
# refused by name, the casts an append makes into an existing column, and the
# bytes of every value in the fake's typed send layouts. Most tests call the
# plan directly; the cast tests run a write against the fake server.
#
# What each test proves:
#   * test_pg_write_column_maps_every_created_type: the declared type and the
#     OID of every Arrow type a write holds, with and without a time zone.
#   * test_pg_write_column_refuses_every_other_type: each type the design
#     refuses, and a decimal outside numeric's precision and scale, is None.
#   * test_pg_cast_column_allows_the_documented_pairs_only: a cast to every OID
#     the plan allows and a refusal for pairs it does not.
#   * test_pg_oid_text_names_the_types: the spelling of each Postgres type in a
#     refusal.
#   * test_pg_encode_rows_writes_every_created_type_in_its_send_layout: one
#     value and one NULL of every created type, compared byte for byte with the
#     fake's encoders (epoch shift, scaled times, numeric digits, interval).
#   * test_pg_encode_rows_sends_casts_in_the_target_layout: integers as
#     smallint, integer, bigint and numeric, a float as double precision, a
#     string as jsonb and uuid, in the target type's bytes.
#   * test_pg_encode_rows_refuses_a_value_that_does_not_fit: an integer outside
#     smallint, integer or bigint, a UINT64 above bigint, a time outside 64
#     bits and a text that is not a UUID are refused naming the column, the
#     row of the write and the types, never the value.
#   * test_pg_encode_rows_keeps_infinite_timestamps_and_cuts_negative_nanos:
#     DuckDB's infinite timestamp passes through a unit scaling, and a negative
#     interval of nanoseconds is cut toward zero.
#   * test_pg_encode_rows_refuses_a_column_it_cannot_send: a plan with a bad
#     numeric scale, no encoding or an unsent Arrow type is refused or raised
#     by whole message.
#   * test_pg_write_types_unsupported_column_is_refused_before_connecting: each
#     refused type is DATABASE_TYPE_UNSUPPORTED by whole message, and no
#     login is asked.

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.bitmap import Bitmap
from arrow.column import Column
from arrow.column_builder import ColumnBuilder
from arrow.decimal_array import Decimal128Array
from arrow.dictionary_array import StringDictionaryArray
from arrow.interval_mdn_array import IntervalMonthDayNanoArray
from arrow.large_binary_array import LargeBinaryArray
from arrow.large_string_array import LargeStringArray
from arrow.primitive_array import PrimitiveArray
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.string_array import StringArray
from arrow.string_builder import ArrowStringBuilder
from byte_buffer.heap_region import HeapRegion
from db_postgres.wire.pg_config import PgTlsMode
from db_postgres.wire.pg_copy_in import PgCopyRows
from db_source import DbLogin, DbLoginSource
from db_source_postgres import (
    PostgresTableWriter,
    PostgresWriteTarget,
)
from db_source_postgres.postgres_write_types import (
    PgEncodeRefusal,
    PgWriteColumn,
    pg_arrow_type_text,
    pg_cast_column,
    pg_encode_rows,
    pg_oid_text,
    pg_write_column,
)
from komira_test_fake_postgres import FakePgRow, FakePgValue
from plan_wire import DATABASE_WRITE_CREATE
from secret_store import SecretValue

comptime _CRED = "uri.3f9a0c1d2b7e4a51"
comptime _USER = "komira"
comptime _PASSWORD = "pw-marker-7c1e"


comptime _RT = BlockingRuntime[NoopSink]


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor for the calling thread: epoll on Linux, kqueue on macOS."""
    comptime backend = (
        BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    )
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)


struct StaticPgLogins(DbLoginSource):
    """The logins of a test: one sealed credential, the user and password it
    holds. Any other name is the message a session gives for a credential it
    holds no value for."""

    var credential: String
    var user: String
    var password: String

    def __init__(
        out self, var credential: String, var user: String, var password: String
    ):
        self.credential = credential^
        self.user = user^
        self.password = password^

    def login(self, credential: String, location: String) raises -> DbLogin:
        if credential != self.credential:
            raise Error(
                "CREDENTIAL_UNBOUND: credential="
                + credential
                + " has no sealed value on this session"
            )
        return DbLogin(self.user.copy(), SecretValue.from_string(self.password))


struct _Frame(Movable):
    """Two rows: a value, then NULL."""

    var columns: RecordBatchBuilder
    var schema: SchemaBuilder

    def __init__(out self):
        self.columns = RecordBatchBuilder()
        self.schema = SchemaBuilder()

    def ints[
        dtype: DType
    ](
        mut self, name: String, at: ArrowType, value: Int, zone: String = ""
    ) raises:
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
        var arr = LargeBinaryArray.from_bytes_list(
            [value.copy(), List[UInt8]()]
        )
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

    def decimal(
        mut self, name: String, precision: Int, scale: Int, value: Int
    ) raises:
        var arr = Decimal128Array.allocate_nullable(2, precision, scale)
        arr.set_i128(0, Int128(value))
        arr.set_null(1)
        self.columns.add_column(Column.from_decimal128(arr^))
        self.schema.add_field(Field.decimal128(name, precision, scale, True))

    def interval(
        mut self, name: String, months: Int32, days: Int32, nanos: Int64
    ) raises:
        var arr = IntervalMonthDayNanoArray.allocate_nullable(2)
        arr.set_triple(0, months, days, nanos)
        arr.set_null(1)
        self.columns.add_column(Column.from_interval_mdn(arr^))
        self.schema.add_field(
            Field(name, ArrowType.INTERVAL_MONTH_DAY_NANO, True)
        )


def _plan(schema: Schema) -> List[PgWriteColumn]:
    var out = List[PgWriteColumn]()
    for c in range(schema.num_columns()):
        out.append(
            pg_write_column(
                schema.field_name(c),
                schema.field_arrow_type(c),
                schema.field_tz(c) != "",
                schema.field_decimal_precision(c),
                schema.field_decimal_scale(c),
            ).value().copy()
        )
    return out^


def _encoded(
    batch: RecordBatch, columns: List[PgWriteColumn], first_row: Int = 1
) raises -> List[UInt8]:
    """The tuples of `batch` as a COPY stream holds them; the batch must hold
    nothing refused."""
    var rows = PgCopyRows()
    var refusal = pg_encode_rows(batch, columns, first_row, rows)
    assert_false(Bool(refusal))
    return rows.take()


def _refusal(
    batch: RecordBatch, columns: List[PgWriteColumn], first_row: Int = 1
) raises -> PgEncodeRefusal:
    var rows = PgCopyRows()
    var refusal = pg_encode_rows(batch, columns, first_row, rows)
    assert_true(Bool(refusal))
    return refusal.take()


def _nulls(count: Int) -> List[UInt8]:
    var row = FakePgRow()
    for _ in range(count):
        row.add(FakePgValue.null())
    return row.tuple_bytes()


def _interval(micros: Int64, days: Int32, months: Int32) -> FakePgValue:
    var b = FakePgValue.int8(micros).bytes.copy()
    b.extend(FakePgValue.int4(days).bytes.copy())
    b.extend(FakePgValue.int4(months).bytes.copy())
    return FakePgValue(False, b^)


def _single_int64(values: List[Int64], at: ArrowType) raises -> RecordBatch:
    """One column `c` of `at` (INT64 or a timestamp or time), holding
    `values`."""
    var b = ColumnBuilder[DType.int64].with_capacity(len(values))
    for i in range(len(values)):
        b.append(values[i])
    var col = b^.materialize()
    col.arrow_type = at
    var rbb = RecordBatchBuilder()
    rbb.add_column(col^)
    var sb = SchemaBuilder()
    sb.add_field(Field(String("c"), at, True))
    return rbb.build(sb.build())


def _single_text(values: List[String]) raises -> RecordBatch:
    var b = ArrowStringBuilder()
    for i in range(len(values)):
        b.push_bytes(Span(values[i].as_bytes()))
    var rbb = RecordBatchBuilder()
    rbb.add_column(b^.build())
    var sb = SchemaBuilder()
    sb.add_field(Field(String("c"), ArrowType.STRING, True))
    return rbb.build(sb.build())


def test_pg_write_column_maps_every_created_type() raises:
    var types: List[ArrowType] = [
        ArrowType.BOOL,
        ArrowType.INT8,
        ArrowType.INT16,
        ArrowType.UINT8,
        ArrowType.INT32,
        ArrowType.UINT16,
        ArrowType.INT64,
        ArrowType.UINT32,
        ArrowType.UINT64,
        ArrowType.FLOAT32,
        ArrowType.FLOAT64,
        ArrowType.STRING,
        ArrowType.LARGE_STRING,
        ArrowType.DICTIONARY,
        ArrowType.BINARY,
        ArrowType.LARGE_BINARY,
        ArrowType.DATE32,
        ArrowType.TIME32_S,
        ArrowType.TIME32_MS,
        ArrowType.TIME64_US,
        ArrowType.TIMESTAMP,
        ArrowType.TIMESTAMP_S,
        ArrowType.TIMESTAMP_MS,
        ArrowType.TIMESTAMP_US,
        ArrowType.INTERVAL_MONTH_DAY_NANO,
    ]
    var declared: List[String] = [
        "boolean",
        "smallint",
        "smallint",
        "smallint",
        "integer",
        "integer",
        "bigint",
        "bigint",
        "numeric(20,0)",
        "real",
        "double precision",
        "text",
        "text",
        "text",
        "bytea",
        "bytea",
        "date",
        "time",
        "time",
        "time",
        "timestamp",
        "timestamp",
        "timestamp",
        "timestamp",
        "interval",
    ]
    var oids: List[Int] = [
        16, 21, 21, 21, 23, 23, 20, 20, 1700, 700, 701, 25, 25, 25, 17, 17,
        1082, 1083, 1083, 1083, 1114, 1114, 1114, 1114, 1186,
    ]
    for i in range(len(types)):
        var plan = pg_write_column("c", types[i], False, 0, 0)
        assert_true(Bool(plan), String(types[i]))
        assert_equal(plan.value().declared, declared[i])
        assert_equal(Int(plan.value().oid), oids[i])
        assert_equal(plan.value().name, "c")
    var dec = pg_write_column("c", ArrowType.DECIMAL128, False, 12, 4).value().copy()
    assert_equal(dec.declared, "numeric(12,4)")
    assert_equal(dec.scale, 4)
    assert_equal(Int(dec.oid), 1700)
    var zoned: List[ArrowType] = [
        ArrowType.TIMESTAMP_S,
        ArrowType.TIMESTAMP_MS,
        ArrowType.TIMESTAMP_US,
    ]
    for i in range(len(zoned)):
        var plan = pg_write_column("c", zoned[i], True, 0, 0).value().copy()
        assert_equal(plan.declared, "timestamptz")
        assert_equal(Int(plan.oid), 1184)
        assert_true(plan.zoned)


def test_pg_write_column_refuses_every_other_type() raises:
    var refused: List[ArrowType] = [
        ArrowType.NULL,
        ArrowType.FLOAT16,
        ArrowType.DATE64,
        ArrowType.TIME64_NS,
        ArrowType.TIMESTAMP_NS,
        ArrowType.DURATION_S,
        ArrowType.DURATION_MS,
        ArrowType.DURATION_US,
        ArrowType.DURATION_NS,
        ArrowType.INTERVAL_YEAR_MONTH,
        ArrowType.INTERVAL_DAY_TIME,
        ArrowType.LIST,
        ArrowType.LARGE_LIST,
        ArrowType.STRUCT,
        ArrowType.MAP,
        ArrowType.UNION_SPARSE,
        ArrowType.UNION_DENSE,
        ArrowType.DECIMAL256,
        ArrowType.FIXED_SIZE_BINARY,
    ]
    for i in range(len(refused)):
        assert_false(
            Bool(pg_write_column("c", refused[i], False, 0, 0)), String(refused[i])
        )
    assert_false(Bool(pg_write_column("c", ArrowType.TIMESTAMP_NS, True, 0, 0)))
    assert_false(Bool(pg_write_column("c", ArrowType.DECIMAL128, False, 0, 0)))
    assert_false(Bool(pg_write_column("c", ArrowType.DECIMAL128, False, 39, 2)))
    assert_false(Bool(pg_write_column("c", ArrowType.DECIMAL128, False, 9, -1)))
    assert_false(Bool(pg_write_column("c", ArrowType.DECIMAL128, False, 9, 10)))


def _casts(at: ArrowType, zoned: Bool, allowed: List[Int]) raises:
    """`at` casts to exactly the OIDs `allowed` among every OID the plan
    knows."""
    var base = pg_write_column("c", at, zoned, 9, 2).value().copy()
    var all: List[Int] = [
        16, 17, 20, 21, 23, 25, 114, 700, 701, 1042, 1043, 1082, 1083, 1114,
        1184, 1186, 1700, 2950, 3802, 600,
    ]
    for i in range(len(all)):
        var cast = pg_cast_column(base, UInt32(all[i]))
        var want = False
        for a in range(len(allowed)):
            if allowed[a] == all[i]:
                want = True
        assert_equal(Bool(cast), want, String(at) + " to " + String(all[i]))
        if cast:
            assert_equal(cast.value().name, "c")
            assert_equal(Int(cast.value().oid), all[i])
            assert_equal(cast.value().declared, pg_oid_text(UInt32(all[i])))


def test_pg_cast_column_allows_the_documented_pairs_only() raises:
    var ints: List[Int] = [20, 21, 23, 1700]
    _casts(ArrowType.INT8, False, ints)
    _casts(ArrowType.INT16, False, ints)
    _casts(ArrowType.INT32, False, ints)
    _casts(ArrowType.INT64, False, ints)
    _casts(ArrowType.UINT8, False, ints)
    _casts(ArrowType.UINT16, False, ints)
    _casts(ArrowType.UINT32, False, ints)
    _casts(ArrowType.UINT64, False, ints)
    _casts(ArrowType.BOOL, False, [16])
    _casts(ArrowType.FLOAT32, False, [700, 701])
    _casts(ArrowType.FLOAT64, False, [701])
    _casts(ArrowType.DECIMAL128, False, [1700])
    var strings: List[Int] = [25, 114, 1042, 1043, 2950, 3802]
    _casts(ArrowType.STRING, False, strings)
    _casts(ArrowType.LARGE_STRING, False, strings)
    _casts(ArrowType.DICTIONARY, False, strings)
    _casts(ArrowType.BINARY, False, [17])
    _casts(ArrowType.LARGE_BINARY, False, [17])
    _casts(ArrowType.DATE32, False, [1082])
    _casts(ArrowType.TIME32_S, False, [1083])
    _casts(ArrowType.TIME32_MS, False, [1083])
    _casts(ArrowType.TIME64_US, False, [1083])
    _casts(ArrowType.TIMESTAMP_S, False, [1114])
    _casts(ArrowType.TIMESTAMP_MS, False, [1114])
    _casts(ArrowType.TIMESTAMP_US, False, [1114])
    _casts(ArrowType.TIMESTAMP_US, True, [1184])
    _casts(ArrowType.INTERVAL_MONTH_DAY_NANO, False, [1186])


def test_pg_oid_text_names_the_types() raises:
    var oids: List[Int] = [
        16, 17, 20, 21, 23, 25, 114, 700, 701, 1042, 1043, 1082, 1083, 1114,
        1184, 1186, 1700, 2950, 3802, 600, 99999,
    ]
    var names: List[String] = [
        "boolean",
        "bytea",
        "bigint",
        "smallint",
        "integer",
        "text",
        "json",
        "real",
        "double precision",
        "character",
        "character varying",
        "date",
        "time",
        "timestamp",
        "timestamp with time zone",
        "interval",
        "numeric",
        "uuid",
        "jsonb",
        "'point'",
        "oid 99999",
    ]
    for i in range(len(oids)):
        assert_equal(pg_oid_text(UInt32(oids[i])), names[i])
    assert_equal(
        pg_arrow_type_text(ArrowType.TIMESTAMP_US, True),
        String(ArrowType.TIMESTAMP_US) + " with a time zone",
    )
    assert_equal(
        pg_arrow_type_text(ArrowType.INT64, False), String(ArrowType.INT64)
    )


def test_pg_encode_rows_writes_every_created_type_in_its_send_layout() raises:
    var f = _Frame()
    f.boolean("c_bool", True)
    f.ints[DType.int8]("c_i8", ArrowType.INT8, -8)
    f.ints[DType.int16]("c_i16", ArrowType.INT16, -16)
    f.ints[DType.int32]("c_i32", ArrowType.INT32, -32)
    f.ints[DType.int64]("c_i64", ArrowType.INT64, -64)
    f.ints[DType.uint8]("c_u8", ArrowType.UINT8, 8)
    f.ints[DType.uint16]("c_u16", ArrowType.UINT16, 16)
    f.ints[DType.uint32]("c_u32", ArrowType.UINT32, 4294967295)
    f.ints[DType.uint64]("c_u64", ArrowType.UINT64, 9223372036854775807)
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
    f.ints[DType.int64](
        "c_tstz", ArrowType.TIMESTAMP_US, 1788310923500000, "UTC"
    )
    f.interval("c_ival", 14, -3, 3000500)
    var batch = f.columns.build(f.schema.build())
    var columns = _plan(batch.schema)
    var want = FakePgRow()
    want.add(FakePgValue.boolean(True))
    want.add(FakePgValue.int2(-8))
    want.add(FakePgValue.int2(-16))
    want.add(FakePgValue.int4(-32))
    want.add(FakePgValue.int8(-64))
    want.add(FakePgValue.int2(8))
    want.add(FakePgValue.int4(16))
    want.add(FakePgValue.int8(4294967295))
    want.add(FakePgValue.numeric("9223372036854775807"))
    want.add(FakePgValue.float4(0.5))
    want.add(FakePgValue.float8(2.25))
    want.add(FakePgValue.numeric("-1.50"))
    want.add(FakePgValue.text("it's"))
    want.add(FakePgValue.text("L"))
    want.add(FakePgValue.text("d"))
    want.add(FakePgValue.bytea([UInt8(171), UInt8(1)]))
    want.add(FakePgValue.bytea([UInt8(0), UInt8(255)]))
    want.add(FakePgValue.date(9741))
    want.add(FakePgValue.time(45296000000))
    want.add(FakePgValue.time(45296500000))
    want.add(FakePgValue.time(45296500000))
    want.add(FakePgValue.timestamp(841626123000000))
    want.add(FakePgValue.timestamp(841626123123000))
    want.add(FakePgValue.timestamp(841626123250000))
    want.add(FakePgValue.timestamp(841626123250000))
    want.add(FakePgValue.timestamptz(841626123500000))
    want.add(_interval(3000, -3, 14))
    var expected = want.tuple_bytes()
    expected.extend(_nulls(27))
    assert_equal(_encoded(batch, columns), expected)


def test_pg_encode_rows_sends_casts_in_the_target_layout() raises:
    # int64 into smallint, integer and numeric; float32 into double precision.
    var f = _Frame()
    f.ints[DType.int64]("a", ArrowType.INT64, 7)
    f.ints[DType.int64]("b", ArrowType.INT64, -70000)
    f.ints[DType.int64]("c", ArrowType.INT64, 12)
    f.ints[DType.int64]("d", ArrowType.INT64, 5000000000)
    f.floats[DType.float32]("e", 0.5)
    f.text("g", "123e4567-e89b-12d3-a456-426614174000")
    f.text("h", "{\"k\": 1}")
    f.text("i", "ab")
    f.text("j", "x")
    f.ints[DType.uint64]("k", ArrowType.UINT64, 9223372036854775807)
    var batch = f.columns.build(f.schema.build())
    var columns = List[PgWriteColumn]()
    var oids: List[Int] = [21, 23, 1700, 20, 701, 2950, 3802, 25, 1043, 20]
    for c in range(len(oids)):
        var base = pg_write_column(
            batch.schema.field_name(c), batch.schema.field_arrow_type(c), False, 0, 0
        ).value().copy()
        columns.append(pg_cast_column(base, UInt32(oids[c])).value().copy())
    var want = FakePgRow()
    want.add(FakePgValue.int2(7))
    want.add(FakePgValue.int4(-70000))
    want.add(FakePgValue.numeric("12"))
    want.add(FakePgValue.int8(5000000000))
    want.add(FakePgValue.float8(0.5))
    want.add(
        FakePgValue.bytea(
            [
                UInt8(0x12), UInt8(0x3E), UInt8(0x45), UInt8(0x67),
                UInt8(0xE8), UInt8(0x9B), UInt8(0x12), UInt8(0xD3),
                UInt8(0xA4), UInt8(0x56), UInt8(0x42), UInt8(0x66),
                UInt8(0x14), UInt8(0x17), UInt8(0x40), UInt8(0x00),
            ]
        )
    )
    var json = List[UInt8]()
    json.append(UInt8(1))
    for b in String("{\"k\": 1}").as_bytes():
        json.append(b)
    want.add(FakePgValue.bytea(json))
    want.add(FakePgValue.text("ab"))
    want.add(FakePgValue.text("x"))
    want.add(FakePgValue.int8(9223372036854775807))
    var expected = want.tuple_bytes()
    expected.extend(_nulls(10))
    assert_equal(_encoded(batch, columns), expected)


def test_pg_encode_rows_refuses_a_value_that_does_not_fit() raises:
    var batch = _single_int64([Int64(1), Int64(32767), Int64(32768)], ArrowType.INT64)
    var small = pg_cast_column(
        pg_write_column("c", ArrowType.INT64, False, 0, 0).value().copy(), UInt32(21)
    ).value().copy()
    var refusal = _refusal(batch, [small^], 10)
    assert_equal(refusal.column, "c")
    assert_equal(refusal.row, 12)
    assert_equal(
        refusal.reason, "the " + String(ArrowType.INT64) + " value does not fit smallint"
    )
    var medium = pg_cast_column(
        pg_write_column("c", ArrowType.INT64, False, 0, 0).value().copy(), UInt32(23)
    ).value().copy()
    var big = _single_int64([Int64(2147483648)], ArrowType.INT64)
    assert_equal(
        _refusal(big, [medium^]).reason,
        "the " + String(ArrowType.INT64) + " value does not fit integer",
    )
    # A UINT64 above bigint fits numeric and nothing smaller.
    var ub = ColumnBuilder[DType.uint64].with_capacity(1)
    ub.append(UInt64(9223372036854775808))
    var rbb = RecordBatchBuilder()
    rbb.add_column(ub^.materialize())
    var sb = SchemaBuilder()
    sb.add_field(Field(String("c"), ArrowType.UINT64, True))
    var u = rbb.build(sb.build())
    var wide = pg_write_column("c", ArrowType.UINT64, False, 0, 0).value().copy()
    var as_bigint = pg_cast_column(wide, UInt32(20)).value().copy()
    assert_equal(
        _refusal(u, [as_bigint^]).reason,
        "the " + String(ArrowType.UINT64) + " value does not fit bigint",
    )
    var numeric = _encoded(u, [wide^])
    assert_equal(len(numeric) > 0, True)
    # A time of seconds outside 64 bits of microseconds.
    var times = _single_int64([Int64(9000000000000000)], ArrowType.TIMESTAMP_S)
    var ts = pg_write_column("c", ArrowType.TIMESTAMP_S, False, 0, 0).value().copy()
    assert_equal(
        _refusal(times, [ts^]).reason,
        "the " + String(ArrowType.TIMESTAMP_S) + " value does not fit timestamp",
    )
    # Text that is not a UUID.
    var texts = _single_text(
        [String("123e4567-e89b-12d3-a456-426614174000"), String("not a uuid")]
    )
    var as_uuid = pg_cast_column(
        pg_write_column("c", ArrowType.STRING, False, 0, 0).value().copy(), UInt32(2950)
    ).value().copy()
    var bad = _refusal(texts, [as_uuid^], 5)
    assert_equal(bad.column, "c")
    assert_equal(bad.row, 6)
    assert_equal(bad.reason, "the text is not a UUID")
    assert_false(String("not a uuid") in bad.reason)


def test_pg_encode_rows_keeps_infinite_timestamps_and_cuts_negative_nanos() raises:
    var inf = _single_int64(
        [Int64.MAX, -Int64.MAX, Int64(0)], ArrowType.TIMESTAMP_S
    )
    var ts = pg_write_column("c", ArrowType.TIMESTAMP_S, False, 0, 0).value().copy()
    var want = FakePgRow()
    want.add(FakePgValue.timestamp(Int64.MAX))
    var first = want.tuple_bytes()
    var second_row = FakePgRow()
    second_row.add(FakePgValue.timestamp(Int64.MIN))
    var third_row = FakePgRow()
    third_row.add(FakePgValue.timestamp(-946684800000000))
    var expected = first.copy()
    expected.extend(second_row.tuple_bytes())
    expected.extend(third_row.tuple_bytes())
    assert_equal(_encoded(inf, [ts^]), expected)
    var f = _Frame()
    f.interval("c_ival", 0, 0, -1500)
    var batch = f.columns.build(f.schema.build())
    var row = FakePgRow()
    row.add(_interval(-1, 0, 0))
    var iv = row.tuple_bytes()
    iv.extend(_nulls(1))
    assert_equal(_encoded(batch, _plan(batch.schema)), iv)


def test_pg_encode_rows_refuses_a_column_it_cannot_send() raises:
    var batch = _single_int64([Int64(1)], ArrowType.INT64)
    var base = pg_write_column("c", ArrowType.INT64, False, 0, 0).value().copy()
    var scaled = PgWriteColumn(
        "c", ArrowType.INT64, False, 50, "numeric", UInt32(1700), UInt8(5)
    )
    assert_equal(
        _refusal(batch, [scaled^]).reason,
        "the decimal scale 50 is not one Postgres holds",
    )
    var bare = PgWriteColumn(
        "c", ArrowType.INT64, False, 0, "bigint", UInt32(20), UInt8(0)
    )
    assert_equal(_refusal(batch, [bare^]).reason, "the column has no encoding")
    var other = PgWriteColumn(
        "c", ArrowType.DATE64, False, 0, "date", UInt32(1082), UInt8(12)
    )
    var raised = String("")
    try:
        var rows = PgCopyRows()
        _ = pg_encode_rows(batch, [other^], 1, rows)
    except e:
        raised = String(e)
    assert_equal(
        raised,
        "pg_encode_rows: the type "
        + String(ArrowType.DATE64)
        + " is not one a write sends",
    )
    assert_equal(base.name, "c")


def test_pg_write_types_unsupported_column_is_refused_before_connecting() raises:
    var target = PostgresWriteTarget(
        String("127.0.0.1"),
        UInt16(1),
        String("crm"),
        PgTlsMode.require(),
        String("public"),
        String("t"),
        String(_CRED),
    )
    # The login source holds no value, so a begin that reached it would say so.
    var logins = StaticPgLogins(String("other"), String(_USER), String(_PASSWORD))
    var refused: List[ArrowType] = [
        ArrowType.FLOAT16,
        ArrowType.DATE64,
        ArrowType.TIME64_NS,
        ArrowType.DURATION_US,
        ArrowType.INTERVAL_YEAR_MONTH,
        ArrowType.LIST,
        ArrowType.STRUCT,
        ArrowType.DECIMAL256,
        ArrowType.FIXED_SIZE_BINARY,
    ]
    for i in range(len(refused)):
        var sb = SchemaBuilder()
        sb.add_field(Field(String("id"), ArrowType.INT64, True))
        sb.add_field(Field(String("c"), refused[i], True))
        var message = String("")
        try:
            _ = PostgresTableWriter[StaticPgLogins, _RT].begin(
                logins,
                target,
                DATABASE_WRITE_CREATE,
                sb.build(),
                _reactor(),
            )
        except e:
            message = String(e)
        assert_equal(
            message,
            "DATABASE_TYPE_UNSUPPORTED: write postgres://127.0.0.1:1/crm"
            " table=public.t column=c tls=require: the type "
            + String(refused[i])
            + " cannot be written to Postgres",
        )
    var zoned = SchemaBuilder()
    zoned.add_field(Field.timestamp(String("ts"), ArrowType.TIMESTAMP_NS, String("UTC"), True))
    var text = String("")
    try:
        _ = PostgresTableWriter[StaticPgLogins, _RT].begin(
            logins,
            target,
            DATABASE_WRITE_CREATE,
            zoned.build(),
            _reactor(),
        )
    except e:
        text = String(e)
    assert_equal(
        text,
        "DATABASE_TYPE_UNSUPPORTED: write postgres://127.0.0.1:1/crm"
        " table=public.t column=ts tls=require: the type "
        + String(ArrowType.TIMESTAMP_NS)
        + " with a time zone cannot be written to Postgres",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
