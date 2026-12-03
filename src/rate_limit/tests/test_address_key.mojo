# =============================================================================
# test_address_key.mojo — the keys a client address is counted under: an
#   IPv6 address by its /64 and its /48, an IPv4-mapped address by its IPv4
#   form, anything else as given.
# =============================================================================
#
# Addresses are from the documentation ranges (RFC 5737, RFC 3849) and the
# special-purpose IPv6 prefixes (RFC 4291, RFC 6052).
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from rate_limit import (
    FixedWindow,
    RateLimitConfig,
    RateLimiter,
    address_key,
    network_key,
)


comptime _T0: Int64 = 1_800_000_000_000_000
comptime _MINUTE: Int64 = 60_000_000


def _limiter(address: Int, network: Int, pair: Int) raises -> RateLimiter:
    """The given per-address, per-network and per-pair budgets per minute; an
    email budget no test here reaches."""
    return RateLimiter(
        RateLimitConfig(
            address=FixedWindow(address, _MINUTE),
            network=FixedWindow(network, _MINUTE),
            address_email=FixedWindow(pair, _MINUTE),
            email=FixedWindow(1000, _MINUTE),
            max_keys=100,
        )
    )


def test_ipv4_and_other_text_kept_as_given() raises:
    assert_equal(address_key("192.0.2.10"), "192.0.2.10")
    assert_equal(address_key(""), "")
    assert_equal(address_key("unix-socket"), "unix-socket")


def test_ipv6_counted_by_its_64() raises:
    assert_equal(address_key("2001:db8:0:1:aaaa::1"), "2001:db8:0:1::/64")
    assert_equal(
        address_key("2001:DB8:0000:0001:FFFF:0:0:2"),
        "2001:db8:0:1::/64",
        "eight groups, upper case and leading zeros give the same key",
    )
    assert_equal(address_key("2001:db8:abcd:12::"), "2001:db8:abcd:12::/64")
    assert_equal(address_key("1:2:3:4:5:6:7::"), "1:2:3:4::/64")
    assert_equal(address_key("::"), "0:0:0:0::/64")
    assert_equal(address_key("::1"), "0:0:0:0::/64")
    assert_equal(address_key("64:ff9b::192.0.2.10"), "64:ff9b:0:0::/64")


def test_zone_identifier_dropped() raises:
    assert_equal(address_key("fe80::1%eth0"), "fe80:0:0:0::/64")
    assert_equal(address_key("fe80::2%a%b"), "fe80:0:0:0::/64", "from the first %")


def test_ipv4_mapped_counted_as_ipv4() raises:
    assert_equal(address_key("::ffff:192.0.2.10"), "192.0.2.10")
    assert_equal(address_key("::FFFF:c000:20a"), "192.0.2.10", "the hex form")
    assert_equal(address_key("0:0:0:0:0:ffff:192.0.2.10"), "192.0.2.10")
    assert_equal(
        address_key("1::ffff:192.0.2.10"),
        "1:0:0:0::/64",
        "a non-zero first group is not a mapped address",
    )
    assert_equal(
        address_key("::ffff:1:192.0.2.10"),
        "0:0:0:0::/64",
        "nor is a sixth group other than ffff",
    )


def test_text_that_is_not_ipv6_kept_as_given() raises:
    for text in [
        "1::2::3",  # two `::`
        "1:2:3:4:5:6:7",  # seven groups
        "1:2:3:4:5:6:7:8:9",  # nine groups
        "1:2:3:4:5:6:7:g",  # not a hex digit, no gap
        "1:2:3:4::5:6:7:8",  # eight groups and a `::`
        ":::",  # an empty group
        ":1::",  # an empty first group
        "12345::",  # five hex digits
        "g::",  # not a hex digit
        "::g",  # not a hex digit after the gap
        "192.0.2.1::",  # a dotted part before the gap
        "::192.0.2.1:5",  # a dotted part not last
        "::192.0.2",  # three dotted parts
        "::192..2.1",  # an empty dotted part
        "::192.0.2.1234",  # four digits
        "::192.0.2.256",  # over 255
        "::192.0.2.a",  # not a digit
    ]:
        assert_equal(address_key(text), String(text), "kept: " + text)


def test_ipv6_network_is_its_48() raises:
    assert_equal(network_key("2001:db8:1:aaaa::1"), "2001:db8:1::/48")
    assert_equal(
        network_key("2001:DB8:0001:FFFF:0:0:0:2"),
        "2001:db8:1::/48",
        "eight groups, upper case and leading zeros give the same key",
    )
    assert_equal(network_key("2001:db8:1:2:3:4:5:6"), "2001:db8:1::/48")
    assert_equal(network_key("::"), "0:0:0::/48")
    assert_equal(network_key("fe80::1%eth0"), "fe80:0:0::/48", "zone dropped")
    assert_equal(
        network_key("1::ffff:192.0.2.10"),
        "1:0:0::/48",
        "an address that is not mapped has a /48",
    )


def test_other_addresses_are_their_own_network() raises:
    for text in [
        "",
        "192.0.2.10",
        "1::2::3",
        "unix-socket",
    ]:
        assert_equal(network_key(text), String(text), "kept: " + text)
    assert_equal(network_key("::ffff:192.0.2.10"), "192.0.2.10", "mapped")
    assert_equal(network_key("::FFFF:c000:20a"), "192.0.2.10", "mapped, hex")


def test_addresses_of_one_64_share_one_budget() raises:
    var limiter = _limiter(2, 100, 1)
    assert_true(limiter.allow_address("2001:db8:0:1::1", _T0), "first /128")
    assert_true(limiter.allow_address("2001:db8:0:1:ffff::2", _T0), "second /128")
    assert_false(
        limiter.allow_address("2001:db8:0:1:1234:5678:9abc:def0", _T0),
        "a third address of the same /64 is over the budget of two",
    )
    assert_true(limiter.allow_address("2001:db8:0:2::1", _T0), "another /64")


def test_pair_budget_counts_by_64() raises:
    var limiter = _limiter(100, 100, 1)
    assert_true(
        limiter.allow_address_and_email("2001:db8:0:1::1", "p@mail.example", _T0),
        "the pair budget counts by /64 too",
    )
    assert_false(
        limiter.allow_address_and_email("2001:db8:0:1::99", "p@mail.example", _T0),
        "another address of that /64 shares it",
    )
    assert_true(
        limiter.allow_address_and_email("2001:db8:0:2::1", "p@mail.example", _T0),
        "another /64 of the same /48 has its own pair budget",
    )


def test_addresses_of_one_48_share_the_network_budget() raises:
    var limiter = _limiter(100, 3, 100)
    for i in range(3):
        assert_true(
            limiter.allow_address("2001:db8:1:" + String(i) + "::1", _T0),
            "/64 " + String(i + 1) + " of the /48",
        )
    assert_false(
        limiter.allow_address("2001:db8:1:ffff::1", _T0),
        "a fourth /64 of the same /48 is over the network budget of three",
    )
    assert_false(
        limiter.allow_address("2001:db8:1:0::1", _T0),
        "and so is a /64 that had a request allowed",
    )
    assert_true(limiter.allow_address("2001:db8:2::1", _T0), "another /48")
    assert_true(
        limiter.allow_address("2001:db8:1:0::1", _T0 + _MINUTE),
        "the network budget resets with its window",
    )


def test_ipv4_has_no_network_budget() raises:
    var limiter = _limiter(2, 1, 100)
    for i in range(4):
        assert_true(
            limiter.allow_address("192.0.2." + String(i), _T0),
            "IPv4 address " + String(i + 1) + " is charged only to itself",
        )
    assert_true(limiter.allow_address("::ffff:192.0.2.0", _T0), "a mapped one")
    assert_false(
        limiter.allow_address("192.0.2.0", _T0),
        "the mapped address shares the plain one's own budget of two",
    )


def test_mapped_and_plain_ipv4_share_one_budget() raises:
    var limiter = _limiter(1, 100, 1)
    assert_true(limiter.allow_address("192.0.2.10", _T0), "plain")
    assert_false(limiter.allow_address("::ffff:192.0.2.10", _T0), "mapped")
    assert_false(limiter.allow_address("::ffff:c000:20a", _T0), "mapped, hex")


def main() raises:
    test_ipv4_and_other_text_kept_as_given()
    test_ipv6_counted_by_its_64()
    test_zone_identifier_dropped()
    test_ipv4_mapped_counted_as_ipv4()
    test_text_that_is_not_ipv6_kept_as_given()
    test_ipv6_network_is_its_48()
    test_other_addresses_are_their_own_network()
    test_addresses_of_one_64_share_one_budget()
    test_pair_budget_counts_by_64()
    test_addresses_of_one_48_share_the_network_budget()
    test_ipv4_has_no_network_budget()
    test_mapped_and_plain_ipv4_share_one_budget()
    print("PASS rate_limit test_address_key")
