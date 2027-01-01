# =============================================================================
# test_ip_be_from_host_v6.mojo
# =============================================================================
# The dial address of a URL host (`_ip_be_from_host`) is IPv4 only. An IPv6
# literal now parses in `ip_addr`, so this path refuses it by name instead of
# dialling the zero IPv4 address an IPv6 `IpAddr` carries. IPv4 literals and
# the loopback alias are unchanged. Hermetic: literals never reach
# getaddrinfo.
# =============================================================================

from std.testing import TestSuite, assert_equal

from http_client.client import _ip_be_from_host


def _raised(host: String) -> String:
    """The message `_ip_be_from_host` raised for `host`, or "" if it
    returned."""
    try:
        _ = _ip_be_from_host(host, UInt16(443))
    except e:
        return String(e)
    return String("")


def test_v6_literal_is_refused_not_dialled_as_zero() raises:
    assert_equal(
        _raised("::1"),
        "DnsError[NO_IPV4_RECORD]: host '::1' is an IPv6 address",
    )
    assert_equal(
        _raised("[2001:db8::1]"),
        "DnsError[NO_IPV4_RECORD]: host '[2001:db8::1]' is an IPv6 address",
    )


def test_malformed_v6_literal_is_refused() raises:
    assert_equal(
        _raised("1::2::3"), "dns: malformed IPv6 literal '1::2::3'"
    )


def test_v4_literals_still_dial() raises:
    assert_equal(Int(_ip_be_from_host("192.0.2.10", UInt16(80))), 0x0A0200C0)
    assert_equal(Int(_ip_be_from_host("localhost", UInt16(80))), 0x0100007F)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
