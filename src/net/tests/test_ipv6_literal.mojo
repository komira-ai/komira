# =============================================================================
# test_ipv6_literal.mojo
# =============================================================================
# IPv6 literals through `parse_ip_literal` and `resolve_host`: every text form
# RFC 4291 section 2.2 allows (eight groups, `::` at the start, middle or end,
# a trailing dotted IPv4, either letter case) gives its sixteen bytes, and the
# bracketed host of a URL (`[2001:db8::1]`) parses as the address inside the
# brackets. Hermetic: a literal never reaches getaddrinfo.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from net.dns import IpAddr, parse_ip_literal, resolve_host, resolve_host_be


def _bytes(*values: Int) -> List[Int]:
    """The expected sixteen bytes, in network order."""
    var out = List[Int]()
    for v in values:
        out.append(v)
    return out^


def _assert_v6(host: String, want: List[Int]) raises:
    """`parse_ip_literal(host)` is an IPv6 address with exactly `want`."""
    var got = parse_ip_literal(host)
    assert_true(Bool(got), "no address for '" + host + "'")
    var ip = got.value()
    assert_true(ip.is_ipv6(), "'" + host + "' is not IPv6")
    assert_false(ip.is_ipv4())
    assert_equal(len(want), 16)
    for i in range(16):
        assert_equal(Int(ip.v6[i]), want[i], "byte " + String(i) + " of '" + host + "'")


def test_loopback_and_unspecified() raises:
    """`::1` is fifteen zero bytes and a one; `::` is all zero."""
    _assert_v6("::1", _bytes(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
    _assert_v6("::", _bytes(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))


def test_eight_groups_without_compression() raises:
    """Eight groups of one to four hex digits, leading zeros allowed."""
    _assert_v6(
        "2001:0db8:0000:0000:0000:ff00:0042:8329",
        _bytes(0x20, 0x01, 0x0D, 0xB8, 0, 0, 0, 0, 0, 0, 0xFF, 0x00, 0x00, 0x42, 0x83, 0x29),
    )
    _assert_v6(
        "1:2:3:4:5:6:7:8",
        _bytes(0, 1, 0, 2, 0, 3, 0, 4, 0, 5, 0, 6, 0, 7, 0, 8),
    )


def test_compression_at_start_middle_and_end() raises:
    """`::` stands for the zero groups wherever it sits, down to one group."""
    _assert_v6(
        "2001:db8::1",
        _bytes(0x20, 0x01, 0x0D, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1),
    )
    _assert_v6(
        "fe80::",
        _bytes(0xFE, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0),
    )
    _assert_v6(
        "1:2:3:4:5:6:7::",
        _bytes(0, 1, 0, 2, 0, 3, 0, 4, 0, 5, 0, 6, 0, 7, 0, 0),
    )
    _assert_v6(
        "::2:3:4:5:6:7:8",
        _bytes(0, 0, 0, 2, 0, 3, 0, 4, 0, 5, 0, 6, 0, 7, 0, 8),
    )


def test_hex_digits_in_either_case() raises:
    """Upper- and lowercase hex digits give the same bytes."""
    var want = _bytes(0xAB, 0xCD, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xEF, 0x01)
    _assert_v6("abcd::ef01", want.copy())
    _assert_v6("ABCD::EF01", want.copy())
    _assert_v6("AbCd::eF01", want^)


def test_trailing_dotted_ipv4() raises:
    """A dotted IPv4 address may stand for the last two groups."""
    _assert_v6(
        "::ffff:192.0.2.10",
        _bytes(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF, 192, 0, 2, 10),
    )
    _assert_v6(
        "1:2:3:4:5:6:198.51.100.7",
        _bytes(0, 1, 0, 2, 0, 3, 0, 4, 0, 5, 0, 6, 198, 51, 100, 7),
    )
    _assert_v6(
        "::0.0.0.0",
        _bytes(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0),
    )


def test_bracketed_url_host() raises:
    """The host of a URL such as `https://[2001:db8::1]:8443/` keeps its
    brackets in a URL's authority; `parse_ip_literal` takes it as the address
    inside them."""
    _assert_v6(
        "[2001:db8::1]",
        _bytes(0x20, 0x01, 0x0D, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1),
    )
    _assert_v6("[::1]", _bytes(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))


def test_ipv4_literals_are_unchanged() raises:
    """An IPv4 literal is still IPv4, with no IPv6 bytes, and a DNS name is
    still `None`."""
    var v4 = parse_ip_literal("192.0.2.10")
    assert_true(Bool(v4))
    assert_true(v4.value().is_ipv4())
    assert_false(v4.value().is_ipv6())
    assert_equal(Int(v4.value().v4_be), 0x0A0200C0)
    for i in range(16):
        assert_equal(Int(v4.value().v6[i]), 0)
    assert_false(Bool(parse_ip_literal("db.example.com")))


def test_resolve_host_returns_the_v6_literal_as_its_target() raises:
    """`resolve_host` gives an IPv6 literal back as its one target, with the
    port, and never looks it up."""
    var targets = resolve_host("[2001:db8::7]", UInt16(8443))
    assert_equal(len(targets), 1)
    assert_equal(Int(targets[0].port), 8443)
    assert_true(targets[0].ip.is_ipv6())
    assert_equal(Int(targets[0].ip.v6[0]), 0x20)
    assert_equal(Int(targets[0].ip.v6[15]), 7)
    var bare = resolve_host("::1", UInt16(22))
    assert_equal(len(bare), 1)
    assert_equal(Int(bare[0].ip.v6[15]), 1)


def test_resolve_host_be_refuses_a_v6_literal() raises:
    """`resolve_host_be` returns an IPv4 address only, so an IPv6 literal is
    refused by name rather than handed back as some IPv4 address."""
    var message = String()
    try:
        _ = resolve_host_be("::1", UInt16(80))
    except e:
        message = String(e)
    assert_equal(
        message,
        "DnsError[NO_IPV4_RECORD]: host '::1' is an IPv6 address",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
