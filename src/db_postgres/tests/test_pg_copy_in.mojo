"""db_postgres.wire: PgCopyRows, the binary COPY tuples of a table write.

Every encoder is checked byte for byte against the layout of Postgres's
binary COPY format: an Int16 field count per tuple, then per field an Int32
length (-1 for NULL) and that many bytes, big-endian. The expected bytes are
spelled out here from the formats of the types' `send` functions, not read
back from the encoder.

What each test holds:

  1. NULL, boolean, int2, int4 and int8 fields, with their extremes.
  2. float4 and float8 are the IEEE 754 bits, big-endian.
  3. text, jsonb and bytea carry their bytes (multi-byte UTF-8, an empty
     value, a version byte on jsonb).
  4. numeric: zero, a whole number, a negative with a fraction, digit groups
     that need trimming at either end, scale 0 and 38, the Int128 extremes,
     and a scale outside 0 to 38 refused.
  5. date, time, timestamp and timestamptz shift the epoch to 2000-01-01 and
     send the infinite values as Postgres's own.
  6. uuid is its 16 bytes, and a text that is not a 36-character UUID raises.
  7. interval is microseconds, days, months.
  8. A tuple's field count, `rows`, `byte_length` and `take` (which empties
     the buffer and keeps the row count).
  9. pg_refusal_text carries the severity, the SQLSTATE, the constraint and
     the column, and never the message, detail, hint or context.
"""

from std.testing import assert_equal, assert_true

from db_postgres.wire.pg_binary import put_i64_be
from db_postgres.wire.pg_copy_in import PG_COPY_IN_FLUSH_BYTES, PgCopyRows, pg_refusal_text
from db_postgres.wire.pgwire import BackendMessage, MSG_ERROR, put_i16_be, put_i32_be

comptime _I128 = Scalar[DType.int128]


def _be16(v: Int16) -> List[UInt8]:
    var b = List[UInt8]()
    put_i16_be(b, v)
    return b^


def _be32(v: Int32) -> List[UInt8]:
    var b = List[UInt8]()
    put_i32_be(b, v)
    return b^


def _be64(v: Int64) -> List[UInt8]:
    var b = List[UInt8]()
    put_i64_be(b, v)
    return b^


def _cat(a: List[UInt8], b: List[UInt8]) -> List[UInt8]:
    var out = a.copy()
    for x in b:
        out.append(x)
    return out^


def _field(body: List[UInt8]) -> List[UInt8]:
    """A field as the tuple holds it: the Int32 length, then the body."""
    return _cat(_be32(Int32(len(body))), body)


def _expect(mut rows: PgCopyRows, want: List[UInt8], label: String) raises:
    """The tuple `rows` holds (one field, begun with `begin_row(1)`) is the
    field count 1 and then `want`."""
    var got = rows.take()
    assert_equal(len(got), len(want) + 2, label + ": length")
    assert_equal(got[0], 0, label + ": count high byte")
    assert_equal(got[1], 1, label + ": count low byte")
    for i in range(len(want)):
        assert_equal(got[i + 2], want[i], label + ": byte " + String(i))


def _one() -> PgCopyRows:
    var rows = PgCopyRows()
    rows.begin_row(1)
    return rows^


def _numeric_body(
    weight: Int, negative: Bool, dscale: Int, digits: List[Int]
) -> List[UInt8]:
    """The numeric send layout: ndigits, weight, sign, dscale, the digits."""
    var b = List[UInt8]()
    put_i16_be(b, Int16(len(digits)))
    put_i16_be(b, Int16(weight))
    put_i16_be(b, Int16(0x4000) if negative else Int16(0))
    put_i16_be(b, Int16(dscale))
    for d in digits:
        put_i16_be(b, Int16(d))
    return b^


def _check_numeric(
    unscaled: _I128,
    scale: Int,
    weight: Int,
    negative: Bool,
    digits: List[Int],
    label: String,
) raises:
    var rows = _one()
    rows.numeric(unscaled, scale)
    _expect(rows, _field(_numeric_body(weight, negative, scale, digits)), label)


def _raised_numeric(unscaled: _I128, scale: Int) -> String:
    var rows = _one()
    try:
        rows.numeric(unscaled, scale)
    except e:
        return String(e)
    return String("")


def _raised_uuid(text: String) -> String:
    var rows = _one()
    try:
        rows.uuid(text)
    except e:
        return String(e)
    return String("")


# =============================================================================
# 1. NULL, boolean and the integers
# =============================================================================
def test_null_boolean_and_integers() raises:
    var rows = _one()
    rows.null()
    _expect(rows, _be32(-1), "null")

    rows = _one()
    rows.boolean(True)
    _expect(rows, _cat(_be32(1), [1]), "true")
    rows = _one()
    rows.boolean(False)
    _expect(rows, _cat(_be32(1), [0]), "false")

    rows = _one()
    rows.int2(Int16(-2))
    _expect(rows, _cat(_be32(2), [0xFF, 0xFE]), "int2 -2")
    rows = _one()
    rows.int2(Int16.MIN)
    _expect(rows, _cat(_be32(2), [0x80, 0]), "int2 min")

    rows = _one()
    rows.int4(Int32(-3))
    _expect(rows, _cat(_be32(4), _be32(-3)), "int4 -3")
    rows = _one()
    rows.int4(Int32.MAX)
    _expect(
        rows,
        _cat(_be32(4), [0x7F, 0xFF, 0xFF, 0xFF]),
        "int4 max",
    )

    rows = _one()
    rows.int8(Int64.MIN)
    _expect(rows, _cat(_be32(8), [0x80, 0, 0, 0, 0, 0, 0, 0]), "int8 min")
    rows = _one()
    rows.int8(Int64(1))
    _expect(rows, _cat(_be32(8), [0, 0, 0, 0, 0, 0, 0, 1]), "int8 one")
    print("  ok: NULL, boolean, int2, int4 and int8")


# =============================================================================
# 2. Floats
# =============================================================================
def test_floats_are_ieee_bits() raises:
    var rows = _one()
    rows.float4(Float32(1.5))
    _expect(
        rows,
        _cat(_be32(4), [0x3F, 0xC0, 0, 0]),
        "float4 1.5",
    )
    rows = _one()
    rows.float8(Float64(-2.0))
    _expect(
        rows,
        _cat(_be32(8), [0xC0, 0, 0, 0, 0, 0, 0, 0]),
        "float8 -2",
    )
    rows = _one()
    rows.float8(Float64(1.0))
    _expect(
        rows,
        _cat(_be32(8), [0x3F, 0xF0, 0, 0, 0, 0, 0, 0]),
        "float8 1",
    )
    print("  ok: float4 and float8")


# =============================================================================
# 3. text, jsonb and bytea
# =============================================================================
def test_text_jsonb_and_bytea() raises:
    var rows = _one()
    rows.text(String("h\u00e9llo"))
    _expect(
        rows,
        _field([0x68, 0xC3, 0xA9, 0x6C, 0x6C, 0x6F]),
        "text with a two-byte character",
    )
    rows = _one()
    rows.text(String(""))
    _expect(rows, _be32(0), "empty text")

    rows = _one()
    rows.jsonb(String('{"a":1}'))
    _expect(
        rows,
        _field(
            [1, 0x7B, 0x22, 0x61, 0x22, 0x3A, 0x31, 0x7D]
        ),
        "jsonb",
    )

    rows = _one()
    var raw: List[UInt8] = [1, 2, 255]
    rows.bytea(Span[UInt8](raw))
    _expect(rows, _field([1, 2, 255]), "bytea")
    rows = _one()
    var none = List[UInt8]()
    rows.bytea(Span[UInt8](none))
    _expect(rows, _be32(0), "empty bytea")
    print("  ok: text, jsonb and bytea")


# =============================================================================
# 4. numeric
# =============================================================================
def test_numeric_zero_and_whole_numbers() raises:
    _check_numeric(_I128(0), 0, 0, False, List[Int](), "zero")
    _check_numeric(_I128(0), 2, 0, False, List[Int](), "zero at scale 2")
    _check_numeric(_I128(12345), 0, 1, False, [1, 2345], "12345")
    _check_numeric(_I128(7), 0, 0, False, [7], "7")
    _check_numeric(_I128(10000), 0, 1, False, [1], "trailing zero group")
    _check_numeric(
        _I128(100000000), 0, 2, False, [1], "two trailing zero groups"
    )
    print("  ok: numeric zero and whole numbers")


def test_numeric_fractions_and_signs() raises:
    _check_numeric(_I128(-12345), 2, 0, True, [123, 4500], "-123.45")
    _check_numeric(_I128(15), 1, 0, False, [1, 5000], "1.5")
    _check_numeric(_I128(1000000), 4, 0, False, [100], "100.0000 trims the fraction")
    _check_numeric(_I128(1), 5, -2, False, [1000], "0.00001")
    _check_numeric(_I128(123), 8, -2, False, [123], "0.00000123")
    _check_numeric(_I128(-5), 1, -1, True, [5000], "-0.5")
    print("  ok: numeric fractions, trimming and signs")


def test_numeric_scale_bounds_and_int128_extremes() raises:
    # 10^-38: the digit group holding the one is the tenth after the point.
    _check_numeric(_I128(1), 38, -10, False, [100], "scale 38")
    var big: List[Int] = [
        170, 1411, 8346, 469, 2317, 3168, 7303, 7158, 8410, 5727
    ]
    _check_numeric(_I128.MAX, 0, 9, False, big, "Int128 max")
    var small: List[Int] = [
        170, 1411, 8346, 469, 2317, 3168, 7303, 7158, 8410, 5728
    ]
    _check_numeric(_I128.MIN, 0, 9, True, small, "Int128 min")
    var expected = "PgCopyRows.numeric: scale must be from 0 to 38"
    assert_equal(_raised_numeric(_I128(1), -1), expected)
    assert_equal(_raised_numeric(_I128(1), 39), expected)
    print("  ok: numeric scale 0 and 38, Int128 extremes, bad scales")


# =============================================================================
# 5. date, time, timestamp
# =============================================================================
def test_date_shifts_the_epoch_and_keeps_infinity() raises:
    var rows = _one()
    rows.date(Int32(0))
    _expect(rows, _cat(_be32(4), _be32(-10957)), "1970-01-01")
    rows = _one()
    rows.date(Int32(10957))
    _expect(rows, _cat(_be32(4), _be32(0)), "2000-01-01")
    rows = _one()
    rows.date(Int32.MAX)
    _expect(rows, _cat(_be32(4), _be32(Int32.MAX)), "date infinity")
    rows = _one()
    rows.date(-Int32.MAX)
    _expect(rows, _cat(_be32(4), _be32(Int32.MIN)), "date -infinity")
    print("  ok: date epoch shift and infinite dates")


def test_time_and_timestamps() raises:
    var rows = _one()
    rows.time(Int64(3_600_000_000))
    _expect(rows, _cat(_be32(8), _be64(Int64(3_600_000_000))), "time")

    rows = _one()
    rows.timestamp(Int64(0))
    _expect(
        rows,
        _cat(_be32(8), _be64(Int64(-946684800000000))),
        "timestamp at the unix epoch",
    )
    rows = _one()
    rows.timestamp(Int64(946684800000000))
    _expect(rows, _cat(_be32(8), _be64(Int64(0))), "timestamp at 2000-01-01")
    rows = _one()
    rows.timestamp(Int64.MAX)
    _expect(rows, _cat(_be32(8), _be64(Int64.MAX)), "timestamp infinity")
    rows = _one()
    rows.timestamp(-Int64.MAX)
    _expect(rows, _cat(_be32(8), _be64(Int64.MIN)), "timestamp -infinity")

    rows = _one()
    rows.timestamptz(Int64(946684800000001))
    _expect(rows, _cat(_be32(8), _be64(Int64(1))), "timestamptz")
    rows = _one()
    rows.timestamptz(Int64.MAX)
    _expect(rows, _cat(_be32(8), _be64(Int64.MAX)), "timestamptz infinity")
    print("  ok: time, timestamp and timestamptz")


# =============================================================================
# 6. uuid
# =============================================================================
def test_uuid_is_sixteen_bytes() raises:
    var rows = _one()
    rows.uuid(String("123e4567-e89b-12d3-a456-426614174000"))
    _expect(
        rows,
        _field(
            [
                0x12, 0x3E, 0x45, 0x67, 0xE8, 0x9B, 0x12, 0xD3,
                0xA4, 0x56, 0x42, 0x66, 0x14, 0x17, 0x40, 0x00,
            ]
        ),
        "uuid",
    )
    rows = _one()
    rows.uuid(String("FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF"))
    var all_ff = List[UInt8]()
    for _ in range(16):
        all_ff.append(0xFF)
    _expect(rows, _field(all_ff), "uppercase uuid")

    assert_equal(
        _raised_uuid(String("123e4567e89b12d3a456426614174000")),
        "PgCopyRows.uuid: a UUID is 36 characters",
    )
    assert_equal(
        _raised_uuid(String("123e4567-e89b-12d3-a456-42661417400")),
        "PgCopyRows.uuid: a UUID is 36 characters",
    )
    assert_equal(
        _raised_uuid(String("123e4567ae89b-12d3-a456-426614174000")),
        "PgCopyRows.uuid: a hyphen is missing",
    )
    assert_equal(
        _raised_uuid(String("123e4567-e89b-12d3-a456-42661417400g")),
        "PgCopyRows.uuid: a character is not hexadecimal",
    )
    print("  ok: uuid and its refusals")


# =============================================================================
# 7. interval
# =============================================================================
def test_interval() raises:
    var rows = _one()
    rows.interval(Int64(1_000_000), Int32(2), Int32(-3))
    var body = _cat(_be64(Int64(1_000_000)), _cat(_be32(2), _be32(-3)))
    _expect(rows, _field(body), "interval")
    print("  ok: interval")


# =============================================================================
# 8. Tuples, counts and take
# =============================================================================
def test_tuples_counts_and_take() raises:
    var rows = PgCopyRows()
    assert_equal(rows.rows(), 0)
    assert_equal(rows.byte_length(), 0)
    rows.begin_row(2)
    rows.int4(Int32(5))
    rows.null()
    rows.begin_row(2)
    rows.boolean(True)
    rows.null()
    assert_equal(rows.rows(), 2)
    var want = List[UInt8]()
    want = _cat(want, _be16(2))
    want = _cat(want, _cat(_be32(4), _be32(5)))
    want = _cat(want, _be32(-1))
    want = _cat(want, _be16(2))
    want = _cat(want, _cat(_be32(1), [1]))
    want = _cat(want, _be32(-1))
    assert_equal(rows.byte_length(), len(want))
    var got = rows.take()
    assert_equal(len(got), len(want))
    for i in range(len(want)):
        assert_equal(got[i], want[i], "byte " + String(i))
    assert_equal(rows.byte_length(), 0, "take empties the buffer")
    assert_equal(rows.rows(), 2, "the row count is since construction")
    assert_equal(len(rows.take()), 0)
    rows.begin_row(1)
    assert_equal(rows.rows(), 3)
    assert_equal(rows.byte_length(), 2)
    assert_true(PG_COPY_IN_FLUSH_BYTES > 0)
    print("  ok: field counts, rows, byte_length and take")


# =============================================================================
# 9. pg_refusal_text
# =============================================================================
def _error_body(fields: List[Tuple[String, String]], terminate: Bool) -> List[UInt8]:
    var b = List[UInt8]()
    for f in fields:
        b.append(f[0].as_bytes()[0])
        for c in f[1].as_bytes():
            b.append(c)
        b.append(0)
    if terminate:
        b.append(0)
    return b^


def test_refusal_text_names_no_message() raises:
    var fields = List[Tuple[String, String]]()
    fields.append((String("S"), String("ERROR")))
    fields.append((String("V"), String("ERROR")))
    fields.append((String("C"), String("23502")))
    fields.append((String("M"), String("null value in column \"a\"")))
    fields.append((String("D"), String("Failing row contains (secret)")))
    fields.append((String("H"), String("a hint")))
    fields.append((String("W"), String("a context")))
    fields.append((String("n"), String("t_a_key")))
    fields.append((String("c"), String("a")))
    var full = BackendMessage(MSG_ERROR, _error_body(fields, True))
    assert_equal(
        pg_refusal_text(full), "PgError[ERROR 23502] constraint=t_a_key column=a"
    )

    var plain = List[Tuple[String, String]]()
    plain.append((String("S"), String("FATAL")))
    plain.append((String("C"), String("28000")))
    plain.append((String("M"), String("a message")))
    var bare = BackendMessage(MSG_ERROR, _error_body(plain, True))
    assert_equal(pg_refusal_text(bare), "PgError[FATAL 28000]")

    var only_column = List[Tuple[String, String]]()
    only_column.append((String("S"), String("ERROR")))
    only_column.append((String("C"), String("22003")))
    only_column.append((String("c"), String("b")))
    var col = BackendMessage(MSG_ERROR, _error_body(only_column, True))
    assert_equal(pg_refusal_text(col), "PgError[ERROR 22003] column=b")

    # A body that ends without its final zero byte reads as far as it goes.
    var cut = BackendMessage(MSG_ERROR, _error_body(only_column, False))
    assert_equal(pg_refusal_text(cut), "PgError[ERROR 22003] column=b")
    print("  ok: pg_refusal_text carries sqlstate, constraint and column only")


def main() raises:
    print("== db_postgres.wire PgCopyRows ==")
    test_null_boolean_and_integers()
    test_floats_are_ieee_bits()
    test_text_jsonb_and_bytea()
    test_numeric_zero_and_whole_numbers()
    test_numeric_fractions_and_signs()
    test_numeric_scale_bounds_and_int128_extremes()
    test_date_shifts_the_epoch_and_keeps_infinity()
    test_time_and_timestamps()
    test_uuid_is_sixteen_bytes()
    test_interval()
    test_tuples_counts_and_take()
    test_refusal_text_names_no_message()
    print("== PASSED ==")
