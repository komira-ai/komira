# =============================================================================
# cli_flags/values.mojo — reading a flag's value as its kind.
# =============================================================================
#
# Integers are read as Rust's `i64::from_str` and `u64::from_str` read text,
# so a value is refused with the same reason the Rust programs give, and
# `clap` prints that reason after the value: an empty text "cannot parse
# integer from empty string"; a sign alone, a `-` on an unsigned value, or a
# character that is no decimal digit "invalid digit found in string"; a value
# past the end of the range "number too large to fit in target type" or
# "number too small to fit in target type". The digits are read from the left
# and the first fault ends the read, so `99999999999999999999x` is too large,
# as in Rust.
# =============================================================================

from cli_flags.flag import Flag, FlagKind

comptime _EMPTY = "cannot parse integer from empty string"
comptime _INVALID_DIGIT = "invalid digit found in string"
comptime _TOO_LARGE = "number too large to fit in target type"
comptime _TOO_SMALL = "number too small to fit in target type"

comptime _I64_MAX_TENTH: Int64 = 922337203685477580
comptime _I64_MIN_TENTH: Int64 = -922337203685477580
comptime _U64_MAX_TENTH: UInt64 = 1844674407370955161


def read_int64(text: String, mut reason: String) -> Int64:
    """`text` as a signed 64-bit integer. On a fault `reason` is set to the
    Rust reason and the result is 0; on success `reason` is left empty."""
    var b = text.as_bytes()
    var n = len(b)
    if n == 0:
        reason = _EMPTY
        return 0
    var negative = b[0] == 0x2D
    var i = 1 if (negative or b[0] == 0x2B) else 0
    if i == n:
        reason = _INVALID_DIGIT
        return 0
    var acc: Int64 = 0
    while i < n:
        var c = b[i]
        if c < 0x30 or c > 0x39:
            reason = _INVALID_DIGIT
            return 0
        var d = Int64(c - 0x30)
        if negative:
            # The last digit of -9223372036854775808 is 8.
            if acc < _I64_MIN_TENTH or (acc == _I64_MIN_TENTH and d > 8):
                reason = _TOO_SMALL
                return 0
            acc = acc * 10 - d
        else:
            # The last digit of 9223372036854775807 is 7.
            if acc > _I64_MAX_TENTH or (acc == _I64_MAX_TENTH and d > 7):
                reason = _TOO_LARGE
                return 0
            acc = acc * 10 + d
        i += 1
    return acc


def read_uint64(text: String, mut reason: String) -> UInt64:
    """`text` as an unsigned 64-bit integer. On a fault `reason` is set to
    the Rust reason and the result is 0; on success `reason` is left
    empty."""
    var b = text.as_bytes()
    var n = len(b)
    if n == 0:
        reason = _EMPTY
        return 0
    var i = 1 if b[0] == 0x2B else 0
    if i == n:
        reason = _INVALID_DIGIT
        return 0
    var acc: UInt64 = 0
    while i < n:
        var c = b[i]
        if c < 0x30 or c > 0x39:
            reason = _INVALID_DIGIT
            return 0
        var d = UInt64(c - 0x30)
        # The last digit of 18446744073709551615 is 5.
        if acc > _U64_MAX_TENTH or (acc == _U64_MAX_TENTH and d > 5):
            reason = _TOO_LARGE
            return 0
        acc = acc * 10 + d
        i += 1
    return acc


def joined(words: List[String], separator: String) -> String:
    """`words` written one after the other with `separator` between."""
    var out = String()
    for i in range(len(words)):
        if i > 0:
            out += separator
        out += words[i]
    return out^


def possible_values(flag: Flag) -> String:
    """`[possible values: a, b]`, as `clap` lists a choice's words."""
    return String("[possible values: ", joined(flag.choices, ", "), "]")


def value_refusal(flag: Flag, value: String) -> String:
    """Why `flag` refuses `value`, as the text after `invalid value '...' for
    '...'` (`: <reason>` for a number, a line end and the possible values for
    a choice); empty when the value is accepted."""
    var reason = String()
    if flag.kind == FlagKind.INTEGER:
        _ = read_int64(value, reason)
    elif flag.kind == FlagKind.UNSIGNED:
        _ = read_uint64(value, reason)
    elif flag.kind == FlagKind.CHOICE:
        for i in range(len(flag.choices)):
            if flag.choices[i] == value:
                return String()
        return String("\n  ", possible_values(flag))
    else:
        return String()
    if reason.byte_length() == 0:
        return String()
    return String(": ", reason)
