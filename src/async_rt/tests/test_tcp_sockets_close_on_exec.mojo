# =============================================================================
# test_tcp_sockets_close_on_exec.mojo
# =============================================================================
#
# Every TCP socket async_rt makes or accepts is close-on-exec, so a program
# the process starts with exec inherits none of them: a child must not hold a
# server's port open after the server exits, nor keep a peer's connection
# alive. Each case reads FD_CLOEXEC with libc's `close_on_exec` (fcntl
# F_GETFD).
#
# The cases, one per place a TCP descriptor is born:
#   * `socket_tcp_nonblocking` (AF_INET) and `socket_tcp6_nonblocking`
#     (AF_INET6), the two sockets every TCP listener and client starts from;
#   * a `TcpListener.bind_loopback` listener, the `TcpStream.connect` client
#     and the connection `TcpListener.accept` takes from it (`try_io_accept`:
#     accept4 on Linux, accept on macOS);
#   * the same over IPv6 (`bind_v6`, `connect_v6`, `accept`);
#   * a `TcpListener.bind_reuseport` listener;
#   * a connection `TcpListener.try_accept` takes by hand, as the
#     work-stealing reactor's accept does.
#
# All sockets are on loopback with ports the kernel picks (port 0).
# =============================================================================

from std.testing import TestSuite, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.socket_io import try_io_connect
from async_rt.reactor.socket_setup import (
    close_fd,
    inet6_loopback,
    inet_loopback_be,
    sockaddr_in_bytes,
    socket_tcp6_nonblocking,
    socket_tcp_nonblocking,
    wait_readable,
)
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.tcp_stream import TcpListener, TcpStream
from libc.fd_calls import close_on_exec
from libc.owned_fd import OwnedFd


def test_an_ipv4_socket_is_close_on_exec() raises:
    var fd = socket_tcp_nonblocking()
    var cloexec = close_on_exec(fd)
    close_fd(fd)
    assert_true(cloexec, "socket_tcp_nonblocking: FD_CLOEXEC is not set")


def test_an_ipv6_socket_is_close_on_exec() raises:
    var fd = socket_tcp6_nonblocking()
    var cloexec = close_on_exec(fd)
    close_fd(fd)
    assert_true(cloexec, "socket_tcp6_nonblocking: FD_CLOEXEC is not set")


def test_an_ipv4_listener_client_and_accepted_stream_are_close_on_exec() raises:
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var listener = TcpListener.bind_loopback(UInt16(0), Int32(4))
    var client = TcpStream.connect[NoopSink](
        reactor, inet_loopback_be(), listener.local_port()
    )
    var server = listener.accept[NoopSink](reactor)
    assert_true(close_on_exec(listener.fd()), "listener")
    assert_true(close_on_exec(client.fd()), "client")
    assert_true(close_on_exec(server.fd()), "accepted stream")
    _ = server^
    _ = client^
    _ = listener^
    _ = rt^


def test_an_ipv6_listener_client_and_accepted_stream_are_close_on_exec() raises:
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var listener = TcpListener.bind_v6(
        inet6_loopback(), port=UInt16(0), backlog=Int32(4)
    )
    var client = TcpStream.connect_v6[NoopSink](
        reactor, inet6_loopback(), listener.local_port()
    )
    var server = listener.accept[NoopSink](reactor)
    assert_true(close_on_exec(listener.fd()), "listener")
    assert_true(close_on_exec(client.fd()), "client")
    assert_true(close_on_exec(server.fd()), "accepted stream")
    _ = server^
    _ = client^
    _ = listener^
    _ = rt^


def test_a_reuseport_listener_is_close_on_exec() raises:
    var listener = TcpListener.bind_reuseport(
        inet_loopback_be(), UInt16(0), Int32(4)
    )
    assert_true(close_on_exec(listener.fd()))
    _ = listener^


def test_a_connection_try_accept_takes_is_close_on_exec() raises:
    var listener = TcpListener.bind_loopback(UInt16(0), Int32(4))
    var client = OwnedFd(socket_tcp_nonblocking())
    var addr = sockaddr_in_bytes(inet_loopback_be(), listener.local_port())
    var dial = try_io_connect(client.raw(), Span[UInt8](addr))
    # A loopback connect completes at once or is in flight; either way the
    # connection is queued on the listener, so the wait below ends.
    assert_true(dial.is_ready() or dial.is_in_progress(), "connect failed")
    # The listener reads ready once the connection is queued on it; poll
    # waits for that, with no time limit, so the accept below finds it.
    assert_true(wait_readable(listener.fd(), Int32(-1), -1))
    var r = listener.try_accept()
    assert_true(r.is_ready(), "try_accept: no connection was queued")
    var accepted = Int32(Int(r.value()))
    var conn = OwnedFd(accepted)
    assert_true(close_on_exec(conn.raw()))
    _ = conn^
    _ = client^
    _ = listener^


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
