# komira's connect to a server peer's port (tls_io.mojo,
# `connect_to_listener`), on 127.0.0.1 with no peer process. A peer reports
# its port only once it listens, so the connect is made once:
#
#   listening   a socket that listens is connected to, and the connection
#               reaches it (it accepts one);
#   refused     a port no socket listens on, held by a connection this test
#               accepted before closing its listener (so nothing else can
#               bind it), refuses the connect on every platform, and that is
#               an error naming the port, raised at the first refusal: never
#               retried while the bound runs;
#   bound       a port where a socket is bound but does not listen is an
#               error, never a connection. Linux answers the connect with a
#               reset (refused). Darwin drops it: the connect fails when it
#               times out (ETIMEDOUT, 60), and xnu then answers the next
#               connect() with EISCONN, the failure pending in SO_ERROR.

from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_true

from async_rt.reactor.socket_io import try_io_accept
from async_rt.reactor.socket_setup import (
    bind_inet,
    getsockname_port,
    inet_loopback_be,
    socket_tcp_nonblocking,
)
from komira_tls_interop_e2e import (
    START_HANG_GUARD_MS,
    Socket,
    connect_to_listener,
    deadline_after_ms,
    listen_loopback,
    local_port,
    past,
    tick,
)


def _accept_one(listener: Socket) raises -> Socket:
    """The first connection queued on `listener`. It is queued once the
    handshake's last ACK is processed; accept waits for that event, bounded
    only as a hang guard."""
    var deadline = deadline_after_ms(START_HANG_GUARD_MS)
    while True:
        var r = try_io_accept(listener.fd)
        if r.is_ready():
            return Socket(Int32(Int(r.value())))
        assert_true(not r.is_error(), "accept failed, errno " + String(Int(r.value())))
        assert_true(not past(deadline), "the listener never saw the connection")
        tick()


def _refused(port: UInt16) -> String:
    return "connection to 127.0.0.1:" + String(Int(port)) + " refused, though the peer reported it listens there"


def test_listening() raises:
    var listener = listen_loopback()
    var conn = connect_to_listener(local_port(listener), START_HANG_GUARD_MS)
    assert_true(conn.fd >= Int32(0))
    _ = _accept_one(listener)
    _ = conn^


def test_refused() raises:
    var listener = listen_loopback()
    var port = local_port(listener)
    var client = connect_to_listener(port, START_HANG_GUARD_MS)
    var accepted = _accept_one(listener)
    _ = listener^
    var message = String("")
    try:
        _ = connect_to_listener(port, START_HANG_GUARD_MS)
    except e:
        message = String(e)
    assert_equal(message, _refused(port))
    _ = accepted^
    _ = client^


def test_bound_but_not_listening() raises:
    var bound = Socket(socket_tcp_nonblocking())
    bind_inet(bound.fd, inet_loopback_be(), UInt16(0))
    var port = getsockname_port(bound.fd)
    var message = String("")
    try:
        _ = connect_to_listener(port, START_HANG_GUARD_MS)
    except e:
        message = String(e)
    comptime if CompilationTarget.is_macos():
        assert_equal(message, "connect to 127.0.0.1:" + String(Int(port)) + " failed, errno 60")
    else:
        assert_equal(message, _refused(port))
    _ = bound^


def main() raises:
    test_listening()
    test_refused()
    test_bound_but_not_listening()
    print("test_connect_to_listener PASS")
