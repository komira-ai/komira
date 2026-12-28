# =============================================================================
# test_sock_addr.mojo
# =============================================================================
# `parse_sock_addr`: the text of a listen or dial address, `A.B.C.D:PORT` or
# `[IPV6]:PORT`, as Rust's `SocketAddr` parser takes it. An IPv6 address has
# brackets; the port is 0 to 65535; there is no host name and no default
# port. Then `listen_tcp` and `dial_tcp` on loopback for both families: the
# listener binds `[::1]:0` (or `127.0.0.1:0`), a dial reaches it, and the
# accepted stream carries a byte each way.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from net.dns import SockAddr
from net.tcp import dial_tcp, listen_tcp, parse_sock_addr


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


def _round_trip(text: String) raises:
    """Bind `text` (port 0), dial the port the kernel chose at the same
    address, accept, and carry one byte each way."""
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var listen_at = parse_sock_addr(text)
    var listener = listen_tcp(listen_at, backlog=Int32(4))
    var port = listener.local_port()
    assert_true(port > UInt16(0))
    var client = dial_tcp[NoopSink](reactor, SockAddr(listen_at.ip, port))
    var server = listener.accept[NoopSink](reactor)

    var ping = List[UInt8](length=1, fill=UInt8(0x70))
    assert_equal(Int(client.write[NoopSink](reactor, Span(ping))), 1)
    var got = List[UInt8](length=4, fill=UInt8(0))
    assert_equal(Int(server.read[NoopSink](reactor, Span(got))), 1)
    assert_equal(Int(got[0]), 0x70)

    var pong = List[UInt8](length=1, fill=UInt8(0x71))
    assert_equal(Int(server.write[NoopSink](reactor, Span(pong))), 1)
    assert_equal(Int(client.read[NoopSink](reactor, Span(got))), 1)
    assert_equal(Int(got[0]), 0x71)
    _ = server^
    _ = client^
    _ = listener^
    _ = rt^


def test_v6_loopback_listen_dial_accept() raises:
    """`[::1]:0` binds on IPv6 loopback, and a dial to its port is accepted."""
    _round_trip("[::1]:0")


def test_v4_loopback_listen_dial_accept() raises:
    """The same calls take an IPv4 address."""
    _round_trip("127.0.0.1:0")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
