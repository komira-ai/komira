"""db_postgres.wire: the COPY reader's column types and binary decoders.

Each decoder reads bytes built here from the type's `*send` layout, at the
boundaries of its type; every refusal is asserted by its full text.

What each test holds:

  1. Every OID of the design's Postgres type table maps to its komira type;
     numeric reads as DECIMAL(p, s) for p <= 38 and as DOUBLE with no
     precision, p = 39, a negative scale or a scale above the precision.
  2. A column whose OID has no mapping is refused by name before anything is
     read, naming a built-in type ('point', 'uuid', 'jsonb') or the OID of
     any other; a later column is refused after earlier ones map; a
     `require` site names its TLS mode.
  3. Integers: the smallint, integer and bigint limits; a field of the wrong
     length is STORAGE_MALFORMED.
  4. Booleans: 0, 1 and any other byte; floats: NaN, the infinities and 1.0
     from their bits.
  5. numeric as DECIMAL: 38 nines fits DECIMAL(38, 0), 39 is refused; signs,
     scales, a fraction past the scale refused; NaN, Infinity and -Infinity
     refused.
  6. numeric as DOUBLE: 39 digits round to the nearest double; NaN and the
     infinities are the float values; zero, leading and trailing zero digits;
     a value past the double range refused, one below it 0.0.
  7. Malformed numeric fields: a short header, a digit count that disagrees
     with the length, an unknown sign word, a digit over 9999.
  8. date: infinity and -infinity refused; the last day of DuckDB's DATE
     range read, the day after refused.
  9. time: midnight and 24:00:00 read, a microsecond either side refused.
 10. timestamp and timestamptz: infinity and -infinity refused (naming the
     type); the last microsecond of DuckDB's TIMESTAMP range read, the next
     refused; the earliest finite Postgres value read.
"""

from std.math import isinf, isnan
from std.testing import assert_equal, assert_false, assert_true

from db_postgres.wire.pg_config import PgSite, PgTlsMode
from db_postgres.wire.pg_copy_types import (
    I128,
    PgCopyColumn,
    decode_bool_copy,
    decode_date_copy,
    decode_float4_copy,
    decode_float8_copy,
    decode_int2_copy,
    decode_int4_copy,
    decode_int8_copy,
    decode_numeric_decimal,
    decode_numeric_double,
    decode_time_copy,
    decode_timestamp_copy,
    pg_copy_columns,
    pg_type_name,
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
)
from db_postgres.wire.pgwire import ColumnDesc, put_i16_be, put_i32_be
from db_postgres.wire.pg_binary import put_i64_be


# -----------------------------------------------------------------------------
# Byte builders, from the `*send` layouts
# -----------------------------------------------------------------------------
def _i16(v: Int) -> List[UInt8]:
    var b = List[UInt8]()
    put_i16_be(b, Int16(v))
    return b^


def _i32(v: Int32) -> List[UInt8]:
    var b = List[UInt8]()
    put_i32_be(b, v)
    return b^


def _i64(v: Int64) -> List[UInt8]:
    var b = List[UInt8]()
    put_i64_be(b, v)
    return b^


def _numeric(sign: Int, weight: Int, dscale: Int, digits: List[Int]) -> List[UInt8]:
    """numeric_send: digit count, weight, sign word, display scale, digits."""
    var b = List[UInt8]()
    put_i16_be(b, Int16(len(digits)))
    put_i16_be(b, Int16(weight))
    put_i16_be(b, Int16(sign))
    put_i16_be(b, Int16(dscale))
    for d in digits:
        put_i16_be(b, Int16(d))
    return b^


comptime POS = 0x0000
comptime NEG = 0x4000
comptime NAN = 0xC000
comptime PINF = 0xD000
comptime NINF = 0xF000


def _nines(groups: Int, lead: Int) -> List[Int]:
    """A leading base-10000 digit `lead`, then `groups` digits of 9999."""
    var d: List[Int] = [lead]
    for _ in range(groups):
        d.append(9999)
    return d^


def _site() -> PgSite:
    return PgSite.of(
        String("db.example.com"), UInt16(5432), String("crm"), PgTlsMode.verify_full()
    )


def _col(name: String, oid: UInt32, typmod: Int32 = -1) -> ColumnDesc:
    return ColumnDesc(name, oid, Int16(1), typmod)


def _numeric_typmod(p: Int, s: Int) -> Int32:
    return Int32(((p << 16) | (s & 0x7FF)) + 4)


# -----------------------------------------------------------------------------
# Raise catchers
# -----------------------------------------------------------------------------
def _raised_decimal(b: List[UInt8], p: Int, s: Int) -> String:
    try:
        _ = decode_numeric_decimal(Span[UInt8](b), p, s)
    except e:
        return String(e)
    return String("")


def _raised_double(b: List[UInt8]) -> String:
    try:
        _ = decode_numeric_double(Span[UInt8](b))
    except e:
        return String(e)
    return String("")


def _raised_date(b: List[UInt8]) -> String:
    try:
        _ = decode_date_copy(Span[UInt8](b))
    except e:
        return String(e)
    return String("")


def _raised_time(b: List[UInt8]) -> String:
    try:
        _ = decode_time_copy(Span[UInt8](b))
    except e:
        return String(e)
    return String("")


def _raised_ts(b: List[UInt8], what: String) -> String:
    try:
        _ = decode_timestamp_copy(Span[UInt8](b), what)
    except e:
        return String(e)
    return String("")


def _raised_columns(cols: List[ColumnDesc], site: PgSite) -> String:
    try:
        _ = pg_copy_columns(cols, site)
    except e:
        return String(e)
    return String("")


# =============================================================================
# 1. The type table
# =============================================================================
def test_every_mapped_oid_reads_as_its_type() raises:
    var cols = List[ColumnDesc]()
    var oids: List[UInt32] = [
        16, 21, 23, 20, 700, 701, 25, 1043, 1042, 19, 17, 1082, 1083, 1114, 1184
    ]
    var kinds: List[UInt8] = [
        PG_COL_BOOLEAN,
        PG_COL_SMALLINT,
        PG_COL_INTEGER,
        PG_COL_BIGINT,
        PG_COL_FLOAT,
        PG_COL_DOUBLE,
        PG_COL_VARCHAR,
        PG_COL_VARCHAR,
        PG_COL_VARCHAR,
        PG_COL_VARCHAR,
        PG_COL_BLOB,
        PG_COL_DATE,
        PG_COL_TIME,
        PG_COL_TIMESTAMP,
        PG_COL_TIMESTAMPTZ,
    ]
    for i in range(len(oids)):
        cols.append(_col("c" + String(i), oids[i]))
    var mapped = pg_copy_columns(cols, _site())
    assert_equal(len(mapped), len(oids))
    for i in range(len(oids)):
        assert_equal(mapped[i].kind, kinds[i], "oid " + String(Int(oids[i])))
        assert_equal(mapped[i].oid, oids[i])
        assert_equal(mapped[i].name, "c" + String(i))
    print("  ok: every mapped OID reads as its type")


def test_numeric_precision_picks_decimal_or_double() raises:
    var cols = List[ColumnDesc]()
    cols.append(_col("p38", 1700, _numeric_typmod(38, 2)))
    cols.append(_col("p1", 1700, _numeric_typmod(1, 0)))
    cols.append(_col("bare", 1700, -1))
    cols.append(_col("p39", 1700, _numeric_typmod(39, 0)))
    cols.append(_col("negscale", 1700, _numeric_typmod(5, -2)))
    cols.append(_col("scale_over", 1700, _numeric_typmod(2, 3)))
    var m = pg_copy_columns(cols, _site())
    assert_equal(m[0].kind, PG_COL_DECIMAL)
    assert_equal(m[0].precision, 38)
    assert_equal(m[0].scale, 2)
    assert_equal(m[1].kind, PG_COL_DECIMAL)
    assert_equal(m[1].precision, 1)
    assert_equal(m[1].scale, 0)
    for i in range(2, 6):
        assert_equal(m[i].kind, PG_COL_DOUBLE, m[i].name)
    print("  ok: numeric reads as DECIMAL to p 38, else DOUBLE")


# =============================================================================
# 2. Unmapped OIDs
# =============================================================================
def test_unmapped_oid_is_refused_by_name() raises:
    var one = List[ColumnDesc]()
    one.append(_col("location", 600))
    assert_equal(
        _raised_columns(one, _site()),
        "DATABASE_TYPE_UNSUPPORTED: copy postgres://db.example.com:5432/crm"
        + " column=location: Postgres type 'point', which komira does not"
        + " read",
    )
    var later = List[ColumnDesc]()
    later.append(_col("id", 23))
    later.append(_col("mood", 16385))
    assert_equal(
        _raised_columns(later, _site()),
        "DATABASE_TYPE_UNSUPPORTED: copy postgres://db.example.com:5432/crm"
        + " column=mood: Postgres type oid 16385, which komira does not read",
    )
    var req = List[ColumnDesc]()
    req.append(_col("doc", 3802))
    assert_equal(
        _raised_columns(
            req,
            PgSite.of(
                String("192.0.2.10"), UInt16(6432), String("crm"), PgTlsMode.require()
            ),
        ),
        "DATABASE_TYPE_UNSUPPORTED: copy postgres://192.0.2.10:6432/crm"
        + " column=doc tls=require: Postgres type 'jsonb', which komira does"
        + " not read",
    )
    assert_equal(pg_type_name(2950), "'uuid'")
    assert_equal(pg_type_name(1009), "'text[]'")
    assert_equal(pg_type_name(3912), "'daterange'")
    assert_equal(pg_type_name(99999), "oid 99999")
    print("  ok: an unmapped OID is refused by name")


# =============================================================================
# 3. Integers
# =============================================================================
def test_integer_limits_and_lengths() raises:
    assert_equal(decode_int2_copy(Span[UInt8](_i16(-32768))), Int16.MIN)
    assert_equal(decode_int2_copy(Span[UInt8](_i16(32767))), Int16.MAX)
    assert_equal(decode_int4_copy(Span[UInt8](_i32(Int32.MIN))), Int32.MIN)
    assert_equal(decode_int4_copy(Span[UInt8](_i32(Int32.MAX))), Int32.MAX)
    assert_equal(decode_int8_copy(Span[UInt8](_i64(Int64.MIN))), Int64.MIN)
    assert_equal(decode_int8_copy(Span[UInt8](_i64(Int64.MAX))), Int64.MAX)
    var raised = String("")
    try:
        _ = decode_int4_copy(Span[UInt8](_i16(7)))
    except e:
        raised = String(e)
    assert_equal(raised, "STORAGE_MALFORMED: an integer field holds 2 bytes, not 4")
    raised = String("")
    try:
        _ = decode_int2_copy(Span[UInt8](_i32(7)))
    except e:
        raised = String(e)
    assert_equal(
        raised, "STORAGE_MALFORMED: a smallint field holds 4 bytes, not 2"
    )
    raised = String("")
    try:
        _ = decode_int8_copy(Span[UInt8](_i32(7)))
    except e:
        raised = String(e)
    assert_equal(raised, "STORAGE_MALFORMED: a bigint field holds 4 bytes, not 8")
    print("  ok: integer limits, and wrong lengths refused")


# =============================================================================
# 4. Booleans and floats
# =============================================================================
def test_booleans_and_float_bits() raises:
    var f: List[UInt8] = [0]
    var t: List[UInt8] = [1]
    var other: List[UInt8] = [2]
    assert_false(decode_bool_copy(Span[UInt8](f)))
    assert_true(decode_bool_copy(Span[UInt8](t)))
    assert_true(decode_bool_copy(Span[UInt8](other)))
    var raised = String("")
    try:
        _ = decode_bool_copy(Span[UInt8](_i16(1)))
    except e:
        raised = String(e)
    assert_equal(raised, "STORAGE_MALFORMED: a boolean field holds 2 bytes, not 1")

    assert_true(isnan(decode_float4_copy(Span[UInt8](_i32(0x7FC00000)))))
    var pinf = decode_float4_copy(Span[UInt8](_i32(0x7F800000)))
    assert_true(isinf(pinf) and pinf > 0)
    var ninf = decode_float4_copy(Span[UInt8](_i32(Int32(-8388608))))  # 0xFF800000
    assert_true(isinf(ninf) and ninf < 0)
    assert_equal(decode_float4_copy(Span[UInt8](_i32(0x3F800000))), Float32(1.0))
    assert_true(
        isnan(decode_float8_copy(Span[UInt8](_i64(0x7FF8000000000000))))
    )
    var dinf = decode_float8_copy(Span[UInt8](_i64(0x7FF0000000000000)))
    assert_true(isinf(dinf) and dinf > 0)
    assert_equal(
        decode_float8_copy(Span[UInt8](_i64(0x3FF8000000000000))), Float64(1.5)
    )
    raised = String("")
    try:
        _ = decode_float8_copy(Span[UInt8](_i32(0)))
    except e:
        raised = String(e)
    assert_equal(
        raised,
        "STORAGE_MALFORMED: a double precision field holds 4 bytes, not 8",
    )
    raised = String("")
    try:
        _ = decode_float4_copy(Span[UInt8](_i64(0)))
    except e:
        raised = String(e)
    assert_equal(raised, "STORAGE_MALFORMED: a real field holds 8 bytes, not 4")
    print("  ok: booleans, and float NaN and infinities from their bits")


# =============================================================================
# 5. numeric as DECIMAL
# =============================================================================
def test_numeric_decimal_38_digits_fit_and_39_do_not() raises:
    # 10^38 - 1: "99" then nine groups of "9999", weight 9.
    var n38 = _numeric(POS, 9, 0, _nines(9, 99))
    var max38 = I128(0)
    for _ in range(38):
        max38 = max38 * 10 + 9
    assert_equal(decode_numeric_decimal(Span[UInt8](n38), 38, 0), max38)
    var neg38 = _numeric(NEG, 9, 0, _nines(9, 99))
    assert_equal(decode_numeric_decimal(Span[UInt8](neg38), 38, 0), -max38)
    # 10^39 - 1: "999" then nine groups of "9999".
    var n39 = _numeric(POS, 9, 0, _nines(9, 999))
    assert_equal(
        _raised_decimal(n39, 38, 0),
        "DATABASE_VALUE_UNREPRESENTABLE: a value with more than 38 digits in"
        + " a numeric column read as DECIMAL(38, 0)",
    )
    print("  ok: 38 digits fit DECIMAL(38, 0), 39 are refused")


def test_numeric_decimal_scale_and_sign() raises:
    # -12345.67 as numeric(10, 2): digits 1, 2345, 6700, weight 1.
    var v = _numeric(NEG, 1, 2, [1, 2345, 6700])
    assert_equal(decode_numeric_decimal(Span[UInt8](v), 10, 2), I128(-1234567))
    # 0.5 as numeric(3, 1): one digit 5000 at weight -1.
    var half = _numeric(POS, -1, 1, [5000])
    assert_equal(decode_numeric_decimal(Span[UInt8](half), 3, 1), I128(5))
    # Zero has no digits; a zero digit in the middle adds nothing.
    var zero = _numeric(POS, 0, 0, List[Int]())
    assert_equal(decode_numeric_decimal(Span[UInt8](zero), 5, 2), I128(0))
    var gap = _numeric(POS, 2, 0, [1, 0, 7])
    assert_equal(decode_numeric_decimal(Span[UInt8](gap), 12, 0), I128(100000007))
    # 1.234 has three digits after the point; the column keeps two.
    var over = _numeric(POS, 0, 3, [1, 2340])
    assert_equal(
        _raised_decimal(over, 10, 2),
        "DATABASE_VALUE_UNREPRESENTABLE: a value with more than 2 digits after"
        + " the point in a numeric column read as DECIMAL(10, 2)",
    )
    # 0.00001: its digit lies wholly past the scale.
    var tiny = _numeric(POS, -2, 5, [1000])
    assert_equal(
        _raised_decimal(tiny, 10, 2),
        "DATABASE_VALUE_UNREPRESENTABLE: a value with more than 2 digits after"
        + " the point in a numeric column read as DECIMAL(10, 2)",
    )
    print("  ok: DECIMAL scale and sign, and a fraction past the scale")


def test_numeric_nan_and_infinities_refused_as_decimal() raises:
    var specials: List[Int] = [NAN, PINF, NINF]
    var names: List[String] = ["NaN", "Infinity", "-Infinity"]
    for i in range(3):
        assert_equal(
            _raised_decimal(_numeric(specials[i], 0, 0, List[Int]()), 38, 4),
            "DATABASE_VALUE_UNREPRESENTABLE: "
            + names[i]
            + " in a numeric column read as DECIMAL(38, 4)",
        )
    print("  ok: NaN, Infinity and -Infinity refused as DECIMAL")


# =============================================================================
# 6. numeric as DOUBLE
# =============================================================================
def test_numeric_double_values() raises:
    # 123456789012345678901234567890123456789: 39 digits.
    var big = _numeric(
        POS, 9, 0, [123, 4567, 8901, 2345, 6789, 123, 4567, 8901, 2345, 6789]
    )
    assert_equal(
        decode_numeric_double(Span[UInt8](big)),
        Float64(123456789012345678901234567890123456789.0),
    )
    var v = _numeric(NEG, 1, 2, [1, 2345, 6700])
    assert_equal(decode_numeric_double(Span[UInt8](v)), Float64(-12345.67))
    # 1 + 1e-20: the digits past the 19th are dropped.
    var past = _numeric(POS, 0, 20, [1, 0, 0, 0, 0, 1])
    assert_equal(decode_numeric_double(Span[UInt8](past)), Float64(1.0))
    # -0.0001234567890123456789: 19 significant digits, negative.
    var neg_long = _numeric(NEG, -1, 22, [1, 2345, 6789, 123, 4567, 8900])
    assert_equal(
        decode_numeric_double(Span[UInt8](neg_long)),
        Float64(-0.0001234567890123456789),
    )
    var lead = _numeric(POS, 1, 0, [0, 5, 0])
    assert_equal(decode_numeric_double(Span[UInt8](lead)), Float64(5.0))
    var zero = _numeric(POS, 0, 0, List[Int]())
    assert_equal(decode_numeric_double(Span[UInt8](zero)), Float64(0.0))
    var tiny = _numeric(POS, -100, 400, [1])
    assert_equal(decode_numeric_double(Span[UInt8](tiny)), Float64(0.0))
    assert_true(isnan(decode_numeric_double(Span[UInt8](_numeric(NAN, 0, 0, List[Int]())))))
    var pinf = decode_numeric_double(Span[UInt8](_numeric(PINF, 0, 0, List[Int]())))
    assert_true(isinf(pinf) and pinf > 0)
    var ninf = decode_numeric_double(Span[UInt8](_numeric(NINF, 0, 0, List[Int]())))
    assert_true(isinf(ninf) and ninf < 0)
    assert_equal(
        _raised_double(_numeric(POS, 100, 0, [1])),
        "DATABASE_VALUE_UNREPRESENTABLE: a value outside the DOUBLE range in a"
        + " numeric column read as DOUBLE",
    )
    # 9e308: its leading digit is at 10^308, past the largest double.
    assert_equal(
        _raised_double(_numeric(POS, 77, 0, [9])),
        "DATABASE_VALUE_UNREPRESENTABLE: a value outside the DOUBLE range in a"
        + " numeric column read as DOUBLE",
    )
    # 1e308 is a double, and so is the largest one; 1.7976931348623158e308
    # rounds down to it; 1.797693134862315810e308 is past it.
    assert_equal(
        decode_numeric_double(Span[UInt8](_numeric(POS, 77, 0, [1]))),
        Float64(1e308),
    )
    var dbl_max = _numeric(POS, 77, 0, [1, 7976, 9313, 4862, 3157])
    assert_equal(
        decode_numeric_double(Span[UInt8](dbl_max)), Float64(1.7976931348623157e308)
    )
    var rounds_down = _numeric(POS, 77, 0, [1, 7976, 9313, 4862, 3158])
    assert_equal(
        decode_numeric_double(Span[UInt8](rounds_down)),
        Float64(1.7976931348623157e308),
    )
    # 1.797693134862315807e308, the last 19 digits that still round down.
    var last_down = _numeric(POS, 77, 0, [1, 7976, 9313, 4862, 3158, 700])
    assert_equal(
        decode_numeric_double(Span[UInt8](last_down)),
        Float64(1.7976931348623157e308),
    )
    assert_equal(
        _raised_double(_numeric(POS, 77, 0, [1, 7976, 9313, 4862, 3158, 1000])),
        "DATABASE_VALUE_UNREPRESENTABLE: a value outside the DOUBLE range in a"
        + " numeric column read as DOUBLE",
    )
    print("  ok: numeric as DOUBLE, its specials and its range")


# =============================================================================
# 7. Malformed numeric fields
# =============================================================================
def test_numeric_malformed_fields() raises:
    var short: List[UInt8] = [0, 0, 0, 0, 0, 0]
    assert_equal(
        _raised_decimal(short, 10, 0),
        "STORAGE_MALFORMED: a numeric field holds 6 bytes, under its 8-byte"
        + " header",
    )
    var count = _numeric(POS, 0, 0, [1])
    count[1] = 2  # declares two digits in one digit's bytes
    assert_equal(
        _raised_decimal(count, 10, 0),
        "STORAGE_MALFORMED: a numeric field declares 2 digits in 10 bytes",
    )
    assert_equal(
        _raised_double(_numeric(0x1234, 0, 0, List[Int]())),
        "STORAGE_MALFORMED: a numeric field has sign word 0x1234",
    )
    assert_equal(
        _raised_decimal(_numeric(POS, 0, 0, [10000]), 10, 0),
        "STORAGE_MALFORMED: a numeric digit is 10000, outside 0..9999",
    )
    print("  ok: malformed numeric fields refused")


# =============================================================================
# 8. date
# =============================================================================
def test_date_infinities_and_duckdb_range() raises:
    assert_equal(decode_date_copy(Span[UInt8](_i32(0))), Int32(10957))
    assert_equal(decode_date_copy(Span[UInt8](_i32(-10957))), Int32(0))
    assert_equal(
        _raised_date(_i32(Int32.MAX)),
        "DATABASE_VALUE_UNREPRESENTABLE: infinity in a date column",
    )
    assert_equal(
        _raised_date(_i32(Int32.MIN)),
        "DATABASE_VALUE_UNREPRESENTABLE: -infinity in a date column",
    )
    # The last day of DuckDB's DATE range is day 2^31 - 2 from 1970.
    assert_equal(
        decode_date_copy(Span[UInt8](_i32(2147472689))), Int32(2147483646)
    )
    assert_equal(
        _raised_date(_i32(2147472690)),
        "DATABASE_VALUE_UNREPRESENTABLE: a date outside DuckDB's DATE range",
    )
    assert_equal(
        _raised_date(_i16(1)),
        "STORAGE_MALFORMED: a date field holds 2 bytes, not 4",
    )
    print("  ok: date infinities refused, DuckDB's last day read")


# =============================================================================
# 9. time
# =============================================================================
def test_time_range() raises:
    assert_equal(decode_time_copy(Span[UInt8](_i64(0))), Int64(0))
    assert_equal(
        decode_time_copy(Span[UInt8](_i64(86400000000))), Int64(86400000000)
    )
    for bad in [Int64(-1), Int64(86400000001)]:
        assert_equal(
            _raised_time(_i64(bad)),
            "DATABASE_VALUE_UNREPRESENTABLE: a time outside 00:00:00 to"
            + " 24:00:00",
        )
    print("  ok: time from 00:00:00 to 24:00:00")


# =============================================================================
# 10. timestamp and timestamptz
# =============================================================================
def test_timestamp_infinities_and_duckdb_range() raises:
    assert_equal(
        decode_timestamp_copy(Span[UInt8](_i64(0)), "timestamp"),
        Int64(946684800000000),
    )
    assert_equal(
        _raised_ts(_i64(Int64.MAX), "timestamp"),
        "DATABASE_VALUE_UNREPRESENTABLE: infinity in a timestamp column",
    )
    assert_equal(
        _raised_ts(_i64(Int64.MIN), "timestamptz"),
        "DATABASE_VALUE_UNREPRESENTABLE: -infinity in a timestamptz column",
    )
    # The last microsecond of DuckDB's TIMESTAMP range is 2^63 - 2 from 1970.
    var last = Int64(9223372036854775806) - Int64(946684800000000)
    assert_equal(
        decode_timestamp_copy(Span[UInt8](_i64(last)), "timestamptz"),
        Int64(9223372036854775806),
    )
    assert_equal(
        _raised_ts(_i64(last + 1), "timestamp"),
        "DATABASE_VALUE_UNREPRESENTABLE: a timestamp outside DuckDB's"
        + " TIMESTAMP range",
    )
    # The earliest finite Postgres value is inside DuckDB's range.
    assert_equal(
        decode_timestamp_copy(Span[UInt8](_i64(Int64.MIN + 1)), "timestamp"),
        Int64.MIN + 1 + Int64(946684800000000),
    )
    assert_equal(
        _raised_ts(_i32(0), "timestamptz"),
        "STORAGE_MALFORMED: a timestamptz field holds 4 bytes, not 8",
    )
    print("  ok: timestamp infinities refused, DuckDB's last microsecond read")


def main() raises:
    print("== db_postgres.wire COPY column types and decoders ==")
    test_every_mapped_oid_reads_as_its_type()
    test_numeric_precision_picks_decimal_or_double()
    test_unmapped_oid_is_refused_by_name()
    test_integer_limits_and_lengths()
    test_booleans_and_float_bits()
    test_numeric_decimal_38_digits_fit_and_39_do_not()
    test_numeric_decimal_scale_and_sign()
    test_numeric_nan_and_infinities_refused_as_decimal()
    test_numeric_double_values()
    test_numeric_malformed_fields()
    test_date_infinities_and_duckdb_range()
    test_time_range()
    test_timestamp_infinities_and_duckdb_range()
    print("== PASSED ==")
