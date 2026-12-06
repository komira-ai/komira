# =============================================================================
# toml/numbers.mojo — the bare values: booleans, integers, floats, and the
# four date and time kinds.
# =============================================================================
#
# A bare value is read as one token: the run of characters from
# `A-Z a-z 0-9 _ + - . :` at the position, and, for a full date followed by a
# space and a time (`2027-05-27 07:32:00`), the time as well. The token is then
# judged whole, so `truex`, `1.e5` and `12:00` are refused as one value, at
# the token's first character:
#   * `true`, `false`; `inf` and `nan` with an optional sign;
#   * a token with a `:`, or a `-` that does not follow an exponent's `e`: a
#     date or time (TOML 1.0.0 "Offset Date-Time" to "Local Time");
#   * `0x`, `0o`, `0b` and digits: an integer in that base, never signed;
#   * a `.`, `e` or `E`: a float, read to the nearest double (ties to even)
#     whatever its number of digits, and to an infinity past the largest;
#   * otherwise a decimal integer.
# A token that starts with neither a sign nor a digit and is none of the words
# above is not a value at all (SYNTAX). Integers must fit 64 bits signed.
# =============================================================================

from std.math import inf, nan

from proto_codec import parse_decimal_f64

from toml.datetime import TomlDateTime
from toml.error import TomlError, TomlRefusal
from toml.scan import _Scanner
from toml.value import TomlKind, TomlValue


def _is_digit(c: Int) -> Bool:
    return c >= 0x30 and c <= 0x39


def _is_token_char(c: Int) -> Bool:
    return (
        _is_digit(c)
        or (c >= 0x41 and c <= 0x5A)
        or (c >= 0x61 and c <= 0x7A)
        or c == 0x5F  # _
        or c == 0x2B  # +
        or c == 0x2D  # -
        or c == 0x2E  # .
        or c == 0x3A  # :
    )


def _token_end(s: _Scanner, start: Int) -> Int:
    var i = start
    while i < len(s.b) and _is_token_char(Int(s.b[i])):
        i += 1
    return i


def _parse_bare(mut s: _Scanner) raises TomlError -> TomlValue:
    """The bare value at the position; the position ends past it."""
    var start = s.pos
    var end = _token_end(s, start)
    if end - start == 10 and _is_full_date(s, start):
        # A space may stand for the `T` between a date and a time.
        if (
            end + 3 < len(s.b)
            and s.b[end] == 0x20
            and _is_digit(Int(s.b[end + 1]))
            and _is_digit(Int(s.b[end + 2]))
            and s.b[end + 3] == 0x3A
        ):
            end = _token_end(s, end + 1)
    s.pos = end
    var word = s.text(start, end)
    if word == "true" or word == "false":
        var v = TomlValue(TomlKind.BOOLEAN)
        v._bool = word == "true"
        return v^
    if end == start:
        raise s.error(TomlRefusal.SYNTAX, start, "expected a value")
    var first = Int(s.b[start])
    var signed = first == 0x2B or first == 0x2D
    var body = s.text(start + 1, end) if signed else word.copy()
    if body == "inf" or body == "nan":
        var v = TomlValue(TomlKind.FLOAT)
        var f = inf[DType.float64]() if body == "inf" else nan[DType.float64]()
        v._float = -f if first == 0x2D else f
        return v^
    if not signed and not _is_digit(first):
        raise s.error(
            TomlRefusal.SYNTAX,
            start,
            String("expected a value, found ", _shown(word)),
        )
    if not signed and _looks_like_datetime(s, start, end):
        return _parse_datetime(s, start, end)
    var digits = start + 1 if signed else start
    if end - digits >= 2 and s.b[digits] == 0x30:
        var p = Int(s.b[digits + 1])
        if p == 0x78 or p == 0x6F or p == 0x62:  # x, o, b
            if signed:
                raise _bad_number(s, start, word, "a hex, octal or binary integer has no sign")
            var base = 16 if p == 0x78 else (8 if p == 0x6F else 2)
            return _parse_based(s, start, digits + 2, end, base, word)
    for i in range(digits, end):
        var c = s.b[i]
        if c == 0x2E or c == 0x65 or c == 0x45:  # . e E
            return _parse_float(s, start, digits, end, word)
    return _parse_decimal(s, start, digits, end, word)


def _shown(word: String) -> String:
    return String("`", word, "`")


def _bad_number(s: _Scanner, start: Int, word: String, why: String) -> TomlError:
    return s.error(
        TomlRefusal.BAD_NUMBER,
        start,
        String(_shown(word), " is not a valid number: ", why),
    )


def _digit_run(
    s: _Scanner, start: Int, end: Int, base: Int, word: String, token: Int
) raises TomlError -> Int:
    """Checks that `start..end` is digits of `base` with each underscore
    between two digits, and answers the number of digits."""
    if start == end:
        raise _bad_number(s, token, word, "digits are missing")
    var count = 0
    var prev_digit = False
    for i in range(start, end):
        var c = Int(s.b[i])
        if c == 0x5F:
            if not prev_digit or i + 1 == end:
                raise _bad_number(
                    s, token, word, "an underscore must stand between two digits"
                )
            prev_digit = False
            continue
        if _digit_value(c) >= base:
            raise _bad_number(
                s, token, word, String("a digit is not valid in base ", base)
            )
        prev_digit = True
        count += 1
    return count


def _digit_value(c: Int) -> Int:
    """The value of a digit of any base up to 16, or 99 for another
    character."""
    if _is_digit(c):
        return c - 0x30
    if c >= 0x41 and c <= 0x46:
        return c - 0x37
    if c >= 0x61 and c <= 0x66:
        return c - 0x57
    return 99


def _accumulate(
    s: _Scanner,
    start: Int,
    end: Int,
    base: Int,
    limit: UInt64,
    word: String,
    token: Int,
) raises TomlError -> UInt64:
    """The value of the checked digits `start..end`, refused above `limit`."""
    var value: UInt64 = 0
    var b = UInt64(base)
    for i in range(start, end):
        var c = Int(s.b[i])
        if c == 0x5F:
            continue
        var d = UInt64(_digit_value(c))
        if value > (limit - d) // b:
            raise s.error(
                TomlRefusal.INTEGER_OVERFLOW,
                token,
                String(_shown(word), " does not fit a 64-bit signed integer"),
            )
        value = value * b + d
    return value


comptime _INT64_MAX: UInt64 = 9223372036854775807


def _parse_based(
    s: _Scanner, start: Int, digits: Int, end: Int, base: Int, word: String
) raises TomlError -> TomlValue:
    _ = _digit_run(s, digits, end, base, word, start)
    var v = TomlValue(TomlKind.INTEGER)
    v._int = Int64(_accumulate(s, digits, end, base, _INT64_MAX, word, start))
    return v^


def _parse_decimal(
    s: _Scanner, start: Int, digits: Int, end: Int, word: String
) raises TomlError -> TomlValue:
    var count = _digit_run(s, digits, end, 10, word, start)
    if count > 1 and s.b[digits] == 0x30:
        raise _bad_number(s, start, word, "a leading zero is not allowed")
    var negative = s.b[start] == 0x2D
    var limit = _INT64_MAX + 1 if negative else _INT64_MAX
    var magnitude = _accumulate(s, digits, end, 10, limit, word, start)
    var v = TomlValue(TomlKind.INTEGER)
    if negative:
        # -2^63 has no positive twin: negate in unsigned arithmetic.
        v._int = Int64(~magnitude + 1)
    else:
        v._int = Int64(magnitude)
    return v^


def _parse_float(
    s: _Scanner, start: Int, digits: Int, end: Int, word: String
) raises TomlError -> TomlValue:
    # integer part, then an optional fraction, then an optional exponent;
    # at least one of the two.
    # `_parse_bare` sends a token here only when a `.`, `e` or `E` stands in
    # `digits..end`, so the scan stops at one before `end`.
    var i = digits
    while s.b[i] != 0x2E and s.b[i] != 0x65 and s.b[i] != 0x45:
        i += 1
    var count = _digit_run(s, digits, i, 10, word, start)
    if count > 1 and s.b[digits] == 0x30:
        raise _bad_number(s, start, word, "a leading zero is not allowed")
    if s.b[i] == 0x2E:
        var f = i + 1
        i = f
        while i < end and s.b[i] != 0x65 and s.b[i] != 0x45:
            i += 1
        _ = _digit_run(s, f, i, 10, word, start)
    if i < end:  # at an `e` or `E`
        var e = i + 1
        if e < end and (s.b[e] == 0x2B or s.b[e] == 0x2D):
            e += 1
        _ = _digit_run(s, e, end, 10, word, start)
    # The checked text without its underscores and a leading `+`.
    var clean = List[UInt8]()
    for k in range(start, end):
        var c = s.b[k]
        if c != 0x5F and not (k == start and c == 0x2B):
            clean.append(c)
    var v = TomlValue(TomlKind.FLOAT)
    try:
        # The nearest double, ties to even, for any number of digits.
        v._float = parse_decimal_f64(String(unsafe_from_utf8=Span(clean)))
    except:
        # The grammar is checked above, so the one refusal left is a value
        # past the largest double: it reads as an infinity of its sign, as
        # IEEE 754 rounding gives it.
        v._float = inf[DType.float64]()
        if s.b[start] == 0x2D:
            v._float = -v._float
    return v^


# =============================================================================
# Dates and times.
# =============================================================================


def _looks_like_datetime(s: _Scanner, start: Int, end: Int) -> Bool:
    # `_parse_bare` asks only of a token whose first byte is a digit, so a `-`
    # here always has a byte before it.
    for i in range(start, end):
        var c = s.b[i]
        if c == 0x3A:
            return True
        if c == 0x2D:
            var p = s.b[i - 1]
            if p != 0x65 and p != 0x45:
                return True
    return False


def _is_full_date(s: _Scanner, start: Int) -> Bool:
    """`YYYY-MM-DD` at `start` (digits and dashes only; values unchecked)."""
    for k in range(10):
        var c = Int(s.b[start + k])
        if k == 4 or k == 7:
            if c != 0x2D:
                return False
        elif not _is_digit(c):
            return False
    return True


def _num(s: _Scanner, at: Int, width: Int) -> Int:
    """The value of `width` decimal digits at `at`, or -1 if any is not a
    digit. The caller has checked that the token holds `width` bytes there."""
    var v = 0
    for k in range(width):
        var c = Int(s.b[at + k])
        if not _is_digit(c):
            return -1
        v = v * 10 + (c - 0x30)
    return v


def _days_in_month(year: Int, month: Int) -> Int:
    if month == 2:
        var leap = (year % 4 == 0 and year % 100 != 0) or year % 400 == 0
        return 29 if leap else 28
    if month == 4 or month == 6 or month == 9 or month == 11:
        return 30
    return 31


def _bad_datetime(s: _Scanner, start: Int, end: Int) -> TomlError:
    return s.error(
        TomlRefusal.BAD_DATETIME,
        start,
        String(_shown(s.text(start, end)), " is not a valid date or time"),
    )


def _parse_datetime(
    s: _Scanner, start: Int, end: Int
) raises TomlError -> TomlValue:
    var dt = TomlDateTime()
    var i = start
    if end - start >= 10 and _is_full_date(s, start):
        dt.year = _num(s, start, 4)
        dt.month = _num(s, start + 5, 2)
        dt.day = _num(s, start + 8, 2)
        if dt.month < 1 or dt.month > 12:
            raise _bad_datetime(s, start, end)
        if dt.day < 1 or dt.day > _days_in_month(dt.year, dt.month):
            raise _bad_datetime(s, start, end)
        dt.has_date = True
        i = start + 10
        if i == end:
            var v = TomlValue(TomlKind.LOCAL_DATE)
            v._datetime = dt
            return v^
        var sep = s.b[i]
        if sep != 0x54 and sep != 0x74 and sep != 0x20:  # T t space
            raise _bad_datetime(s, start, end)
        i += 1
    # HH:MM:SS
    if end - i < 8 or s.b[i + 2] != 0x3A or s.b[i + 5] != 0x3A:
        raise _bad_datetime(s, start, end)
    dt.hour = _num(s, i, 2)
    dt.minute = _num(s, i + 3, 2)
    dt.second = _num(s, i + 6, 2)
    if dt.hour < 0 or dt.hour > 23 or dt.minute < 0 or dt.minute > 59:
        raise _bad_datetime(s, start, end)
    if dt.second < 0 or dt.second > 59:
        raise _bad_datetime(s, start, end)
    dt.has_time = True
    i += 8
    if i < end and s.b[i] == 0x2E:
        i += 1
        var f = i
        var scale = 100_000_000
        while i < end and _is_digit(Int(s.b[i])):
            dt.nanosecond += (Int(s.b[i]) - 0x30) * scale
            scale //= 10
            i += 1
        if i == f:
            raise _bad_datetime(s, start, end)
    if i == end:
        var v = TomlValue(
            TomlKind.LOCAL_DATETIME if dt.has_date else TomlKind.LOCAL_TIME
        )
        v._datetime = dt
        return v^
    if not dt.has_date:
        raise _bad_datetime(s, start, end)  # an offset needs a date
    var z = s.b[i]
    if (z == 0x5A or z == 0x7A) and i + 1 == end:  # Z z
        dt.offset_minutes = 0
    elif (z == 0x2B or z == 0x2D) and end - i == 6 and s.b[i + 3] == 0x3A:
        var oh = _num(s, i + 1, 2)
        var om = _num(s, i + 4, 2)
        if oh < 0 or oh > 23 or om < 0 or om > 59:
            raise _bad_datetime(s, start, end)
        dt.offset_minutes = oh * 60 + om
        if z == 0x2D:
            dt.offset_minutes = -dt.offset_minutes
    else:
        raise _bad_datetime(s, start, end)
    dt.has_offset = True
    var v = TomlValue(TomlKind.OFFSET_DATETIME)
    v._datetime = dt
    return v^
