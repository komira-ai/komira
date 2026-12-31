# =============================================================================
# test_listen_dial.mojo
# =============================================================================
# `listen_tcp` and `dial_tcp` on loopback for both families: the listener
# binds `[::1]:0` (or `127.0.0.1:0`), a dial reaches it, and the accepted
# stream carries a byte each way.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from ip_addr import SockAddr, parse_sock_addr
from tcp_dial import dial_tcp, listen_tcp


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
