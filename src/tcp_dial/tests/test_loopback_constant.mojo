# =============================================================================
# test_loopback_constant.mojo
# =============================================================================
# ip_addr packs 127.0.0.1 with a constant of its own, so that it does not
# depend on async_rt. The address it gives for a loopback alias is handed to
# async_rt's sockets, so it must be async_rt's `inet_loopback_be()`, and
# `parse_ip_literal("localhost")` and `parse_sock_addr("127.0.0.1:0")` must
# give that value too.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from async_rt.reactor.socket_setup import inet_loopback_be
from ip_addr import parse_ip_literal, parse_sock_addr
from ip_addr.addr import _INET_LOOPBACK_BE


def test_the_loopback_constant_is_async_rts() raises:
    assert_equal(Int(_INET_LOOPBACK_BE), Int(inet_loopback_be()))


def test_the_loopback_alias_is_async_rts_loopback() raises:
    var ip = parse_ip_literal("localhost")
    assert_true(Bool(ip))
    assert_true(ip.value().is_ipv4())
    assert_equal(Int(ip.value().v4_be), Int(inet_loopback_be()))


def test_a_loopback_socket_address_is_async_rts_loopback() raises:
    var at = parse_sock_addr("127.0.0.1:0")
    assert_true(at.ip.is_ipv4())
    assert_equal(Int(at.ip.v4_be), Int(inet_loopback_be()))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
