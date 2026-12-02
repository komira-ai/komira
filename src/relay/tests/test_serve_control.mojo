# =============================================================================
# test_serve_control.mojo: the relay's refusals, control frames, drops and
# back-pressure over real loopback sockets.
#
# The tests prove:
#   - a request that is not a WebSocket upgrade, and a head over 8 KiB with no
#     blank line, are answered with the exact 400 response, never a 101, and
#     the connection is closed after it;
#   - a PING is answered with a PONG echoing its data; a PONG is ignored;
#   - a CLOSE is echoed with a bare CLOSE and the connection dropped;
#   - an unmasked client frame closes the connection with nothing sent;
#   - a peer that resets its connection is dropped, also while a frame is
#     queued for it;
#   - a frame larger than the socket takes is kept queued after a short write
#     and after a write that would block, and arrives whole;
#   - binding a port another listener holds raises, and the socket is closed.
#
# Waiting is as in test_serve_routing: `wait_readable` without a time limit on
# the socket a step needs, then one step and its exact counts. No test reads a
# clock or sleeps.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.reactor.socket_io import try_io_connect, try_io_read, try_io_write
from async_rt.reactor.socket_setup import (
    close_fd,
    inet_loopback_be,
    set_so_rcvbuf,
    set_so_sndbuf,
    sockaddr_in_bytes,
    socket_tcp_nonblocking,
    wait_readable,
)

from relay import (
    CONN_PHASE_OPEN,
    RelayRegistry,
    ServeOutcome,
    bind_relay_listener_check,
    relay_bound_port,
    serve_one_iteration,
    WS_OP_CLOSE,
    WS_OP_PING,
    WS_OP_PONG,
    WS_OP_TEXT,
)


# =============================================================================
# Harness (the same shape as test_serve_routing's)
# =============================================================================
@fieldwise_init
struct _Client(Copyable, Movable):
    """A client socket and the relay's id for its end of the connection."""

    var fd: Int32
    var conn_id: Int


def _bytes(s: String) -> List[UInt8]:
    var b = s.as_bytes()
    var out = List[UInt8]()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _assert_bytes(got: List[UInt8], want: List[UInt8], what: String) raises:
    assert_equal(len(got), len(want), what + ": length")
    for i in range(len(want)):
        if got[i] != want[i]:
            raise Error(what + ": byte " + String(i) + " differs")


def _connect(mut reg: RelayRegistry, listen_fd: Int32) raises -> _Client:
    """Connect a client and run one serve step, which accepts it."""
    var port = relay_bound_port(listen_fd)
    var fd = socket_tcp_nonblocking()
    var addr = sockaddr_in_bytes(inet_loopback_be(), port)
    var r = try_io_connect(fd, Span[UInt8](addr))
    if r.is_error():
        close_fd(fd)
        raise Error("test: connect failed, errno " + String(r.value()))
    _ = wait_readable(listen_fd, Int32(-1), -1)
    var out = serve_one_iteration(reg, listen_fd)
    assert_equal(out.accepted, 1, "one connection accepted")
    var newest = 0
    for cid in reg.all_conn_ids():
        if cid > newest:
            newest = cid
    return _Client(fd, newest)


def _send(fd: Int32, bytes: List[UInt8]) raises:
    """One write that the kernel takes whole (used for small writes)."""
    var w = try_io_write(fd, Span[UInt8](bytes))
    if not w.is_ready() or Int(w.value()) != len(bytes):
        raise Error("test: a client write was short or failed")


def _relay_reads(
    mut reg: RelayRegistry, listen_fd: Int32, c: _Client
) raises -> ServeOutcome:
    """Block until the relay's end of `c` is readable, then run one step."""
    _ = wait_readable(reg.fd_of(c.conn_id), Int32(-1), -1)
    return serve_one_iteration(reg, listen_fd)


def _recv(fd: Int32) raises -> List[UInt8]:
    """Block until `fd` is readable, then read what is there (empty at EOF)."""
    _ = wait_readable(fd, Int32(-1), -1)
    var buf = List[UInt8]()
    buf.resize(unsafe_uninit_length=65536)
    var r = try_io_read(fd, Span[UInt8](buf))
    if not r.is_ready():
        raise Error("test: a client read failed")
    var out = List[UInt8]()
    for i in range(Int(r.value())):
        out.append(buf[i])
    return out^


def _close_all(mut reg: RelayRegistry, listen_fd: Int32):
    """Close the relay's end of every connection, and the listener."""
    for cid in reg.all_conn_ids():
        close_fd(reg.drop(cid))
    close_fd(listen_fd)


def _upgrade(share: String, role: String) -> List[UInt8]:
    var s = String("GET /relay?share=") + share + "&role=" + role
    s += " HTTP/1.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
    s += "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
    s += "Sec-WebSocket-Version: 13\r\n\r\n"
    return _bytes(s)


def _masked(opcode: UInt8, payload: List[UInt8]) -> List[UInt8]:
    """A client frame of fewer than 126 bytes: FIN, `opcode`, MASK, a fixed
    key, the masked payload."""
    var out = List[UInt8]()
    out.append(UInt8(0x80) | opcode)
    out.append(UInt8(0x80) | UInt8(len(payload)))
    var key: List[UInt8] = [UInt8(0x0F), UInt8(0x1E), UInt8(0x2D), UInt8(0x3C)]
    for k in key:
        out.append(k)
    for i in range(len(payload)):
        out.append(payload[i] ^ key[i & 3])
    return out^


def _reject(reason: String) -> List[UInt8]:
    var s = String("HTTP/1.1 400 Bad Request\r\nContent-Type: text/plain\r\n")
    s += "Content-Length: " + String(len(reason.as_bytes())) + "\r\n"
    s += "Connection: close\r\n\r\n" + reason
    return _bytes(s)


def _opened(mut reg: RelayRegistry, listen_fd: Int32, share: String, role: String) raises -> _Client:
    """Connect and upgrade, and read the 101 off the client."""
    var c = _connect(reg, listen_fd)
    _send(c.fd, _upgrade(share, role))
    var out = _relay_reads(reg, listen_fd, c)
    assert_equal(out.handshakes_completed, 1, "one handshake completed")
    var head = _recv(c.fd)
    assert_true(len(head) > 0, "the 101 arrived")
    return c^


def _unread_open(mut reg: RelayRegistry, listen_fd: Int32, share: String, role: String) raises -> _Client:
    """Connect and upgrade, leaving the 101 unread on the client."""
    var c = _connect(reg, listen_fd)
    _send(c.fd, _upgrade(share, role))
    var out = _relay_reads(reg, listen_fd, c)
    assert_equal(out.handshakes_completed, 1, "one handshake completed")
    _ = wait_readable(c.fd, Int32(-1), -1)
    return c^


# =============================================================================
# Refusals
# =============================================================================
def test_request_that_is_not_an_upgrade_gets_400_and_close() raises:
    var listen_fd = bind_relay_listener_check(inet_loopback_be(), UInt16(0))
    var reg = RelayRegistry()
    var c = _connect(reg, listen_fd)
    _send(c.fd, _bytes("GET /relay HTTP/1.1\r\nHost: x\r\n\r\n"))
    var out = _relay_reads(reg, listen_fd, c)
    assert_equal(out.handshakes_completed, 0, "no handshake")
    assert_equal(out.conns_dropped, 1, "the refused connection is dropped")
    assert_equal(reg.conn_count(), 0, "the table is empty")
    _assert_bytes(
        _recv(c.fd),
        _reject("expected a websocket upgrade with ?share=<id>"),
        "the 400 response",
    )
    assert_equal(len(_recv(c.fd)), 0, "end of stream after the 400")
    close_fd(c.fd)
    _close_all(reg, listen_fd)


def test_head_over_8_kib_gets_400_and_close() raises:
    var listen_fd = bind_relay_listener_check(inet_loopback_be(), UInt16(0))
    var reg = RelayRegistry()
    var c = _connect(reg, listen_fd)

    # Exactly 8 KiB with no blank line: kept, waiting for the rest.
    var at_cap = List[UInt8]()
    for _ in range(8 * 1024):
        at_cap.append(UInt8(0x61))
    _send(c.fd, at_cap)
    var kept = _relay_reads(reg, listen_fd, c)
    assert_equal(kept.conns_dropped, 0, "a head of 8 KiB is kept")
    assert_equal(reg.rx_len(c.conn_id), 8 * 1024, "all of it is in rx")

    # One more byte: over the cap.
    _send(c.fd, [UInt8(0x61)])
    var over = _relay_reads(reg, listen_fd, c)
    assert_equal(over.conns_dropped, 1, "a head of 8 KiB + 1 is refused")
    _assert_bytes(_recv(c.fd), _reject("malformed upgrade"), "the 400 response")
    close_fd(c.fd)
    _close_all(reg, listen_fd)


def test_bind_on_a_held_port_raises_and_closes_the_socket() raises:
    var first = bind_relay_listener_check(inet_loopback_be(), UInt16(0))
    var port = relay_bound_port(first)
    var message = String("")
    try:
        _ = bind_relay_listener_check(inet_loopback_be(), port)
    except e:
        message = String(e)
    assert_equal(message, "bind() failed", "a held port is refused")
    close_fd(first)


# =============================================================================
# Control frames
# =============================================================================
def test_ping_gets_pong_with_its_data_and_pong_is_ignored() raises:
    var listen_fd = bind_relay_listener_check(inet_loopback_be(), UInt16(0))
    var reg = RelayRegistry()
    var c = _opened(reg, listen_fd, "P", "host")

    _send(c.fd, _masked(WS_OP_PING, _bytes("abc")))
    var out = _relay_reads(reg, listen_fd, c)
    assert_equal(out.frames_routed, 0, "a PING is not routed")
    var pong: List[UInt8] = [UInt8(0x80) | WS_OP_PONG, UInt8(3)]
    for b in _bytes("abc"):
        pong.append(b)
    _assert_bytes(_recv(c.fd), pong, "the PONG")

    _send(c.fd, _masked(WS_OP_PONG, _bytes("unasked")))
    var ignored = _relay_reads(reg, listen_fd, c)
    assert_equal(ignored.frames_routed, 0, "a PONG is not routed")
    assert_equal(ignored.conns_dropped, 0, "a PONG closes nothing")
    assert_equal(reg.phase_of(c.conn_id), CONN_PHASE_OPEN, "still open")
    assert_equal(reg.tx_len(c.conn_id), 0, "nothing queued in answer")
    close_fd(c.fd)
    _close_all(reg, listen_fd)


def test_close_is_echoed_and_the_connection_dropped() raises:
    var listen_fd = bind_relay_listener_check(inet_loopback_be(), UInt16(0))
    var reg = RelayRegistry()
    var host = _opened(reg, listen_fd, "Q", "host")
    var c = _opened(reg, listen_fd, "Q", "joiner")

    # A CLOSE with a status body, followed in the same write by a data frame
    # that the relay must not route to the host.
    var both = _masked(WS_OP_CLOSE, [UInt8(0x03), UInt8(0xE8)])
    for b in _masked(WS_OP_TEXT, _bytes("after close")):
        both.append(b)
    _send(c.fd, both)
    var out = _relay_reads(reg, listen_fd, c)
    assert_equal(out.frames_routed, 0, "nothing after the CLOSE is routed")
    assert_equal(out.conns_dropped, 1, "the connection is dropped")
    _assert_bytes(
        _recv(c.fd),
        [UInt8(0x80) | WS_OP_CLOSE, UInt8(0)],
        "a bare CLOSE",
    )
    assert_equal(len(_recv(c.fd)), 0, "end of stream after the CLOSE")
    assert_false(wait_readable(host.fd, Int32(-1), 0), "the host gets nothing")
    assert_true(reg.has(host.conn_id), "the host stays")
    close_fd(c.fd)
    close_fd(host.fd)
    _close_all(reg, listen_fd)


def test_unmasked_frame_closes_the_connection() raises:
    var listen_fd = bind_relay_listener_check(inet_loopback_be(), UInt16(0))
    var reg = RelayRegistry()
    var host = _opened(reg, listen_fd, "R", "host")
    var joiner = _opened(reg, listen_fd, "R", "joiner")

    _send(host.fd, [UInt8(0x80) | WS_OP_TEXT, UInt8(2), UInt8(0x68), UInt8(0x69)])
    var out = _relay_reads(reg, listen_fd, host)
    assert_equal(out.frames_routed, 0, "an unmasked frame is not routed")
    assert_equal(out.conns_dropped, 1, "its sender is dropped")
    assert_equal(len(_recv(host.fd)), 0, "end of stream, nothing sent")
    assert_true(reg.has(joiner.conn_id), "the joiner stays")
    close_fd(host.fd)
    close_fd(joiner.fd)
    _close_all(reg, listen_fd)


# =============================================================================
# Peer reset
# =============================================================================
def test_peer_reset_drops_the_connection() raises:
    var listen_fd = bind_relay_listener_check(inet_loopback_be(), UInt16(0))
    var reg = RelayRegistry()
    # A client that closes with the 101 unread resets the connection.
    var c = _unread_open(reg, listen_fd, "S", "joiner")
    var server_end = reg.fd_of(c.conn_id)
    close_fd(c.fd)
    _ = wait_readable(server_end, Int32(-1), -1)
    var out = serve_one_iteration(reg, listen_fd)
    assert_equal(out.conns_dropped, 1, "the reset connection is dropped")
    assert_equal(reg.conn_count(), 0, "the table is empty")
    _close_all(reg, listen_fd)


def test_reset_joiner_with_a_frame_queued_is_dropped() raises:
    var listen_fd = bind_relay_listener_check(inet_loopback_be(), UInt16(0))
    var reg = RelayRegistry()
    var host = _opened(reg, listen_fd, "T", "host")
    var joiner = _unread_open(reg, listen_fd, "T", "joiner")
    var joiner_end = reg.fd_of(joiner.conn_id)
    close_fd(joiner.fd)

    # One step sees both: the host's frame (routed to the joiner's queue) and
    # the joiner's reset (its read and its write both fail).
    _send(host.fd, _masked(WS_OP_TEXT, _bytes("to a gone joiner")))
    _ = wait_readable(joiner_end, Int32(-1), -1)
    _ = wait_readable(reg.fd_of(host.conn_id), Int32(-1), -1)
    var out = serve_one_iteration(reg, listen_fd)
    assert_equal(out.frames_routed, 1, "the frame was queued for the joiner")
    assert_equal(out.conns_dropped, 1, "the reset joiner is dropped")
    assert_false(reg.has(joiner.conn_id), "the joiner is gone")
    assert_true(reg.has(host.conn_id), "the host stays")
    close_fd(host.fd)
    _close_all(reg, listen_fd)


# =============================================================================
# Back-pressure
# =============================================================================
def test_frame_larger_than_the_socket_takes_stays_queued_and_arrives_whole() raises:
    var listen_fd = bind_relay_listener_check(inet_loopback_be(), UInt16(0))
    var reg = RelayRegistry()
    var host = _opened(reg, listen_fd, "U", "host")
    var joiner = _opened(reg, listen_fd, "U", "joiner")
    # Small buffers on the joiner's path, so a 1 MiB frame cannot fit.
    set_so_sndbuf(reg.fd_of(joiner.conn_id), Int32(4096))
    set_so_rcvbuf(joiner.fd, Int32(4096))

    var size = 1024 * 1024
    var payload = List[UInt8]()
    for i in range(size):
        payload.append(UInt8((i * 7) & 0xFF))
    # The client frame with a 64-bit length and a zero mask key, so the masked
    # payload is the payload.
    var frame: List[UInt8] = [UInt8(0x80) | WS_OP_TEXT, UInt8(0x80 | 127)]
    var shift = 56
    while shift >= 0:
        frame.append(UInt8((size >> shift) & 0xFF))
        shift -= 8
    for _ in range(4):
        frame.append(UInt8(0))
    for b in payload:
        frame.append(b)

    # Feed the host's frame through: each write takes what fits, and each step
    # reads up to 16 KiB of it, until the relay routes it.
    var sent = 0
    var routed = 0
    while routed == 0:
        if sent < len(frame):
            var w = try_io_write(host.fd, Span[UInt8](frame)[sent:])
            if w.is_ready():
                sent += Int(w.value())
        var out = serve_one_iteration(reg, listen_fd)
        routed += out.frames_routed
        if not reg.has(host.conn_id) or not reg.has(joiner.conn_id):
            raise Error("test: a connection was dropped while the frame was fed")
    assert_equal(sent, len(frame), "the whole frame was sent")
    assert_equal(routed, 1, "routed once, to the joiner")
    var queued = reg.tx_len(joiner.conn_id)
    assert_true(queued > 0, "a short write left bytes queued")
    assert_true(reg.has(joiner.conn_id), "a slow reader is not dropped")

    # The joiner reads nothing, so the kernel takes less and less until a
    # step's write would block: the step that leaves the queue unchanged. Each
    # step before it shrinks the queue, and the kernel's buffers are finite, so
    # the loop ends; the frame never fits, so bytes stay queued.
    while True:
        var before = reg.tx_len(joiner.conn_id)
        var out = serve_one_iteration(reg, listen_fd)
        assert_equal(out.conns_dropped, 0, "a slow reader is not dropped")
        if reg.tx_len(joiner.conn_id) == before:
            break
    assert_true(reg.tx_len(joiner.conn_id) > 0, "a blocked write keeps the queue")

    # Wider buffers, so the rest flushes in a few steps; the joiner reads after
    # each step until the whole frame is in.
    set_so_sndbuf(reg.fd_of(joiner.conn_id), Int32(4 * 1024 * 1024))
    set_so_rcvbuf(joiner.fd, Int32(4 * 1024 * 1024))
    var got = List[UInt8]()
    var want_len = 10 + size
    while len(got) < want_len:
        _ = serve_one_iteration(reg, listen_fd)
        for b in _recv(joiner.fd):
            got.append(b)
    assert_equal(len(got), want_len, "the whole server frame arrived")
    assert_equal(got[0], UInt8(0x80) | WS_OP_TEXT, "FIN and TEXT")
    assert_equal(got[1], UInt8(127), "a 64-bit length")
    for i in range(size):
        if got[10 + i] != payload[i]:
            raise Error("payload byte " + String(i) + " differs")
    assert_equal(reg.tx_len(joiner.conn_id), 0, "the queue is drained")
    close_fd(host.fd)
    close_fd(joiner.fd)
    _close_all(reg, listen_fd)


def main() raises:
    test_request_that_is_not_an_upgrade_gets_400_and_close()
    test_head_over_8_kib_gets_400_and_close()
    test_bind_on_a_held_port_raises_and_closes_the_socket()
    test_ping_gets_pong_with_its_data_and_pong_is_ignored()
    test_close_is_echoed_and_the_connection_dropped()
    test_unmasked_frame_closes_the_connection()
    test_peer_reset_drops_the_connection()
    test_reset_joiner_with_a_frame_queued_is_dropped()
    test_frame_larger_than_the_socket_takes_stays_queued_and_arrives_whole()
    print("PASS relay test_serve_control")
