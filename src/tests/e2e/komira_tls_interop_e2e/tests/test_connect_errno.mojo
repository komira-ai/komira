# The errno values by which `connect_to_listener` (tls_io.mojo) reads a
# retried non-blocking connect are the platform's own: each is taken here from
# real sockets on 127.0.0.1 on the platform the test runs on (linux x86_64 in
# the pull request's check, darwin-arm64 in the macOS release set), never
# from one platform's table.
#
#   connected    a second connect of a socket the listener has accepted
#                reports EISCONN, which tls_io reads as a finished connect;
#   refused      a connect to a port where a socket is bound but does not
#                listen ends in ECONNREFUSED, which tls_io reports as a
#                refusal;
#   in progress  EALREADY, a connect still under way, which no hermetic
#                loopback connect can be held in, is the platform's value
#                (Linux 114, macOS 37).

from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_true

from async_rt.reactor.socket_io import try_io_accept, try_io_connect
from async_rt.reactor.socket_setup import (
    bind_inet,
    getsockname_port,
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
from komira_tls_interop_e2e.tls_io import _EALREADY, _ECONNREFUSED, _EISCONN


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
    assert_equal(Int(again.value()), _EISCONN)
    _ = accepted^
    _ = s^


def test_refused() raises:
    var bound = Socket(socket_tcp_nonblocking())
    bind_inet(bound.fd, inet_loopback_be(), UInt16(0))
    var addr = sockaddr_in_bytes(inet_loopback_be(), getsockname_port(bound.fd))
    var s = Socket(socket_tcp_nonblocking())
    var deadline = deadline_after_ms(START_HANG_GUARD_MS)
    while True:
        var r = try_io_connect(s.fd, Span[UInt8](addr))
        assert_true(not r.is_ready(), "a port nothing listens on accepted a connect")
        if r.is_error() and Int(r.value()) != _EALREADY:
            assert_equal(Int(r.value()), _ECONNREFUSED)
            break
        assert_true(not past(deadline), "the refused connect never ended")
        tick()
    _ = bound^
    _ = s^


def test_in_progress() raises:
    comptime if CompilationTarget.is_macos():
        assert_equal(_EALREADY, 37)
    else:
        assert_equal(_EALREADY, 114)


def main() raises:
    test_connected()
    test_refused()
    test_in_progress()
    print("test_connect_errno PASS")
