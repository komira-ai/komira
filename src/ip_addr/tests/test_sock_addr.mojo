# =============================================================================
# test_sock_addr.mojo
# =============================================================================
# `parse_sock_addr`: the text of a listen or dial address, `A.B.C.D:PORT` or
# `[IPV6]:PORT`, as Rust's `SocketAddr` parser takes it. An IPv6 address has
# brackets; the port is 0 to 65535; there is no host name and no default
# port.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from ip_addr import parse_sock_addr


def _raised(text: String) -> String:
    """The message parse_sock_addr raised for `text`, or "" if it returned."""
    try:
        _ = parse_sock_addr(text)
    except e:
        return String(e)
    return String("")


def _assert_refused(text: String) raises:
    assert_equal(
        _raised(text), "net: malformed socket address '" + text + "'"
    )


def test_v6_with_port() raises:
    var a = parse_sock_addr("[::1]:0")
    assert_true(a.ip.is_ipv6())
    assert_equal(Int(a.port), 0)
    for i in range(15):
        assert_equal(Int(a.ip.v6[i]), 0)
    assert_equal(Int(a.ip.v6[15]), 1)
    var b = parse_sock_addr("[2001:db8::1]:65535")
    assert_equal(Int(b.port), 65535)
    assert_equal(Int(b.ip.v6[0]), 0x20)
    assert_equal(Int(b.ip.v6[1]), 0x01)
    assert_equal(Int(b.ip.v6[15]), 1)
    var c = parse_sock_addr("[::]:8443")
    assert_true(c.ip.is_ipv6())
    assert_equal(Int(c.port), 8443)


def test_v4_with_port() raises:
    var a = parse_sock_addr("127.0.0.1:8080")
    assert_true(a.ip.is_ipv4())
    assert_equal(Int(a.ip.v4_be), 0x0100007F)
    assert_equal(Int(a.port), 8080)
    var b = parse_sock_addr("0.0.0.0:1")
    assert_equal(Int(b.ip.v4_be), 0)
    assert_equal(Int(b.port), 1)


def test_port_digits() raises:
    """A port is decimal digits; leading zeros are allowed, as Rust's parser
    allows them."""
    assert_equal(Int(parse_sock_addr("[::1]:00080").port), 80)
    _assert_refused("[::1]:65536")
    _assert_refused("[::1]:99999999999999999999")
    _assert_refused("[::1]:")
    _assert_refused("[::1]:-1")
    _assert_refused("[::1]:+1")
    _assert_refused("[::1]:8x")
    _assert_refused("127.0.0.1:")
    _assert_refused("127.0.0.1:0x50")


def test_missing_or_misplaced_parts() raises:
    """No port, no brackets round an IPv6 address, a host name, or a
    malformed address in either family."""
    _assert_refused("")
    _assert_refused("[::1]")
    _assert_refused("::1")
    _assert_refused("::1:80")
    _assert_refused("[::1]80")
    _assert_refused("[::1")
    _assert_refused("[::1:80")
    _assert_refused("127.0.0.1")
    _assert_refused("localhost:80")
    _assert_refused(":80")
    _assert_refused("[]:80")
    _assert_refused("[127.0.0.1]:80")
    _assert_refused("[::g]:80")
    _assert_refused("[fe80::1%2]:80")
    _assert_refused("127.0.0.256:80")
    _assert_refused("127.0.0:80")
    _assert_refused("127.0.0.01:80")
    _assert_refused("127.0.0.1.:80")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
