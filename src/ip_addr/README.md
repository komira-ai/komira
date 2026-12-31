# ip_addr

IP addresses and socket addresses, as values and as text: the `IpAddr` and
`SockAddr` types that `async_rt`'s sockets take, an IPv4 or IPv6 literal read
from a host, and a socket address read from text. Nothing here makes a system
call, so every function is safe on any thread, a reactor thread included. A
host name is resolved by `host_resolve`; a listener or a dial is `tcp_dial`'s.
The package depends on nothing outside the standard library.

- `parse_ip_literal(host)` never calls the resolver. `""`, `localhost` and
  `127.0.0.1` are loopback; a dotted-quad IPv4 literal is parsed. A host
  with a `:`, or in brackets as a URL writes it (`[2001:db8::1]`), is an
  IPv6 literal: groups of one to four hex digits, at most one `::`, a
  dotted IPv4 tail allowed, no zone id (RFC 4291 section 2.2, as Rust's
  `Ipv6Addr` parser takes it). It returns `None` for any other host with a
  character other than a digit or a dot (a DNS name), and raises on a
  malformed literal (wrong number of octets, an empty octet before a dot,
  an octet over 255, an IPv6 literal that does not parse). One trailing dot
  after four octets is accepted: `192.0.2.10.` parses as `192.0.2.10`.
- `IpAddr` holds the family (`AF_INET`, 2, or `AF_INET6`, the platform's
  value) and the address: `v4_be` in network byte order for IPv4 (the first
  octet is the lowest byte of the `UInt32`), `v6` (16 bytes, network order)
  for IPv6; `is_ipv4()` and `is_ipv6()` say which. `IpAddr(family, v4_be)`
  builds an IPv4 one and `IpAddr.from_v6(bytes)` an IPv6 one.
- `SockAddr(ip, port)` pairs an address with a port in host byte order.
- `parse_sock_addr(text)` reads `A.B.C.D:PORT` or `[IPV6]:PORT`, the
  grammar of Rust's `SocketAddr`: strict decimal octets, a bracketed IPv6
  address, a port of 0 to 65535, no host name. It raises
  `net: malformed socket address '<text>'` on anything else.

## Examples

Literals parse without any lookup; a DNS name is `None` from the literal
path:

```mojo module
from std.testing import assert_equal, assert_false, assert_raises, assert_true
from ip_addr import IpAddr, parse_ip_literal


def main() raises:
    var ip = parse_ip_literal("192.0.2.10")
    assert_true(ip.__bool__())
    assert_true(ip.value().is_ipv4())
    assert_equal(ip.value().family, 2)
    assert_equal(ip.value().v4_be, 0x0A0200C0)  # bytes 192, 0, 2, 10 in memory order

    assert_equal(parse_ip_literal("localhost").value().v4_be, 0x0100007F)
    assert_equal(parse_ip_literal("").value().v4_be, 0x0100007F)
    assert_false(parse_ip_literal("db.example.com").__bool__())  # needs DNS

    with assert_raises():
        _ = parse_ip_literal("192.0.2")  # three octets
    with assert_raises():
        _ = parse_ip_literal("192.0.2.256")  # octet out of range
    with assert_raises():
        _ = parse_ip_literal("192..2.10")  # empty octet
    assert_equal(parse_ip_literal("192.0.2.10.").value().v4_be, 0x0A0200C0)  # trailing dot
```

An IPv6 literal parses bare or in a URL's brackets; one that does not parse
is refused. `IpAddr.from_v6` builds the same value from its 16 bytes:

```mojo module
from std.testing import assert_equal, assert_false, assert_raises, assert_true
from ip_addr import IpAddr, parse_ip_literal


def main() raises:
    var v6 = parse_ip_literal("[2001:db8::1]").value()
    assert_true(v6.is_ipv6())
    assert_equal(Int(v6.v6[0]), 0x20)
    assert_equal(Int(v6.v6[15]), 1)
    assert_equal(Int(parse_ip_literal("::ffff:192.0.2.10").value().v6[12]), 192)

    var bytes = SIMD[DType.uint8, 16](0)
    bytes[0] = 0x20
    bytes[1] = 0x01
    bytes[2] = 0x0D
    bytes[3] = 0xB8
    bytes[15] = 1
    var built = IpAddr.from_v6(bytes)
    assert_true(built.is_ipv6())
    assert_false(built.is_ipv4())
    assert_equal(built.family, v6.family)
    for i in range(16):
        assert_equal(Int(built.v6[i]), Int(v6.v6[i]))  # same as "[2001:db8::1]"
    assert_equal(built.v4_be, 0)

    with assert_raises():
        _ = parse_ip_literal("1::2::3")  # two `::`
    with assert_raises():
        _ = parse_ip_literal("fe80::1%eth0")  # a zone id
```

A socket address in text, of either family; an IPv6 address needs its
brackets, and a host name is not a socket address. `SockAddr` is built from
its parts the same way:

```mojo module
from std.testing import assert_equal, assert_raises, assert_true
from ip_addr import IpAddr, SockAddr, parse_sock_addr


def main() raises:
    var v6 = parse_sock_addr("[::1]:8443")
    assert_true(v6.ip.is_ipv6())
    assert_equal(Int(v6.ip.v6[15]), 1)
    assert_equal(Int(v6.port), 8443)

    var v4 = parse_sock_addr("192.0.2.10:5432")
    assert_true(v4.ip.is_ipv4())
    assert_equal(v4.ip.v4_be, 0x0A0200C0)
    assert_equal(Int(v4.port), 5432)

    var built = SockAddr(IpAddr(2, 0x0A0200C0), 5432)
    assert_equal(built.ip.v4_be, v4.ip.v4_be)
    assert_equal(built.port, v4.port)

    with assert_raises():
        _ = parse_sock_addr("::1:80")  # an IPv6 address needs its brackets
    with assert_raises():
        _ = parse_sock_addr("localhost:80")  # no host names
    with assert_raises():
        _ = parse_sock_addr("[::1]:65536")  # port out of range
```
