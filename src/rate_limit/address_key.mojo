# =============================================================================
# address_key.mojo — the keys a client address is counted under.
# =============================================================================
#
# One client holds many text forms of addresses: an IPv6 network hands each
# subscriber at least a /64, whose 2^64 addresses it can rotate through, and
# an IPv4 client can also be written as an IPv4-mapped IPv6 address. So the
# per-address key (`address_key`) is:
#
#   * for an IPv6 address (RFC 4291 text, `::` and a dotted IPv4 tail
#     accepted, a `%zone` suffix dropped): its /64 prefix in lower-case hex
#     without leading zeros, `2001:db8:0:1::/64`;
#   * for an IPv4-mapped IPv6 address (`::ffff:a.b.c.d`, or its hex form):
#     the IPv4 address `a.b.c.d`;
#   * for anything else (an IPv4 address, the empty string, text that does
#     not parse as IPv6): the text as given.
#
# A site is commonly given a /48, whose 65536 /64s one client can also rotate
# through, so the per-network key (`network_key`) of an IPv6 address is its
# /48 prefix, `2001:db8:1::/48`; every other address has the same network key
# as address key.
# =============================================================================


def address_key(address: String) -> String:
    """The key `address` is counted under: an IPv6 address's /64 (see the
    header)."""
    var groups = List[Int]()
    if not _ipv6_groups(address, groups):
        return address
    if _is_mapped(groups):
        return _dotted(groups)
    return _prefix(groups, 4) + "::/64"


def network_key(address: String) -> String:
    """The key of the network `address` is in: an IPv6 address's /48, and
    `address_key(address)` for every other address (see the header)."""
    var groups = List[Int]()
    if not _ipv6_groups(address, groups):
        return address
    if _is_mapped(groups):
        return _dotted(groups)
    return _prefix(groups, 3) + "::/48"


def _canonical(address: String) -> String:
    """`address` in one spelling, for comparing two addresses whole: an IPv6
    address's eight groups (a `%zone` dropped), an IPv4-mapped one's IPv4
    form, anything else as given."""
    var groups = List[Int]()
    if not _ipv6_groups(address, groups):
        return address
    if _is_mapped(groups):
        return _dotted(groups)
    return _prefix(groups, 8)


def _ipv6_groups(address: String, mut groups: List[Int]) -> Bool:
    """True, with the eight groups appended to `groups`, when `address` (a
    `%zone` suffix dropped) is IPv6 text."""
    var b = address.as_bytes()
    var n = len(b)
    var colon = False
    for i in range(n):
        if b[i] == UInt8(58):  # ':'
            colon = True
    if not colon:
        return False
    var end = n
    for i in range(n):
        if b[i] == UInt8(37) and end == n:  # '%': a zone identifier follows
            end = i
    return _ipv6(b, end, groups)


def _is_mapped(groups: List[Int]) -> Bool:
    """Whether the eight `groups` are an IPv4-mapped address, `::ffff:0:0/96`."""
    if groups[5] != 0xFFFF:
        return False
    for i in range(5):
        if groups[i] != 0:
            return False
    return True


def _dotted(groups: List[Int]) -> String:
    """The IPv4 address in the last two of the eight `groups`."""
    return (
        String(groups[6] >> 8)
        + "."
        + String(groups[6] & 0xFF)
        + "."
        + String(groups[7] >> 8)
        + "."
        + String(groups[7] & 0xFF)
    )


def _prefix(groups: List[Int], count: Int) -> String:
    """The first `count` groups, `:`-separated, in lower-case hex."""
    var out = _hex(groups[0])
    for i in range(1, count):
        out += ":" + _hex(groups[i])
    return out^


def _hex(v: Int) -> String:
    """`v` (0 to 0xFFFF) in lower-case hex without leading zeros."""
    var out = String("")
    var shift = 12
    var started = False
    while shift >= 0:
        var d = (v >> shift) & 0xF
        if d != 0 or started or shift == 0:
            if d < 10:
                out += chr(48 + d)  # '0' to '9'
            else:
                out += chr(87 + d)  # 'a' to 'f'
            started = True
        shift -= 4
    return out^


def _hex_digit(c: UInt8) -> Int:
    if c >= UInt8(48) and c <= UInt8(57):
        return Int(c) - 48
    if c >= UInt8(97) and c <= UInt8(102):
        return Int(c) - 87
    if c >= UInt8(65) and c <= UInt8(70):
        return Int(c) - 55
    return -1


def _hextet(b: Span[UInt8, _], lo: Int, hi: Int) -> Int:
    """The value of 1 to 4 hex digits in `b[lo:hi]`, or -1."""
    if hi - lo < 1 or hi - lo > 4:
        return -1
    var v = 0
    for i in range(lo, hi):
        var d = _hex_digit(b[i])
        if d < 0:
            return -1
        v = v * 16 + d
    return v


def _ipv4(b: Span[UInt8, _], lo: Int, hi: Int) -> Int:
    """The 32-bit value of a dotted IPv4 address in `b[lo:hi]` (four decimal
    parts of 1 to 3 digits, each at most 255), or -1."""
    var value = 0
    var parts = 0
    var start = lo
    for i in range(lo, hi + 1):
        if i == hi or b[i] == UInt8(46):  # '.'
            if i - start < 1 or i - start > 3:
                return -1
            var part = 0
            for j in range(start, i):
                var c = b[j]
                if c < UInt8(48) or c > UInt8(57):
                    return -1
                part = part * 10 + Int(c) - 48
            if part > 255:
                return -1
            value = value * 256 + part
            parts += 1
            start = i + 1
    if parts != 4:
        return -1
    return value


def _pieces(
    b: Span[UInt8, _], lo: Int, hi: Int, ipv4_tail: Bool, mut out: List[Int]
) -> Bool:
    """Append the groups of the `:`-separated pieces in `b[lo:hi]` to `out`;
    an empty range has none. With `ipv4_tail`, the last piece may be a dotted
    IPv4 address (two groups). False when a piece is malformed."""
    if lo == hi:
        return True
    var start = lo
    for i in range(lo, hi + 1):
        if i == hi or b[i] == UInt8(58):  # ':'
            var dotted = False
            for j in range(start, i):
                if b[j] == UInt8(46):
                    dotted = True
            if dotted:
                if not ipv4_tail or i != hi:
                    return False
                var v4 = _ipv4(b, start, i)
                if v4 < 0:
                    return False
                out.append(v4 >> 16)
                out.append(v4 & 0xFFFF)
            else:
                var h = _hextet(b, start, i)
                if h < 0:
                    return False
                out.append(h)
            start = i + 1
    return True


def _ipv6(b: Span[UInt8, _], n: Int, mut groups: List[Int]) -> Bool:
    """Parse `b[0:n]` as RFC 4291 IPv6 text into eight groups."""
    var gap = -1
    for i in range(n - 1):
        if b[i] == UInt8(58) and b[i + 1] == UInt8(58):
            if gap >= 0:
                return False  # a second `::`
            gap = i
    if gap < 0:
        if not _pieces(b, 0, n, True, groups):
            return False
        return len(groups) == 8
    var left = List[Int]()
    var right = List[Int]()
    if not _pieces(b, 0, gap, False, left):
        return False
    if not _pieces(b, gap + 2, n, True, right):
        return False
    if len(left) + len(right) > 7:
        return False
    for g in left:
        groups.append(g)
    for _ in range(8 - len(left) - len(right)):
        groups.append(0)
    for g in right:
        groups.append(g)
    return True
