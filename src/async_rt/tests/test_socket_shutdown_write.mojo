# =============================================================================
# test_socket_shutdown_write.mojo -- shutdown_write over a loopback TCP pair
# (port 0)
# =============================================================================
#
# What each test holds:
# - test_the_peer_reads_an_end_of_stream_after_what_was_sent: bytes sent
#   before the shutdown are read first, then the peer reads an end of stream
#   (a read of 0).
# - test_the_shut_end_still_reads: the end that shut its sending side still
#   reads what the peer sends afterwards, and the peer can still write to it.
#   Catches a shim that shuts both sides (SHUT_RDWR) or the reading side.
# - test_a_bad_fd_is_refused: a closed fd raises with EBADF, by the exact
#   message, instead of passing silently.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.socket_io import try_recv, try_send
from async_rt.reactor.socket_setup import (
    close_fd,
    shutdown_write,
    socket_tcp_nonblocking,
    wait_readable,
)
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.tcp_stream import TcpListener, TcpStream


def _tcp_pair() raises -> Tuple[Int32, Int32]:
    """A connected loopback TCP pair on a kernel-chosen port, both ends
    non-blocking: (accepted end, connecting end). The caller closes both."""
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var listener = TcpListener.bind_loopback(port=UInt16(0), backlog=Int32(1))
    var client = TcpStream.connect_loopback[NoopSink](
        reactor, listener.local_port()
    )
    var server = listener.accept[NoopSink](reactor)
    var pair = (server.release_fd(), client.release_fd())
    _ = rt^
    return pair


def _send(fd: Int32, byte: UInt8) raises:
    var b = List[UInt8](length=1, fill=byte)
    assert_equal(try_send(fd, Span(b)), Int64(1))


def _recv(fd: Int32) raises -> Int64:
    """Waits until `fd` is readable, then reads into a 16-byte buffer:
    the bytes read, 0 at the end of the stream."""
    assert_true(wait_readable(fd, Int32(-1), -1))
    var buf = List[UInt8](length=16, fill=UInt8(0))
    return try_recv(fd, Span(buf))


def test_the_peer_reads_an_end_of_stream_after_what_was_sent() raises:
    var p = _tcp_pair()
    _send(p[1], UInt8(120))
    shutdown_write(p[1])
    assert_equal(_recv(p[0]), Int64(1))
    assert_equal(_recv(p[0]), Int64(0))
    close_fd(p[0])
    close_fd(p[1])


def test_the_shut_end_still_reads() raises:
    var p = _tcp_pair()
    shutdown_write(p[1])
    assert_equal(_recv(p[0]), Int64(0))
    assert_false(wait_readable(p[1], Int32(-1), 0))  # nothing sent to it yet
    _send(p[0], UInt8(121))
    assert_equal(_recv(p[1]), Int64(1))
    close_fd(p[0])
    close_fd(p[1])


def test_a_bad_fd_is_refused() raises:
    var fd = socket_tcp_nonblocking()
    close_fd(fd)
    var message = String()
    try:
        shutdown_write(fd)
    except e:
        message = String(e)
    assert_equal(message, "shutdown_write failed (errno 9)")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
