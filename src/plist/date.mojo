# =============================================================================
# plist/date.mojo — `PlistDate`, the instant a `<date>` or a binary date
# names, read from either form and written as RFC 3339 text.
# =============================================================================
#
# A date is an instant in UTC: whole seconds since the Unix epoch and the
# nanoseconds past them. Both forms read to it:
#
#   * the XML form is RFC 3339 text, `2026-09-01T12:30:45Z`, with an optional
#     fraction of a second and a `Z` or a `+hh:mm`/`-hh:mm` offset, which is
#     applied (the instant is kept, the offset is not). `T` and `Z` may be
#     lower case. A day, hour, minute, second or offset that does not exist
#     is refused, and so is a leap second (`:60`). A fraction keeps nine
#     digits; further digits are dropped.
#   * the binary form is a double: seconds since 2001-01-01T00:00:00Z (the
#     plist epoch). A NaN or an infinity is refused. Its magnitude is rounded
#     to the nearest nanosecond, a tie to the even one, as Rust's
#     `Duration::try_from_secs_f64` rounds it, and the sign applied after.
#
# Either way the instant must lie in the years -9999 to 9999, the range Rust's
# `plist` crate holds (`BAD_DATE` outside it; the crate panics on an XML date
# whose offset carries it past 9999). A date writes its RFC 3339 text
# in UTC, `Z`, its fraction with no trailing zero.
#
# Encapsulation: plain integers; no pointers.
# =============================================================================

from std.math import isinf, isnan
from std.memory import bitcast

from plist.error import PlistError, PlistRefusal, _quoted


comptime _PLIST_EPOCH: Int64 = 978_307_200
"""2001-01-01T00:00:00Z in seconds since the Unix epoch."""
comptime _MIN_SECONDS: Int64 = -377_705_116_800
"""-9999-01-01T00:00:00Z in seconds since the Unix epoch."""
comptime _MAX_SECONDS: Int64 = 253_402_300_799
"""9999-12-31T23:59:59Z in seconds since the Unix epoch."""
comptime _NANOS: Int = 1_000_000_000


struct PlistDate(Equatable, ImplicitlyCopyable, Writable):
    """An instant: `unix_seconds` since 1970-01-01T00:00:00Z and the
    `nanoseconds` (0 to 999,999,999) past them. It writes its RFC 3339 text in
    UTC (`2026-09-01T12:30:45Z`, `2026-09-01T12:30:45.5Z`)."""

    var unix_seconds: Int64
    var nanoseconds: Int

    def __init__(out self, *, unix_seconds: Int64, nanoseconds: Int = 0):
        """The instant `unix_seconds` and `nanoseconds` past the Unix epoch.
        `nanoseconds` is taken as given; the readers only make it 0 to
        999,999,999."""
        self.unix_seconds = unix_seconds
        self.nanoseconds = nanoseconds

    def __eq__(self, other: Self) -> Bool:
        return (
            self.unix_seconds == other.unix_seconds
            and self.nanoseconds == other.nanoseconds
        )

    def write_to(self, mut writer: Some[Writer]):
        var days = Int(self.unix_seconds // 86400)
        var second_of_day = Int(self.unix_seconds - Int64(days) * 86400)
        var civil = _civil_from_days(days)
        var year = civil[0]
        if year < 0:
            writer.write("-")
            year = -year
        _write_digits(writer, year, 4)
        writer.write("-")
        _write_digits(writer, civil[1], 2)
        writer.write("-")
        _write_digits(writer, civil[2], 2)
        writer.write("T")
        _write_digits(writer, second_of_day // 3600, 2)
        writer.write(":")
        _write_digits(writer, (second_of_day // 60) % 60, 2)
        writer.write(":")
        _write_digits(writer, second_of_day % 60, 2)
        if self.nanoseconds > 0:
            var fraction = self.nanoseconds
            var width = 9
            while fraction % 10 == 0:
                fraction //= 10
                width -= 1
            writer.write(".")
            _write_digits(writer, fraction, width)
        writer.write("Z")


def _write_digits(mut writer: Some[Writer], value: Int, width: Int):
    """`value` (0 or more) in decimal, padded with zeros to `width` digits."""
    var text = String(value)
    for _ in range(width - text.byte_length()):
        writer.write("0")
    writer.write(text)


def _is_leap(year: Int) -> Bool:
    return (year % 4 == 0 and year % 100 != 0) or year % 400 == 0


def _days_in_month(year: Int, month: Int) -> Int:
    if month == 2:
        return 29 if _is_leap(year) else 28
    if month == 4 or month == 6 or month == 9 or month == 11:
        return 30
    return 31


def _days_from_civil(year: Int, month: Int, day: Int) -> Int:
    """Days since 1970-01-01 of a proleptic Gregorian date (Howard Hinnant's
    `days_from_civil`); floor division keeps it exact before year 0."""
    var y = year - 1 if month <= 2 else year
    var era = y // 400
    var year_of_era = y - era * 400
    var shifted_month = month - 3 if month > 2 else month + 9
    var day_of_year = (153 * shifted_month + 2) // 5 + day - 1
    var day_of_era = (
        year_of_era * 365 + year_of_era // 4 - year_of_era // 100 + day_of_year
    )
    return era * 146097 + day_of_era - 719468


def _civil_from_days(days: Int) -> Tuple[Int, Int, Int]:
    """The year, month and day of `days` since 1970-01-01 (the inverse of
    `_days_from_civil`)."""
    var z = days + 719468
    var era = z // 146097
    var day_of_era = z - era * 146097
    var year_of_era = (
        day_of_era
        - day_of_era // 1460
        + day_of_era // 36524
        - day_of_era // 146096
    ) // 365
    var day_of_year = day_of_era - (
        365 * year_of_era + year_of_era // 4 - year_of_era // 100
    )
    var shifted_month = (5 * day_of_year + 2) // 153
    var day = day_of_year - (153 * shifted_month + 2) // 5 + 1
    var month = shifted_month + 3 if shifted_month < 10 else shifted_month - 9
    var year = year_of_era + era * 400
    if month <= 2:
        year += 1
    return (year, month, day)


def _bad_date(text: String, why: String) -> PlistError:
    return PlistError(
        PlistRefusal.BAD_DATE,
        String("the date ", _quoted(text), " ", why),
    )


def _date_digits(
    bytes: Span[UInt8, _], at: Int, count: Int, text: String
) raises PlistError -> Int:
    """The decimal number of the `count` bytes at `at`, all of them digits."""
    if at + count > len(bytes):
        raise _bad_date(text, "is not an RFC 3339 date and time")
    var value = 0
    for i in range(at, at + count):
        var b = Int(bytes[i])
        if b < 0x30 or b > 0x39:
            raise _bad_date(text, "is not an RFC 3339 date and time")
        value = value * 10 + b - 0x30
    return value


def _expect_byte(
    bytes: Span[UInt8, _], at: Int, want: UInt8, text: String
) raises PlistError:
    if at >= len(bytes) or bytes[at] != want:
        raise _bad_date(text, "is not an RFC 3339 date and time")


def _parse_date(text: String) raises PlistError -> PlistDate:
    """The instant of an RFC 3339 date and time (`<date>`'s text)."""
    var b = text.as_bytes()
    var year = _date_digits(b, 0, 4, text)
    _expect_byte(b, 4, 0x2D, text)
    var month = _date_digits(b, 5, 2, text)
    _expect_byte(b, 7, 0x2D, text)
    var day = _date_digits(b, 8, 2, text)
    if len(b) <= 10 or (b[10] != 0x54 and b[10] != 0x74):
        raise _bad_date(text, "is not an RFC 3339 date and time")
    var hour = _date_digits(b, 11, 2, text)
    _expect_byte(b, 13, 0x3A, text)
    var minute = _date_digits(b, 14, 2, text)
    _expect_byte(b, 16, 0x3A, text)
    var second = _date_digits(b, 17, 2, text)
    var at = 19
    var nanos = 0
    if at < len(b) and b[at] == 0x2E:
        at += 1
        var start = at
        var scale = _NANOS
        while at < len(b) and b[at] >= 0x30 and b[at] <= 0x39:
            if scale > 1:
                scale //= 10
                nanos += (Int(b[at]) - 0x30) * scale
            at += 1
        if at == start:
            raise _bad_date(text, "is not an RFC 3339 date and time")
    var offset = 0
    if at < len(b) and (b[at] == 0x5A or b[at] == 0x7A):
        at += 1
    elif at < len(b) and (b[at] == 0x2B or b[at] == 0x2D):
        var sign = 1 if b[at] == 0x2B else -1
        var offset_hour = _date_digits(b, at + 1, 2, text)
        _expect_byte(b, at + 3, 0x3A, text)
        var offset_minute = _date_digits(b, at + 4, 2, text)
        if offset_hour > 23 or offset_minute > 59:
            raise _bad_date(text, "names an offset that does not exist")
        offset = sign * (offset_hour * 3600 + offset_minute * 60)
        at += 6
    else:
        raise _bad_date(text, "is not an RFC 3339 date and time")
    if at != len(b):
        raise _bad_date(text, "is not an RFC 3339 date and time")
    if month < 1 or month > 12 or day < 1 or day > _days_in_month(year, month):
        raise _bad_date(text, "names a day that does not exist")
    if hour > 23 or minute > 59 or second > 59:
        raise _bad_date(text, "names a time that does not exist")
    var seconds = (
        _days_from_civil(year, month, day) * 86400
        + hour * 3600
        + minute * 60
        + second
        - offset
    )
    if seconds > Int(_MAX_SECONDS):
        raise _bad_date(text, "names an instant after the year 9999")
    return PlistDate(unix_seconds=Int64(seconds), nanoseconds=nanos)


def _date_from_plist_seconds(
    seconds: Float64, offset: Int
) raises PlistError -> PlistDate:
    """The instant of a binary date: `seconds` since the plist epoch. `offset`
    is the object's byte offset, for the message."""
    if isnan(seconds) or isinf(seconds) or abs(seconds) > 1.0e12:
        raise PlistError(
            PlistRefusal.BAD_DATE,
            String(
                "the date at byte ",
                offset,
                " is ",
                seconds,
                " seconds from 2001-01-01, outside the years -9999 to 9999",
            ),
        )
    var rounded = _rounded_to_nanos(abs(seconds))
    var whole = rounded[0]
    var nanos = rounded[1]
    var unix: Int64
    if seconds < 0:
        unix = _PLIST_EPOCH - whole
        if nanos > 0:
            unix -= 1
            nanos = _NANOS - nanos
    else:
        unix = _PLIST_EPOCH + whole
    if unix < _MIN_SECONDS or unix > _MAX_SECONDS:
        raise PlistError(
            PlistRefusal.BAD_DATE,
            String(
                "the date at byte ",
                offset,
                " is ",
                seconds,
                " seconds from 2001-01-01, outside the years -9999 to 9999",
            ),
        )
    return PlistDate(unix_seconds=unix, nanoseconds=nanos)


def _rounded_to_nanos(magnitude: Float64) -> Tuple[Int64, Int]:
    """`magnitude` (0 to 1e12 seconds) as whole seconds and nanoseconds,
    rounded to the nearest nanosecond with a tie to the even one: Rust's
    `Duration::try_from_secs_f64`, read from the double's exact value."""
    var bits = bitcast[DType.uint64](magnitude)
    var exponent = Int((bits >> 52) & 0x7FF) - 1023
    if exponent < -31:
        # Below 2^-31 seconds, under half a nanosecond (zero included).
        return (Int64(0), 0)
    # The value is mantissa / 2^shift; at most 1e12 < 2^40, so shift >= 13.
    var mantissa = UInt128((bits & 0xF_FFFF_FFFF_FFFF) | 0x10_0000_0000_0000)
    var shift = UInt128(52 - exponent)
    var whole = mantissa >> shift
    var scaled = (mantissa - (whole << shift)) * UInt128(_NANOS)
    var nanos = scaled >> shift
    var remainder = scaled - (nanos << shift)
    var half = UInt128(1) << (shift - 1)
    if remainder > half or (remainder == half and nanos % 2 == 1):
        nanos += 1
    if nanos == UInt128(_NANOS):
        return (Int64(whole) + 1, 0)
    return (Int64(whole), Int(nanos))
