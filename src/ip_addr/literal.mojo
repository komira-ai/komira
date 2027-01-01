# =============================================================================
# ip_addr.literal — IP addresses and socket addresses read from text
# =============================================================================
# `parse_ip_literal` reads a host that is an IP literal (or a loopback alias)
# and says when a host is not one, so its caller knows it needs a lookup.
# `parse_sock_addr` reads the text of a listen or dial address. Neither ever
# calls the resolver or any other system call: they are safe on every thread,
# a reactor thread included.
# =============================================================================

from std.collections import Optional

from .addr import _AF_INET, _INET_LOOPBACK_BE, IpAddr, SockAddr
from .ip_text import _parse_ipv4_strict, _parse_ipv6_octets, _parse_port


def parse_ip_literal(host: String) raises -> Optional[IpAddr]:
    """IP-LITERAL FAST PATH. Returns Some(IpAddr) if `host` is a loopback alias
    ("", "localhost", "127.0.0.1"), a dotted-quad IPv4 literal, or an IPv6
    literal, bare (`2001:db8::1`) or in the brackets of a URL's host
    (`[2001:db8::1]`); None if `host` is NOT an IP literal (i.e. it needs
    DNS). Raises only on a *malformed* literal (octet > 255, wrong dot count,
    empty octet between dots; for IPv6, any text with a `:` or a leading `[`
    that is not an RFC 4291 address in the grammar `ip_addr.ip_text`
    describes, a zone id included).

    NEVER calls getaddrinfo. Allocation-light and reactor-safe everywhere.

    A "literal" here means: every character is a digit or a dot (IPv4), or the
    host has a `:` or starts with `[` (IPv6; so `host:port` text raises as a
    malformed IPv6 literal rather than reaching getaddrinfo). Loopback
    aliases ("" / "localhost") short-circuit to 127.0.0.1 (kept for parity with
    pg's pre-DNS behavior + zero-dependency tests — KEEP). Any other host
    containing a non-digit-non-dot character (e.g. a DNS name like
    `postgres.example.svc.cluster.local`) returns None → caller falls through to
    getaddrinfo. The old pg code RAISED on such names; this returns None."""
    # Loopback aliases — exact-match shortcut.
    if (
        len(host.as_bytes()) == 0
        or host == String("localhost")
        or host == String("127.0.0.1")
    ):
        return Optional[IpAddr](IpAddr(_AF_INET, _INET_LOOPBACK_BE))

    var b = host.as_bytes()
    # IPv6: a leading `[` or any `:` (never part of a DNS name) claims an
    # IPv6 literal, so one that does not parse RAISES, as a malformed IPv4
    # literal does.
    var n = len(b)
    var v6_start = 0
    var v6_end = n
    var claims_v6 = n > 0 and b[0] == UInt8(ord("["))
    if claims_v6:
        v6_start = 1
        if n >= 2 and b[n - 1] == UInt8(ord("]")):
            v6_end = n - 1
        else:
            v6_end = 0  # no closing bracket: an empty range, refused below
    else:
        for i in range(n):
            if b[i] == UInt8(ord(":")):
                claims_v6 = True
                break
    if claims_v6:
        var v6 = _parse_ipv6_octets(b, v6_start, v6_end)
        if not v6:
            raise Error("dns: malformed IPv6 literal '" + host + "'")
        return Optional[IpAddr](IpAddr.from_v6(v6.value()))

    # Classify: is every char digit-or-dot? If any other char appears, this is
    # NOT an IP literal → needs DNS → return None (NOT a raise).
    for i in range(len(b)):
        var ch = b[i]
        var is_digit = ch >= UInt8(ord("0")) and ch <= UInt8(ord("9"))
        var is_dot = ch == UInt8(ord("."))
        if not (is_digit or is_dot):
            return Optional[IpAddr]()  # None — needs DNS

    # Every char is digit-or-dot: it CLAIMS to be a dotted-quad literal, so a
    # malformed one RAISES (matches pg's old behavior exactly).
    var parts = List[Int]()
    var cur = 0
    var seen_digit = False
    for i in range(len(b)):
        var ch = b[i]
        if ch == UInt8(ord(".")):
            if not seen_digit:
                raise Error("dns: malformed IP literal '" + host + "'")
            parts.append(cur)
            cur = 0
            seen_digit = False
        else:
            cur = cur * 10 + Int(ch) - ord("0")
            seen_digit = True
    if seen_digit:
        parts.append(cur)
    if len(parts) != 4:
        raise Error("dns: malformed IPv4 literal '" + host + "'")
    for i in range(4):
        if parts[i] < 0 or parts[i] > 255:
            raise Error("dns: IPv4 octet out of range in '" + host + "'")
    # Network byte order: octet[0] is the high octet on the wire (big-endian);
    # _INET_LOOPBACK_BE is 0x0100007F for 127.0.0.1, i.e. octets packed
    # little-end-first into the UInt32 so byte[0]==a. Match that packing exactly
    # (parity with pg's _resolve_host_be:137 and sockaddr_in_bytes).
    var packed = (
        UInt32(parts[0])
        | (UInt32(parts[1]) << 8)
        | (UInt32(parts[2]) << 16)
        | (UInt32(parts[3]) << 24)
    )
    return Optional[IpAddr](IpAddr(_AF_INET, packed))


def parse_sock_addr(text: String) raises -> SockAddr:
    """The socket address `text` names: `A.B.C.D:PORT` (four decimal octets
    without leading zeros) or `[IPV6]:PORT` (an RFC 4291 address in
    brackets, no zone id), with a port of 0 to 65535. This is the grammar
    Rust's `SocketAddr` parser takes; no host name, no default port.

    Raises `net: malformed socket address '<text>'` on anything else."""
    var b = text.as_bytes()
    var n = len(b)
    if n > 0 and b[0] == UInt8(ord("[")):
        var close = -1
        for i in range(1, n):
            if b[i] == UInt8(ord("]")):
                close = i
                break
        if close > 0 and close + 1 < n and b[close + 1] == UInt8(ord(":")):
            var v6 = _parse_ipv6_octets(b, 1, close)
            var port = _parse_port(b, close + 2, n)
            if v6 and port >= 0:
                return SockAddr(IpAddr.from_v6(v6.value()), UInt16(port))
    else:
        var colon = -1
        for i in range(n):
            if b[i] == UInt8(ord(":")):
                colon = i
        if colon > 0:
            var v4 = _parse_ipv4_strict(b, 0, colon)
            var port = _parse_port(b, colon + 1, n)
            if v4 >= 0 and port >= 0:
                return SockAddr(IpAddr(_AF_INET, UInt32(v4)), UInt16(port))
    raise Error("net: malformed socket address '" + text + "'")
