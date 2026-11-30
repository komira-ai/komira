# =============================================================================
# test_client_address.mojo — the client address comes from the transport or
#   from the hop an operator-run proxy appended, never from a hop the client
#   wrote; and the operator's check of `trusted_proxies`.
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


# The operator's check: a request sent from 192.0.2.10 through an outer proxy
# 203.0.113.5 and an inner proxy 203.0.113.6, so the service's peer is the
# inner proxy and the header holds what the client wrote, the client's address
# and the outer proxy's.
comptime _CLIENT = "192.0.2.10"
comptime _PEER = "203.0.113.6"
comptime _HEADER = "198.51.100.1, 192.0.2.10, 203.0.113.5"


def test_check_passes_the_right_proxy_count() raises:
    assert_equal(ClientAddress(2).check(_PEER, _HEADER, _CLIENT), "")
    assert_equal(
        ClientAddress(0).check("192.0.2.10", "198.51.100.1", "192.0.2.10"),
        "",
        "no proxy, the peer is the client",
    )
    assert_equal(
        ClientAddress(1).check("203.0.113.5", "2001:DB8:0:1:0::7", "2001:db8:0:1::7"),
        "",
        "the client's address in another spelling",
    )
    assert_equal(
        ClientAddress(1).check("203.0.113.5", "::ffff:192.0.2.10", "192.0.2.10"),
        "",
        "and in its IPv4-mapped form",
    )


def test_check_tells_the_client_from_a_proxy_of_its_64() raises:
    # The test host and the proxy share a /64: counting the proxy would share
    # the client's budget key, yet every client would be counted as the proxy.
    assert_equal(
        ClientAddress(0).check("2001:db8:0:1::5", "2001:db8:0:1::7", "2001:db8:0:1::7"),
        "trusted_proxies is 0: a request from 2001:db8:0:1::7 is counted as"
        + " 2001:db8:0:1::5; set trusted_proxies to 1",
    )


def test_check_names_the_count_when_it_is_0_behind_a_proxy() raises:
    assert_equal(
        ClientAddress(0).check(_PEER, _HEADER, _CLIENT),
        "trusted_proxies is 0: a request from 192.0.2.10 is counted as"
        + " 203.0.113.6; set trusted_proxies to 2",
    )


def test_check_names_the_count_when_it_is_too_small() raises:
    assert_equal(
        ClientAddress(1).check(_PEER, _HEADER, _CLIENT),
        "trusted_proxies is 1: a request from 192.0.2.10 is counted as"
        + " 203.0.113.5; set trusted_proxies to 2",
    )


def test_check_names_the_count_when_it_is_too_large() raises:
    assert_equal(
        ClientAddress(3).check(_PEER, _HEADER, _CLIENT),
        "trusted_proxies is 3: a request from 192.0.2.10 is counted as"
        + " 198.51.100.1; set trusted_proxies to 2",
        "the client's own hop is answered",
    )
    assert_equal(
        ClientAddress(4).check(_PEER, _HEADER, _CLIENT),
        "trusted_proxies is 4: a request from 192.0.2.10 is counted as"
        + " 203.0.113.6; set trusted_proxies to 2",
        "fewer hops than proxies: the peer is answered",
    )


def test_check_names_0_when_the_client_is_the_peer() raises:
    assert_equal(
        ClientAddress(1).check("192.0.2.10", "198.51.100.1", "192.0.2.10"),
        "trusted_proxies is 1: a request from 192.0.2.10 is counted as"
        + " 198.51.100.1; set trusted_proxies to 0",
    )


def test_check_names_the_right_most_matching_hop() raises:
    assert_equal(
        ClientAddress(0).check(_PEER, "192.0.2.10, 192.0.2.10, 203.0.113.5", _CLIENT),
        "trusted_proxies is 0: a request from 192.0.2.10 is counted as"
        + " 203.0.113.6; set trusted_proxies to 2",
    )


def test_check_says_when_no_count_answers_the_client() raises:
    var text = (
        "trusted_proxies is 1: a request from 192.0.2.99 is counted as"
        + " 203.0.113.5; 192.0.2.99 is neither the peer nor an X-Forwarded-For"
        + " hop, so no trusted_proxies counts it: send the request from"
        + " 192.0.2.99 through every proxy in front of the service"
    )
    assert_equal(ClientAddress(1).check(_PEER, _HEADER, "192.0.2.99"), text)
    assert_equal(
        ClientAddress(1).check("203.0.113.6", "", "192.0.2.99"),
        "trusted_proxies is 1: a request from 192.0.2.99 is counted as"
        + " 203.0.113.6; 192.0.2.99 is neither the peer nor an X-Forwarded-For"
        + " hop, so no trusted_proxies counts it: send the request from"
        + " 192.0.2.99 through every proxy in front of the service",
        "no header at all",
    )


def main() raises:
    test_negative_trusted_proxies_refused()
    test_no_proxy_uses_the_peer_and_ignores_the_header()
    test_one_proxy_uses_the_right_most_hop()
    test_two_proxies_use_the_hop_the_outer_one_appended()
    test_fewer_hops_than_proxies_uses_the_peer()
    test_hops_are_trimmed_of_spaces_and_tabs()
    test_rotating_spoofed_hops_get_no_fresh_budget()
    test_check_passes_the_right_proxy_count()
    test_check_tells_the_client_from_a_proxy_of_its_64()
    test_check_names_the_count_when_it_is_0_behind_a_proxy()
    test_check_names_the_count_when_it_is_too_small()
    test_check_names_the_count_when_it_is_too_large()
    test_check_names_0_when_the_client_is_the_peer()
    test_check_names_the_right_most_matching_hop()
    test_check_says_when_no_count_answers_the_client()
    print("PASS rate_limit test_client_address")
