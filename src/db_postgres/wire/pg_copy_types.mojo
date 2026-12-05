# =============================================================================
# db_postgres/wire/pg_copy_types.mojo — the COPY reader's column types and
# its binary decoders
# =============================================================================
#
# A binary COPY carries no type information: the reader learns each column's
# type OID and type modifier from a RowDescription first, and maps each to a
# komira type by the table of docs/design/database_source.md ("Column types",
# Postgres):
#
#   boolean (16)                          BOOLEAN
#   smallint (21), integer (23),          SMALLINT, INTEGER, BIGINT
#     bigint (20)
#   real (700), double precision (701)    FLOAT, DOUBLE
#   numeric(p, s) (1700), p <= 38         DECIMAL(p, s)
#   numeric with no precision, p > 38     DOUBLE
#   text (25), varchar (1043),            VARCHAR
#     bpchar (1042), name (19)
#   bytea (17)                            BLOB
#   date (1082)                           DATE
#   time (1083)                           TIME
#   timestamp (1114)                      TIMESTAMP
#   timestamptz (1184)                    TIMESTAMP WITH TIME ZONE
#
# Every other OID is refused by name (`DATABASE_TYPE_UNSUPPORTED`) before the
# COPY is sent.
#
# Each decoder reads one field's bytes in the type's `*send` layout. A field
# whose length is not its type's raises `STORAGE_MALFORMED`; a value the
# mapped type cannot hold raises `DATABASE_VALUE_UNREPRESENTABLE`: an
# infinite date or timestamp, a NaN or infinite numeric read as DECIMAL, a
# numeric with more digits than its DECIMAL holds, a date or timestamp
# outside DuckDB's range. A decoder's error text is `<CODE>: <reason>`; the
# COPY frame adds the operation, location and column.
# =============================================================================

from std.math import inf, nan
from std.memory import bitcast

from db_postgres.wire.pg_binary import read_i64_be
from db_postgres.wire.pg_config import (
    PgSite,
    DATABASE_TYPE_UNSUPPORTED,
    DATABASE_VALUE_UNREPRESENTABLE,
    STORAGE_MALFORMED,
)
from db_postgres.wire.pgwire import ColumnDesc, read_i16_be, read_i32_be

comptime I128 = Scalar[DType.int128]

# Postgres type OIDs the COPY reader decodes.
comptime OID_BOOLEAN: UInt32 = 16
comptime OID_BYTEA_COPY: UInt32 = 17
comptime OID_NAME: UInt32 = 19
comptime OID_INT8_COPY: UInt32 = 20
comptime OID_INT2: UInt32 = 21
comptime OID_INT4_COPY: UInt32 = 23
comptime OID_TEXT_COPY: UInt32 = 25
comptime OID_FLOAT4: UInt32 = 700
comptime OID_FLOAT8: UInt32 = 701
comptime OID_BPCHAR: UInt32 = 1042
comptime OID_VARCHAR_COPY: UInt32 = 1043
comptime OID_DATE: UInt32 = 1082
comptime OID_TIME: UInt32 = 1083
comptime OID_TIMESTAMP: UInt32 = 1114
comptime OID_TIMESTAMPTZ_COPY: UInt32 = 1184
comptime OID_NUMERIC: UInt32 = 1700

# The komira type a column reads as.
comptime PG_COL_BOOLEAN: UInt8 = 1
comptime PG_COL_SMALLINT: UInt8 = 2
comptime PG_COL_INTEGER: UInt8 = 3
comptime PG_COL_BIGINT: UInt8 = 4
comptime PG_COL_FLOAT: UInt8 = 5
comptime PG_COL_DOUBLE: UInt8 = 6
comptime PG_COL_DECIMAL: UInt8 = 7
comptime PG_COL_VARCHAR: UInt8 = 8
comptime PG_COL_BLOB: UInt8 = 9
comptime PG_COL_DATE: UInt8 = 10
comptime PG_COL_TIME: UInt8 = 11
comptime PG_COL_TIMESTAMP: UInt8 = 12
comptime PG_COL_TIMESTAMPTZ: UInt8 = 13

# The widest DECIMAL komira reads (Arrow's decimal128).
comptime PG_DECIMAL_MAX_PRECISION: Int = 38

# Days between 1970-01-01 and 2000-01-01, the Postgres epoch.
comptime _PG_EPOCH_DAYS: Int64 = 10957
# Microseconds between the two epochs.
comptime _PG_EPOCH_MICROS: Int64 = 946684800000000
# A TIME is at most 24:00:00, in microseconds.
comptime _MICROS_PER_DAY: Int64 = 86400000000
# DuckDB keeps the largest magnitude of its day and microsecond counts for
# infinity and -infinity, so its finite DATE is a day count within
# +-(2^31 - 2) and its finite TIMESTAMP a microsecond count within
# +-(2^63 - 2) (5881580-07-10 and 294247-01-10 04:00:54.775806 at the top).
comptime _DUCKDB_DATE_MAX_DAYS: Int64 = 2147483646
comptime _DUCKDB_TS_MAX_MICROS: I128 = 9223372036854775806

# The numeric sign words of `numeric_send`.
comptime _NUMERIC_POS: Int = 0x0000
comptime _NUMERIC_NEG: Int = 0x4000
comptime _NUMERIC_NAN: Int = 0xC000
comptime _NUMERIC_PINF: Int = 0xD000
comptime _NUMERIC_NINF: Int = 0xF000


# =============================================================================
# Columns
# =============================================================================
struct PgCopyColumn(Copyable, Movable):
    """One column of a COPY: its name, Postgres type OID, the komira type it
    reads as (`PG_COL_*`) and, for DECIMAL, its precision and scale."""

    var name: String
    var oid: UInt32
    var kind: UInt8
    var precision: Int
    var scale: Int

    def __init__(
        out self,
        var name: String,
        oid: UInt32,
        kind: UInt8,
        precision: Int = 0,
        scale: Int = 0,
    ):
        self.name = name^
        self.oid = oid
        self.kind = kind
        self.precision = precision
        self.scale = scale


def _kind_of_oid(oid: UInt32) -> UInt8:
    """The komira type of every mapped OID but numeric; 0 for an unmapped
    one."""
    if oid == OID_BOOLEAN:
        return PG_COL_BOOLEAN
    if oid == OID_INT2:
        return PG_COL_SMALLINT
    if oid == OID_INT4_COPY:
        return PG_COL_INTEGER
    if oid == OID_INT8_COPY:
        return PG_COL_BIGINT
    if oid == OID_FLOAT4:
        return PG_COL_FLOAT
    if oid == OID_FLOAT8:
        return PG_COL_DOUBLE
    if (
        oid == OID_TEXT_COPY
        or oid == OID_VARCHAR_COPY
        or oid == OID_BPCHAR
        or oid == OID_NAME
    ):
        return PG_COL_VARCHAR
    if oid == OID_BYTEA_COPY:
        return PG_COL_BLOB
    if oid == OID_DATE:
        return PG_COL_DATE
    if oid == OID_TIME:
        return PG_COL_TIME
    if oid == OID_TIMESTAMP:
        return PG_COL_TIMESTAMP
    if oid == OID_TIMESTAMPTZ_COPY:
        return PG_COL_TIMESTAMPTZ
    return 0


def pg_type_name(oid: UInt32) -> String:
    """How a refusal names a Postgres type: `'<name>'` for the built-in types
    the design refuses, `oid <n>` for any other (an enum, a composite, a
    range, an extension's type: its OID differs per database)."""
    var oids: List[Int] = [
        18, 26, 114, 142, 600, 650, 774, 790, 829, 869, 1000, 1005, 1007,
        1009, 1015, 1016, 1021, 1022, 1186, 1266, 1560, 1562, 2950, 3614,
        3615, 3802, 3904, 3926, 3906, 3908, 3910, 3912,
    ]
    var names: List[String] = [
        "char", "oid", "json", "xml", "point", "cidr", "macaddr8", "money",
        "macaddr", "inet", "boolean[]", "smallint[]", "integer[]", "text[]",
        "varchar[]", "bigint[]", "real[]", "double precision[]", "interval",
        "timetz", "bit", "varbit", "uuid", "tsvector", "tsquery", "jsonb",
        "int4range", "int8range", "numrange", "tsrange", "tstzrange",
        "daterange",
    ]
    for i in range(len(oids)):
        if oids[i] == Int(oid):
            return "'" + names[i] + "'"
    return "oid " + String(Int(oid))


def pg_copy_columns(
    cols: List[ColumnDesc], site: PgSite
) raises -> List[PgCopyColumn]:
    """Map every column of a RowDescription to the type it reads as. The
    first column whose OID has no mapping is refused by name
    (`DATABASE_TYPE_UNSUPPORTED`), so no row is decoded for a COPY whose
    every column cannot be read.

    numeric: the type modifier is `((p << 16) | s) + 4`, or -1 when the
    column has no precision. `numeric(p, s)` with p <= 38 and 0 <= s <= p
    reads as DECIMAL(p, s); with no precision, p > 38, or a negative scale
    (Postgres 15 and later allow one), as DOUBLE."""
    var out = List[PgCopyColumn]()
    for ci in range(len(cols)):
        ref c = cols[ci]
        if c.type_oid == OID_NUMERIC:
            var m = Int(c.type_modifier) - 4
            var p = (m >> 16) & 0xFFFF
            var s = m & 0x7FF
            var negative_scale = (m & 0x400) != 0
            if (
                m >= 0
                and p <= PG_DECIMAL_MAX_PRECISION
                and s <= p
                and not negative_scale
            ):
                out.append(
                    PgCopyColumn(c.name, c.type_oid, PG_COL_DECIMAL, p, s)
                )
            else:
                out.append(PgCopyColumn(c.name, c.type_oid, PG_COL_DOUBLE))
            continue
        var kind = _kind_of_oid(c.type_oid)
        if kind == 0:
            raise Error(
                site.message(
                    DATABASE_TYPE_UNSUPPORTED,
                    "copy",
                    "column=" + c.name,
                    "Postgres type "
                    + pg_type_name(c.type_oid)
                    + ", which komira does not read",
                )
            )
        out.append(PgCopyColumn(c.name, c.type_oid, kind))
    return out^


# =============================================================================
# Decoders
# =============================================================================
def _exact(b: Span[UInt8, _], n: Int, what: String) raises:
    if len(b) != n:
        raise Error(
            String(STORAGE_MALFORMED)
            + ": "
            + what
            + " field holds "
            + String(len(b))
            + " bytes, not "
            + String(n)
        )


def _unrepresentable(reason: String) -> Error:
    return Error(String(DATABASE_VALUE_UNREPRESENTABLE) + ": " + reason)


def decode_bool_copy(b: Span[UInt8, _]) raises -> Bool:
    """boolsend: one byte, 0 for false; boolrecv reads any other as true."""
    _exact(b, 1, "a boolean")
    return b[0] != 0


def decode_int2_copy(b: Span[UInt8, _]) raises -> Int16:
    _exact(b, 2, "a smallint")
    return read_i16_be(b, 0)


def decode_int4_copy(b: Span[UInt8, _]) raises -> Int32:
    _exact(b, 4, "an integer")
    return read_i32_be(b, 0)


def decode_int8_copy(b: Span[UInt8, _]) raises -> Int64:
    _exact(b, 8, "a bigint")
    return read_i64_be(b, 0)


def decode_float4_copy(b: Span[UInt8, _]) raises -> Float32:
    """float4send: the IEEE 754 bits, big-endian. NaN and the infinities are
    values of FLOAT."""
    _exact(b, 4, "a real")
    return bitcast[DType.float32](UInt32(read_i32_be(b, 0)))


def decode_float8_copy(b: Span[UInt8, _]) raises -> Float64:
    _exact(b, 8, "a double precision")
    return bitcast[DType.float64](UInt64(read_i64_be(b, 0)))


def decode_date_copy(b: Span[UInt8, _]) raises -> Int32:
    """date_send: days from 2000-01-01, with the Int32 extremes for infinity
    and -infinity. Returns days from 1970-01-01."""
    _exact(b, 4, "a date")
    var pg = read_i32_be(b, 0)
    if pg == Int32.MAX:
        raise _unrepresentable("infinity in a date column")
    if pg == Int32.MIN:
        raise _unrepresentable("-infinity in a date column")
    var days = Int64(pg) + _PG_EPOCH_DAYS
    if days > _DUCKDB_DATE_MAX_DAYS or days < -_DUCKDB_DATE_MAX_DAYS:
        raise _unrepresentable("a date outside DuckDB's DATE range")
    return Int32(days)


def decode_time_copy(b: Span[UInt8, _]) raises -> Int64:
    """time_send: microseconds from midnight, 0 to 24:00:00."""
    _exact(b, 8, "a time")
    var micros = read_i64_be(b, 0)
    if micros < 0 or micros > _MICROS_PER_DAY:
        raise _unrepresentable("a time outside 00:00:00 to 24:00:00")
    return micros


def decode_timestamp_copy(b: Span[UInt8, _], what: String) raises -> Int64:
    """timestamp_send and timestamptz_send: microseconds from 2000-01-01
    (UTC for timestamptz), with the Int64 extremes for infinity and
    -infinity. Returns microseconds from 1970-01-01. `what` names the column
    type in a refusal: `timestamp` or `timestamptz`."""
    _exact(b, 8, "a " + what)
    var pg = read_i64_be(b, 0)
    if pg == Int64.MAX:
        raise _unrepresentable("infinity in a " + what + " column")
    if pg == Int64.MIN:
        raise _unrepresentable("-infinity in a " + what + " column")
    var micros = pg.cast[DType.int128]() + _PG_EPOCH_MICROS.cast[
        DType.int128
    ]()
    if micros > _DUCKDB_TS_MAX_MICROS or micros < -_DUCKDB_TS_MAX_MICROS:
        raise _unrepresentable(
            "a " + what + " outside DuckDB's TIMESTAMP range"
        )
    return micros.cast[DType.int64]()


struct _Numeric(Movable):
    """A numeric_send value: sign word, weight (the base-10000 exponent of
    the first digit) and base-10000 digits."""

    var sign: Int
    var weight: Int
    var digits: List[Int]

    def __init__(out self, sign: Int, weight: Int, var digits: List[Int]):
        self.sign = sign
        self.weight = weight
        self.digits = digits^


def _read_numeric(b: Span[UInt8, _]) raises -> _Numeric:
    """numeric_send: Int16 digit count, Int16 weight, UInt16 sign, Int16
    display scale, then the digits, each an Int16 in 0..9999."""
    if len(b) < 8:
        raise Error(
            String(STORAGE_MALFORMED)
            + ": a numeric field holds "
            + String(len(b))
            + " bytes, under its 8-byte header"
        )
    var ndigits = Int(read_i16_be(b, 0))
    if ndigits < 0 or len(b) != 8 + 2 * ndigits:
        raise Error(
            String(STORAGE_MALFORMED)
            + ": a numeric field declares "
            + String(ndigits)
            + " digits in "
            + String(len(b))
            + " bytes"
        )
    var sign = Int(UInt16(read_i16_be(b, 4)))
    if (
        sign != _NUMERIC_POS
        and sign != _NUMERIC_NEG
        and sign != _NUMERIC_NAN
        and sign != _NUMERIC_PINF
        and sign != _NUMERIC_NINF
    ):
        raise Error(
            String(STORAGE_MALFORMED)
            + ": a numeric field has sign word "
            + hex(sign)
        )
    var digits = List[Int]()
    for i in range(ndigits):
        var d = Int(read_i16_be(b, 8 + 2 * i))
        if d < 0 or d > 9999:
            raise Error(
                String(STORAGE_MALFORMED)
                + ": a numeric digit is "
                + String(d)
                + ", outside 0..9999"
            )
        digits.append(d)
    return _Numeric(sign, Int(read_i16_be(b, 2)), digits^)


def _decimal_digits(d: Int) -> Int:
    """How many decimal digits a base-10000 digit 1..9999 has."""
    if d >= 1000:
        return 4
    if d >= 100:
        return 3
    if d >= 10:
        return 2
    return 1


def _special_name(sign: Int) -> String:
    if sign == _NUMERIC_NAN:
        return String("NaN")
    if sign == _NUMERIC_PINF:
        return String("Infinity")
    return String("-Infinity")


def decode_numeric_decimal(
    b: Span[UInt8, _], precision: Int, scale: Int
) raises -> I128:
    """A numeric read as DECIMAL(precision, scale): the unscaled value, the
    number times 10^scale. NaN and the infinities are refused, and so is a
    value with more than `precision` digits or more than `scale` digits
    after the point."""
    var n = _read_numeric(b)
    var col = (
        "a numeric column read as DECIMAL("
        + String(precision)
        + ", "
        + String(scale)
        + ")"
    )
    if n.sign != _NUMERIC_POS and n.sign != _NUMERIC_NEG:
        raise _unrepresentable(_special_name(n.sign) + " in " + col)
    # Each digit's term is checked to stay under 10^precision, so the sum,
    # the number itself, is too: it never reaches 10^38.
    var acc = I128(0)
    for i in range(len(n.digits)):
        var d = n.digits[i]
        if d == 0:
            continue
        # The power of ten the digit's last decimal place lands on, in the
        # unscaled value.
        var e = 4 * (n.weight - i) + scale
        if e < 0:
            var div = 1
            for _ in range(min(-e, 4)):
                div *= 10
            if -e > 3 or d % div != 0:
                raise _unrepresentable(
                    "a value with more than "
                    + String(scale)
                    + " digits after the point in "
                    + col
                )
            acc += I128(d // div)
        elif e + _decimal_digits(d) > precision:
            raise _unrepresentable(
                "a value with more than "
                + String(precision)
                + " digits in "
                + col
            )
        else:
            var term = I128(d)
            for _ in range(e):
                term *= 10
            acc += term
    if n.sign == _NUMERIC_NEG:
        return -acc
    return acc


def decode_numeric_double(b: Span[UInt8, _]) raises -> Float64:
    """A numeric read as DOUBLE: the nearest double. NaN and the infinities
    are the float values; a value whose magnitude is past the double range
    is refused, one below its smallest subnormal reads as 0.0."""
    var n = _read_numeric(b)
    if n.sign == _NUMERIC_NAN:
        return nan[DType.float64]()
    if n.sign == _NUMERIC_PINF:
        return inf[DType.float64]()
    if n.sign == _NUMERIC_NINF:
        return -inf[DType.float64]()
    # Drop zero digits at either end: they carry no value.
    var first = 0
    while first < len(n.digits) and n.digits[first] == 0:
        first += 1
    var last = len(n.digits)
    while last > first and n.digits[last - 1] == 0:
        last -= 1
    if first == last:
        return 0.0
    # The decimal exponent of the leading digit.
    var top = 4 * (n.weight - first) + _decimal_digits(n.digits[first]) - 1
    if top > 308:
        raise _out_of_double()
    if top < -330:
        return 0.0
    # The significant digits, then the power of ten of the last of them.
    var mant = String(n.digits[first])
    for i in range(first + 1, last):
        var d = String(n.digits[i])
        for _ in range(4 - len(d.as_bytes())):
            mant += "0"
        mant += d
    var exp = 4 * (n.weight - last + 1)
    var mb = mant.as_bytes()
    # A leading digit at 10^308 is past the largest double,
    # 1.7976931348623157e308, when its first 17 digits are.
    if top == 308 and _digits_above(mb, "17976931348623157"):
        raise _out_of_double()
    # atof refuses a long digit string, so the digits are read in two parts
    # of at most 17: the first 17, and the next 17 after them, at their
    # place. Each part is within half a step of its double, and the second
    # is under 1e-16 of the first, so the sum is the nearest double, or its
    # neighbour for a value that close to the middle between two.
    var sign = String("-") if n.sign == _NUMERIC_NEG else String("")
    var end = len(mb)
    while mb[end - 1] == UInt8(ord("0")):
        end -= 1
        exp += 1
    var keep = min(end, _ATOF_DIGITS)
    var v = atof(_digit_text(sign, mb, 0, keep, exp + end - keep))
    var start = keep
    while start < end and mb[start] == UInt8(ord("0")):
        start += 1
    if start < end:
        var more = min(end - start, _ATOF_DIGITS)
        v += atof(
            _digit_text(sign, mb, start, start + more, exp + end - start - more)
        )
    return v


def _digit_text(
    sign: String, digits: Span[UInt8, _], start: Int, stop: Int, exp: Int
) -> String:
    """`<sign><digits[start:stop]>e<exp>`, for atof."""
    var text = sign
    for i in range(start, stop):
        text += chr(Int(digits[i]))
    return text + "e" + String(exp)


comptime _ATOF_DIGITS = 17


def _digits_above(digits: Span[UInt8, _], limit: String) -> Bool:
    """Whether `digits`, read as the leading digits of a number with as many
    digits as `limit` (missing ones are 0), is above `limit`."""
    var lb = limit.as_bytes()
    for i in range(len(lb)):
        var d = digits[i] if i < len(digits) else UInt8(ord("0"))
        if d != lb[i]:
            return d > lb[i]
    return False


def _out_of_double() -> Error:
    return _unrepresentable(
        "a value outside the DOUBLE range in a numeric column read as DOUBLE"
    )
