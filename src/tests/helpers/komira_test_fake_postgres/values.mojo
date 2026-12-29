# =============================================================================
# komira_test_fake_postgres/values.mojo -- typed values in Postgres's binary
# send layouts, and the tuples a binary COPY carries.
# =============================================================================
#
# One encoder per type, each the bytes the server's `*send` function writes
# (the layouts the client's `decode_*_copy` functions read):
#
#   int2, int4, int8   big-endian two's complement, 2, 4 and 8 bytes.
#   float4, float8     the IEEE 754 bits, big-endian, 4 and 8 bytes.
#   boolean            one byte, 1 or 0.
#   text, varchar      the UTF-8 bytes.
#   bytea              the bytes.
#   date               Int32 days from 2000-01-01.
#   time               Int64 microseconds from midnight.
#   timestamp, timestamptz
#                      Int64 microseconds from 2000-01-01 00:00:00 (UTC for
#                      timestamptz).
#   numeric            Int16 digit count, Int16 weight (the base-10000 place
#                      of the first digit), Int16 sign (0 positive, 0x4000
#                      negative, 0xC000 NaN), Int16 display scale, then the
#                      digits, each an Int16 below 10000.
#
# A NULL is a field of length -1. `FakePgRow` collects the values of one
# tuple: its bytes are the Int16 field count, then each field's Int32 length
# and bytes.
# =============================================================================

from std.memory import bitcast

comptime _NUMERIC_POS: Int = 0
comptime _NUMERIC_NEG: Int = 0x4000
comptime _NUMERIC_NAN: Int = 0xC000


def _put_i16(mut buf: List[UInt8], v: Int):
    var u = UInt16(v & 0xFFFF)
    buf.append(UInt8(u >> 8))
    buf.append(UInt8(u & 0xFF))


def _put_i32(mut buf: List[UInt8], v: Int):
    var u = UInt32(v & 0xFFFFFFFF)
    buf.append(UInt8((u >> 24) & 0xFF))
    buf.append(UInt8((u >> 16) & 0xFF))
    buf.append(UInt8((u >> 8) & 0xFF))
    buf.append(UInt8(u & 0xFF))


def _put_i64(mut buf: List[UInt8], v: Int64):
    var u = UInt64(v)
    for shift in range(7, -1, -1):
        buf.append(UInt8((u >> UInt64(shift * 8)) & 0xFF))


def _base_10000(digits: List[UInt8], mut groups: List[Int]):
    """Append `digits` (a multiple of four decimal digits) as base-10000
    digits."""
    for g in range(len(digits) // 4):
        groups.append(
            Int(digits[4 * g]) * 1000
            + Int(digits[4 * g + 1]) * 100
            + Int(digits[4 * g + 2]) * 10
            + Int(digits[4 * g + 3])
        )


struct FakePgValue(Copyable, Movable):
    """One field of a COPY tuple: NULL, or the bytes of a type's binary send
    layout."""

    var is_null: Bool
    var bytes: List[UInt8]

    def __init__(out self, is_null: Bool, var bytes: List[UInt8]):
        self.is_null = is_null
        self.bytes = bytes^

    @staticmethod
    def null() -> FakePgValue:
        return FakePgValue(True, List[UInt8]())

    @staticmethod
    def int2(v: Int16) -> FakePgValue:
        var b = List[UInt8]()
        _put_i16(b, Int(v))
        return FakePgValue(False, b^)

    @staticmethod
    def int4(v: Int32) -> FakePgValue:
        var b = List[UInt8]()
        _put_i32(b, Int(v))
        return FakePgValue(False, b^)

    @staticmethod
    def int8(v: Int64) -> FakePgValue:
        var b = List[UInt8]()
        _put_i64(b, v)
        return FakePgValue(False, b^)

    @staticmethod
    def float4(v: Float32) -> FakePgValue:
        var b = List[UInt8]()
        _put_i32(b, Int(bitcast[DType.uint32](v)))
        return FakePgValue(False, b^)

    @staticmethod
    def float8(v: Float64) -> FakePgValue:
        var b = List[UInt8]()
        _put_i64(b, Int64(bitcast[DType.uint64](v)))
        return FakePgValue(False, b^)

    @staticmethod
    def boolean(v: Bool) -> FakePgValue:
        var b = List[UInt8]()
        b.append(UInt8(1) if v else UInt8(0))
        return FakePgValue(False, b^)

    @staticmethod
    def text(v: String) -> FakePgValue:
        """A text or varchar value: the same bytes."""
        var b = List[UInt8]()
        for c in v.as_bytes():
            b.append(c)
        return FakePgValue(False, b^)

    @staticmethod
    def bytea(v: List[UInt8]) -> FakePgValue:
        return FakePgValue(False, v.copy())

    @staticmethod
    def date(days_from_2000: Int32) -> FakePgValue:
        return FakePgValue.int4(days_from_2000)

    @staticmethod
    def time(micros_from_midnight: Int64) -> FakePgValue:
        return FakePgValue.int8(micros_from_midnight)

    @staticmethod
    def timestamp(micros_from_2000: Int64) -> FakePgValue:
        return FakePgValue.int8(micros_from_2000)

    @staticmethod
    def timestamptz(micros_from_2000: Int64) -> FakePgValue:
        return FakePgValue.int8(micros_from_2000)

    @staticmethod
    def numeric(text: String) raises -> FakePgValue:
        """A numeric from its decimal text: an optional `-`, digits, an
        optional `.` and digits (the digits after the point set the display
        scale, trailing zeros included), or `NaN`. Anything else raises."""
        var b = List[UInt8]()
        if text == "NaN":
            _put_i16(b, 0)
            _put_i16(b, 0)
            _put_i16(b, _NUMERIC_NAN)
            _put_i16(b, 0)
            return FakePgValue(False, b^)
        var src = text.as_bytes()
        var negative = len(src) > 0 and src[0] == UInt8(ord("-"))
        var whole = List[UInt8]()
        var frac = List[UInt8]()
        var seen_point = False
        for i in range(1 if negative else 0, len(src)):
            var c = src[i]
            if c == UInt8(ord(".")) and not seen_point:
                seen_point = True
            elif c >= UInt8(ord("0")) and c <= UInt8(ord("9")):
                if seen_point:
                    frac.append(c - UInt8(ord("0")))
                else:
                    whole.append(c - UInt8(ord("0")))
            else:
                raise Error(
                    "komira_test_fake_postgres: '" + text + "' is not a decimal"
                )
        var dscale = len(frac)
        while len(whole) % 4 != 0:
            whole.insert(0, 0)
        while len(frac) % 4 != 0:
            frac.append(0)
        var groups = List[Int]()
        var whole_groups = len(whole) // 4
        _base_10000(whole, groups)
        _base_10000(frac, groups)
        var weight = whole_groups - 1
        var first = 0
        while first < len(groups) and groups[first] == 0:
            first += 1
            weight -= 1
        var last = len(groups)
        while last > first and groups[last - 1] == 0:
            last -= 1
        var ndigits = last - first
        _put_i16(b, ndigits)
        _put_i16(b, weight if ndigits > 0 else 0)
        _put_i16(b, _NUMERIC_NEG if negative and ndigits > 0 else _NUMERIC_POS)
        _put_i16(b, dscale)
        for i in range(first, last):
            _put_i16(b, groups[i])
        return FakePgValue(False, b^)


struct FakePgRow(Copyable, Movable):
    """The values of one COPY tuple, in column order."""

    var count: Int
    var body: List[UInt8]

    def __init__(out self):
        self.count = 0
        self.body = List[UInt8]()

    def add(mut self, value: FakePgValue):
        self.count += 1
        if value.is_null:
            _put_i32(self.body, -1)
        else:
            _put_i32(self.body, len(value.bytes))
            for b in value.bytes:
                self.body.append(b)

    def tuple_bytes(self) -> List[UInt8]:
        """The tuple as the COPY stream holds it: the Int16 field count and
        the fields."""
        var out = List[UInt8]()
        _put_i16(out, self.count)
        for b in self.body:
            out.append(b)
        return out^
