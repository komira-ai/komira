# =============================================================================
# test_ipv6_literal_resolve.mojo
# =============================================================================
# IPv6 literals through `resolve_host` and `resolve_host_be`: a literal is
# its own one target and never reaches getaddrinfo, `resolve_host_be` refuses
# one by name, and a malformed one is refused with the parser's message.
# Hermetic: nothing here calls getaddrinfo.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from host_resolve import resolve_host, resolve_host_be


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


def test_resolve_host_refuses_before_any_lookup() raises:
    """`resolve_host` refuses a malformed IPv6 literal with the parser's
    message rather than the resolver's."""
    var message = String()
    try:
        _ = resolve_host("2001:db8::g", UInt16(443))
    except e:
        message = String(e)
    assert_equal(message, "dns: malformed IPv6 literal '2001:db8::g'")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
