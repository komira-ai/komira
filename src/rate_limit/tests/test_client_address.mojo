# =============================================================================
# test_client_address.mojo — the client address comes from the transport or
#   from the hop an operator-run proxy appended, never from a hop the client
#   wrote.
# =============================================================================
#
# Addresses are from the documentation ranges (RFC 5737, RFC 3849).
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from rate_limit import ClientAddress, RateLimitConfig, RateLimiter


comptime _T0: Int64 = 1_800_000_000_000_000


def test_negative_trusted_proxies_refused() raises:
    var refused = String("")
    try:
        _ = ClientAddress(-1)
    except e:
        refused = String(e)
    assert_equal(refused, "RateLimitError: trusted_proxies must be at least 0")
    assert_equal(ClientAddress(0).trusted_proxies(), 0)
    assert_equal(ClientAddress(2).trusted_proxies(), 2)


def test_no_proxy_uses_the_peer_and_ignores_the_header() raises:
    var source = ClientAddress(0)
    assert_equal(source.of("192.0.2.10", ""), "192.0.2.10")
    assert_equal(
        source.of("192.0.2.10", "198.51.100.1"),
        "192.0.2.10",
        "with no proxy in front, every hop is the client's own text",
    )


def test_one_proxy_uses_the_right_most_hop() raises:
    var source = ClientAddress(1)
    assert_equal(source.of("203.0.113.5", "192.0.2.10"), "192.0.2.10")
    assert_equal(
        source.of("203.0.113.5", "198.51.100.1, 203.0.113.9,192.0.2.10"),
        "192.0.2.10",
        "the hops the client wrote on the left are never read",
    )


def test_two_proxies_use_the_hop_the_outer_one_appended() raises:
    var source = ClientAddress(2)
    # The outer proxy appended the client's address, the inner one the outer
    # proxy's.
    assert_equal(
        source.of("203.0.113.6", "198.51.100.1, 192.0.2.10, 203.0.113.5"), "192.0.2.10"
    )
    assert_equal(source.of("203.0.113.6", "192.0.2.10, 203.0.113.5"), "192.0.2.10")


def test_fewer_hops_than_proxies_uses_the_peer() raises:
    assert_equal(ClientAddress(1).of("192.0.2.10", ""), "192.0.2.10")
    assert_equal(
        ClientAddress(2).of("192.0.2.10", "198.51.100.1"),
        "192.0.2.10",
        "a request that skipped a proxy has no trusted hop",
    )


def test_hops_are_trimmed_of_spaces_and_tabs() raises:
    var source = ClientAddress(1)
    assert_equal(source.of("203.0.113.5", "198.51.100.1 ,\t 2001:db8::1 \t"), "2001:db8::1")
    assert_equal(
        source.of("203.0.113.5", "198.51.100.1,"),
        "",
        "an empty right-most hop is the empty address, one shared bucket",
    )
    assert_equal(
        ClientAddress(2).of("203.0.113.5", " , 192.0.2.10"),
        "",
        "an empty hop still counts as a hop",
    )


def test_rotating_spoofed_hops_get_no_fresh_budget() raises:
    var source = ClientAddress(1)
    var limiter = RateLimiter(RateLimitConfig.defaults())
    # The same client sends 31 requests, each with a different made-up hop
    # in front of the one the proxy appended.
    for i in range(30):
        var header = "198.51.100." + String(i) + ", 192.0.2.10"
        assert_true(
            limiter.allow_address(source.of("203.0.113.5", header), _T0),
            "request " + String(i + 1) + " of 30",
        )
    assert_false(
        limiter.allow_address(source.of("203.0.113.5", "203.0.113.200, 192.0.2.10"), _T0),
        "the 31st is refused whatever hop the client puts first",
    )
    assert_false(
        limiter.allow_address(
            source.of("203.0.113.5", "192.0.2.10, 203.0.113.1, 192.0.2.10"), _T0
        ),
        "and whatever it puts in between",
    )


def main() raises:
    test_negative_trusted_proxies_refused()
    test_no_proxy_uses_the_peer_and_ignores_the_header()
    test_one_proxy_uses_the_right_most_hop()
    test_two_proxies_use_the_hop_the_outer_one_appended()
    test_fewer_hops_than_proxies_uses_the_peer()
    test_hops_are_trimmed_of_spaces_and_tabs()
    test_rotating_spoofed_hops_get_no_fresh_budget()
    print("PASS rate_limit test_client_address")
