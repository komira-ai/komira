# =============================================================================
# net.ip_text — the text forms of IP addresses and ports
# =============================================================================
# Byte-level parsers the public functions of `net.dns` and `net.tcp` share.
# Each takes a span and a [start, end) range of it and returns the value, or
# a negative number (`None` for the IPv6 bytes) when the text is malformed;
# the caller raises with its own message. They follow the grammar Rust's
# `core::net` parser accepts:
#
#   - IPv4: four decimal octets of 0 to 255, one to three digits each, no
#     leading zero (`01` is refused), no empty octet, no trailing dot.
#   - IPv6 (RFC 4291 section 2.2): groups of one to four hex digits in either
#     case, separated by `:`; at most one `::`, which stands for one or more
#     zero groups; eight groups without it, at most seven with it; a dotted
#     IPv4 address may be the last part and counts as two groups. No zone
#     id, no brackets.
#   - Port: one or more decimal digits with a value of at most 65535; leading
#     zeros are allowed.
#
# No allocation: the IPv6 groups go into a fixed eight-slot array.
# =============================================================================

from std.collections import Optional


def _hex_digit(ch: UInt8) -> Int:
    """The value of hex digit `ch`, or -1."""
    if ch >= UInt8(ord("0")) and ch <= UInt8(ord("9")):
        return Int(ch) - ord("0")
    if ch >= UInt8(ord("a")) and ch <= UInt8(ord("f")):
        return Int(ch) - ord("a") + 10
    if ch >= UInt8(ord("A")) and ch <= UInt8(ord("F")):
        return Int(ch) - ord("A") + 10
    return -1


def _parse_ipv4_strict(b: Span[UInt8, _], start: Int, end: Int) -> Int:
    """The IPv4 address in `b[start:end]` packed as `IpAddr.v4_be` packs it
    (the first octet in the lowest byte), or -1 when the text is not four
    strict decimal octets."""
    var octets = 0
    var value = 0
    var digits = 0
    var packed = 0
    var i = start
    while i <= end:
        if i == end or b[i] == UInt8(ord(".")):
            if digits == 0 or octets == 4:
                return -1
            packed = packed | (value << (8 * octets))
            octets += 1
            value = 0
            digits = 0
        else:
            var ch = b[i]
            if ch < UInt8(ord("0")) or ch > UInt8(ord("9")):
                return -1
            if digits == 1 and value == 0:
                return -1  # a leading zero
            value = value * 10 + Int(ch) - ord("0")
            digits += 1
            if value > 255:
                return -1
        i += 1
    if octets != 4:
        return -1
    return packed


def _parse_ipv6_octets(
    b: Span[UInt8, _], start: Int, end: Int
) -> Optional[SIMD[DType.uint8, 16]]:
    """The 16 bytes, in network order, of the IPv6 address in
    `b[start:end]`, or None when the text is malformed."""
    var groups = Array[Int, 8](fill=0)
    var count = 0
    var gap = -1  # the group index `::` stands before, -1 without one
    var i = start
    if end - start >= 2 and b[start] == UInt8(ord(":")) and b[start + 1] == UInt8(ord(":")):
        gap = 0
        i = start + 2
    elif i < end and b[i] == UInt8(ord(":")):
        return None  # a single leading colon
    while i < end:
        var piece = i
        var dotted = False
        while i < end and b[i] != UInt8(ord(":")):
            if b[i] == UInt8(ord(".")):
                dotted = True
            i += 1
        if i == piece:
            return None  # an empty group: `:::` or a third colon
        if dotted:
            if i != end or count + 2 > 8:
                return None  # IPv4 only as the last two groups
            var v4 = _parse_ipv4_strict(b, piece, i)
            if v4 < 0:
                return None
            groups[count] = ((v4 & 0xFF) << 8) | ((v4 >> 8) & 0xFF)
            groups[count + 1] = (((v4 >> 16) & 0xFF) << 8) | ((v4 >> 24) & 0xFF)
            count += 2
        else:
            if i - piece > 4 or count == 8:
                return None
            var value = 0
            for k in range(piece, i):
                var digit = _hex_digit(b[k])
                if digit < 0:
                    return None
                value = value * 16 + digit
            groups[count] = value
            count += 1
        if i == end:
            break
        i += 1  # past the `:`
        if i == end:
            return None  # a single trailing colon
        if b[i] == UInt8(ord(":")):
            if gap >= 0:
                return None  # a second `::`
            gap = count
            i += 1
    if gap < 0 and count != 8:
        return None
    if gap >= 0 and count > 7:
        return None
    var out = SIMD[DType.uint8, 16](0)
    var shift = 8 - count  # the zero groups `::` stands for
    for g in range(count):
        var slot = g
        if gap >= 0 and g >= gap:
            slot = g + shift
        out[2 * slot] = UInt8(groups[g] >> 8)
        out[2 * slot + 1] = UInt8(groups[g] & 0xFF)
    return out


def _parse_port(b: Span[UInt8, _], start: Int, end: Int) -> Int:
    """The port in `b[start:end]`, or -1 when it is empty, holds a character
    other than a digit, or is over 65535."""
    if start >= end:
        return -1
    var value = 0
    for i in range(start, end):
        var ch = b[i]
        if ch < UInt8(ord("0")) or ch > UInt8(ord("9")):
            return -1
        value = value * 10 + Int(ch) - ord("0")
        if value > 65535:
            return -1
    return value
