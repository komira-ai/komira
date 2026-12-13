# The predicates by which `connect_to_listener` (tls_io.mojo) reads a
# retried non-blocking connect's errno (async_rt's socket_io) recognise the
# platform's own values: each is taken here from real sockets on 127.0.0.1 on
# the platform the test runs on (linux x86_64 in the pull request's check,
# darwin-arm64 in release-macos.yml's build of //release:darwin_src_libs),
# never from one platform's table.
#
#   connected    a connect of a socket the listener has accepted reports
#                EISCONN (neither a refusal nor a connect under way), and the
#                socket has no pending error, which tls_io reads as connected;
#   refused      a connect to a port whose listener was closed ends in
#                ECONNREFUSED: Linux reports it to the retried connect, macOS
#                answers that connect with EISCONN and holds the refusal as
#                the socket's pending error (SO_ERROR); tls_io reads both as
#                a refusal;
#   in progress  EALREADY, a connect still under way, which no hermetic
#                loopback connect can be held in, is read as such at the
#                platform's value (Linux 114, macOS 37), and the other
#                platform's value is not.

from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_false, assert_true

from async_rt.reactor.socket_io import (
    errno_is_already_connecting,
    errno_is_connected,
    errno_is_connection_refused,
    try_io_accept,
    try_io_connect,
)
from async_rt.reactor.socket_setup import (
    get_so_error,
    inet_loopback_be,
    sockaddr_in_bytes,
    socket_tcp_nonblocking,
)
from komira_tls_interop_e2e import (
    START_HANG_GUARD_MS,
    Socket,
    deadline_after_ms,
    listen_loopback,
    local_port,
    past,
    tick,
)


def _accept_one(listener: Socket) raises -> Socket:
    """The listener's first connection, waited for only as a hang guard."""
    var deadline = deadline_after_ms(START_HANG_GUARD_MS)
    while True:
        var r = try_io_accept(listener.fd)
        if r.is_ready():
            return Socket(Int32(Int(r.value())))
        assert_true(not r.is_error(), "accept failed, errno " + String(Int(r.value())))
        assert_true(not past(deadline), "the listener never saw the connection")
        tick()


def test_connected() raises:
    var listener = listen_loopback()
    var addr = sockaddr_in_bytes(inet_loopback_be(), local_port(listener))
    var s = Socket(socket_tcp_nonblocking())
    var first = try_io_connect(s.fd, Span[UInt8](addr))
    assert_true(not first.is_error(), "the first connect failed, errno " + String(Int(first.value())))
    # Once the listener has the connection the handshake is complete. A
    # first connect left in progress may report that completion as a success
    # to the next connect (Linux does); after it, a connect reports EISCONN.
    var accepted = _accept_one(listener)
    var again = try_io_connect(s.fd, Span[UInt8](addr))
    if again.is_ready():
        again = try_io_connect(s.fd, Span[UInt8](addr))
    assert_true(again.is_error(), "a connect of a connected socket did not fail")
    var err = Int32(Int(again.value()))
    assert_true(errno_is_connected(err), "errno " + String(Int(err)) + " is not EISCONN")
    assert_false(errno_is_connection_refused(err))
    assert_false(errno_is_already_connecting(err))
    assert_equal(Int(get_so_error(s.fd)), 0)
    _ = accepted^
    _ = s^


def test_refused() raises:
    var closed = listen_loopback()
    var addr = sockaddr_in_bytes(inet_loopback_be(), local_port(closed))
    _ = closed^
    var s = Socket(socket_tcp_nonblocking())
    var deadline = deadline_after_ms(START_HANG_GUARD_MS)
    while True:
        var r = try_io_connect(s.fd, Span[UInt8](addr))
        assert_true(not r.is_ready(), "a closed port accepted a connect")
        if r.is_error() and not errno_is_already_connecting(Int32(Int(r.value()))):
            var err = Int32(Int(r.value()))
            if errno_is_connected(err):
                err = get_so_error(s.fd)
            assert_true(errno_is_connection_refused(err), "errno " + String(Int(err)) + " is not ECONNREFUSED")
            break
        assert_true(not past(deadline), "the refused connect never ended")
        tick()
    _ = s^


def test_in_progress() raises:
    comptime if CompilationTarget.is_macos():
        assert_true(errno_is_already_connecting(Int32(37)))
        assert_false(errno_is_already_connecting(Int32(114)))
    else:
        assert_true(errno_is_already_connecting(Int32(114)))
        assert_false(errno_is_already_connecting(Int32(37)))


def main() raises:
    test_connected()
    test_refused()
    test_in_progress()
    print("test_connect_errno PASS")
