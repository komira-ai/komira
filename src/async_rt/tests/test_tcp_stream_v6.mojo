# =============================================================================
# test_tcp_stream_v6.mojo
# =============================================================================
# IPv6 TCP on the reactor: `sockaddr_in6_bytes` lays out a `sockaddr_in6`,
# `TcpListener.bind_v6` binds `[::1]:0` and reads its port back,
# `TcpStream.connect_v6` dials it, the listener accepts, and bytes cross both
# ways. A dial to a port no listener holds and a bind to a port in use are
# refused. All on loopback, port 0, no clock.
#
# The refused dial targets a port an accepted connection holds after its
# listener is closed, which Linux and macOS both answer with a reset; a
# socket bound but not listening is answered with a reset on Linux only
# (macOS drops the SYN), so it is not used.
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.socket_setup import (
    bind_inet6,
    getsockname_port,
    inet6_loopback,
    sockaddr_in6_bytes,
)
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.tcp_stream import TcpListener, TcpStream


def test_sockaddr_in6_layout() raises:
    """28 bytes: the family, the port in network order at 2, a zero flow
    label at 4, the address at 8 and a zero scope id at 24."""
    var addr = SIMD[DType.uint8, 16](0)
    for i in range(16):
        addr[i] = UInt8(0x10 + i)
    var sa = sockaddr_in6_bytes(addr, UInt16(0x1F90))
    assert_equal(len(sa), 28)
    comptime if CompilationTarget.is_macos():
        assert_equal(Int(sa[0]), 28)  # sin6_len
        assert_equal(Int(sa[1]), 30)  # AF_INET6
    else:
        assert_equal(Int(sa[0]), 10)  # AF_INET6, host order
        assert_equal(Int(sa[1]), 0)
    assert_equal(Int(sa[2]), 0x1F)
    assert_equal(Int(sa[3]), 0x90)
    for i in range(4, 8):
        assert_equal(Int(sa[i]), 0)
    for i in range(16):
        assert_equal(Int(sa[8 + i]), 0x10 + i)
    for i in range(24, 28):
        assert_equal(Int(sa[i]), 0)


def test_loopback_v6_is_colon_colon_one() raises:
    var lo = inet6_loopback()
    for i in range(15):
        assert_equal(Int(lo[i]), 0)
    assert_equal(Int(lo[15]), 1)


def test_bind_v6_accepts_a_v6_dial() raises:
    """`[::1]:0` binds, its port is read back, a dial to it is accepted, and
    a byte crosses each way."""
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var listener = TcpListener.bind_v6(
        inet6_loopback(), port=UInt16(0), backlog=Int32(4)
    )
    var port = listener.local_port()
    assert_true(port > UInt16(0))
    var client = TcpStream.connect_v6[NoopSink](reactor, inet6_loopback(), port)
    var server = listener.accept[NoopSink](reactor)

    var ping = List[UInt8](length=3, fill=UInt8(0x61))
    assert_equal(Int(client.write[NoopSink](reactor, Span(ping))), 3)
    var got = List[UInt8](length=8, fill=UInt8(0))
    assert_equal(Int(server.read[NoopSink](reactor, Span(got))), 3)
    assert_equal(Int(got[2]), 0x61)

    var pong = List[UInt8](length=1, fill=UInt8(0x62))
    assert_equal(Int(server.write[NoopSink](reactor, Span(pong))), 1)
    assert_equal(Int(client.read[NoopSink](reactor, Span(got))), 1)
    assert_equal(Int(got[0]), 0x62)
    _ = server^
    _ = client^
    _ = listener^
    _ = rt^


def test_bind_v6_to_a_port_in_use_is_refused() raises:
    """A second listener on a port a listener holds raises, and the first
    keeps its port."""
    var first = TcpListener.bind_v6(
        inet6_loopback(), port=UInt16(0), backlog=Int32(1)
    )
    var port = first.local_port()
    var message = String()
    try:
        _ = TcpListener.bind_v6(inet6_loopback(), port=port, backlog=Int32(1))
    except e:
        message = String(e)
    assert_equal(message, "bind() failed")
    assert_equal(Int(first.local_port()), Int(port))


def test_connect_v6_to_a_port_without_listener_is_refused() raises:
    """A dial to a loopback port that a connection holds but no listener
    does meets a reset and raises one of the two refusal messages, never a
    timeout; the connection holding the port still carries a byte after.

    The port is a listener's: a dial to it is accepted, then the listener is
    closed. The accepted end keeps the port bound for the whole test, so no
    other socket is handed it as an ephemeral port in between, and neither
    is this dial's own socket (a self-connect would succeed). With no
    listener and no connection with the dial's source and destination
    address and port, Linux and macOS both answer the SYN with a reset. A
    socket bound but not listening does not serve on both: Linux resets a
    SYN to it, but macOS drops the SYN and the dial waits out its whole
    timeout."""
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var listener = TcpListener.bind_v6(
        inet6_loopback(), port=UInt16(0), backlog=Int32(1)
    )
    var port = listener.local_port()
    assert_true(port > UInt16(0))
    var client = TcpStream.connect_v6[NoopSink](reactor, inet6_loopback(), port)
    var server = listener.accept[NoopSink](reactor)
    _ = listener^
    assert_equal(Int(getsockname_port(server.fd())), Int(port))

    var message = String()
    try:
        _ = TcpStream.connect_v6[NoopSink](reactor, inet6_loopback(), port)
    except e:
        message = String(e)
    # A reset ends the dial with one of two messages, by whether connect(2)
    # reported it at once or through SO_ERROR; never with a timeout.
    assert_true(
        message == "TcpStream.connect: connect() error"
        or message.startswith("TcpStream.connect: connect failed (errno="),
        "dial message: '" + message + "'",
    )

    var ping = List[UInt8](length=1, fill=UInt8(0x63))
    assert_equal(Int(client.write[NoopSink](reactor, Span(ping))), 1)
    var got = List[UInt8](length=4, fill=UInt8(0))
    assert_equal(Int(server.read[NoopSink](reactor, Span(got))), 1)
    assert_equal(Int(got[0]), 0x63)
    _ = server^
    _ = client^
    _ = rt^


def test_socket_setup_refuses_a_bad_descriptor() raises:
    """`bind_inet6` on a negative descriptor raises before any syscall."""
    var message = String()
    try:
        bind_inet6(Int32(-1), inet6_loopback(), UInt16(0))
    except e:
        message = String(e)
    assert_equal(message, "bind_inet6: bad fd")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
