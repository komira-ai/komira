# komira's connect to a server peer's port (tls_io.mojo,
# `connect_to_listener`), on 127.0.0.1 with no peer process. A peer reports
# its port only once it listens, so the connect is made once:
#
#   listening   a socket that listens is connected to, and the connection
#               reaches it (it accepts one);
#   refused     a port whose listener this test opened and closed refuses
#               the connect, and that is an error naming the port, raised at
#               the first refusal: never retried while the bound runs. (A
#               port where a socket is bound but does not listen would not
#               do: macOS drops the SYN, so the connect only times out.) On
#               macOS the retried connect reports EISCONN and the refusal is
#               the socket's pending error, so this is that path there.

from std.testing import assert_equal, assert_true

from async_rt.reactor.socket_io import try_io_accept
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


def test_listening() raises:
    var listener = listen_loopback()
    var conn = connect_to_listener(local_port(listener), START_HANG_GUARD_MS)
    assert_true(conn.fd >= Int32(0))
    # The connection is queued on the listener once the handshake's last ACK
    # is processed; accept waits for that event, bounded only as a hang guard.
    var deadline = deadline_after_ms(START_HANG_GUARD_MS)
    while True:
        var r = try_io_accept(listener.fd)
        if r.is_ready():
            _ = Socket(Int32(Int(r.value())))
            break
        assert_true(not r.is_error(), "accept failed, errno " + String(Int(r.value())))
        assert_true(not past(deadline), "the listener never saw the connection")
        tick()
    _ = conn^


def test_refused() raises:
    var closed = listen_loopback()
    var port = local_port(closed)
    _ = closed^
    var message = String("")
    try:
        _ = connect_to_listener(port, START_HANG_GUARD_MS)
    except e:
        message = String(e)
    assert_equal(
        message,
        "connection to 127.0.0.1:" + String(Int(port)) + " refused, though the peer reported it listens there",
    )


def main() raises:
    test_listening()
    test_refused()
    print("test_connect_to_listener PASS")
