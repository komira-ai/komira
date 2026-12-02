# =============================================================================
# src/relay/relay_serve.mojo
#   The relay's WebSocket serve step: accept new connections, admit each by
#   its ticket, relay opaque frames, and flush writes.
# =============================================================================
#
# `serve_one_iteration` is the unit a caller runs in its loop. One call:
#   (1) accepts every pending connection;
#   (2) for each live connection, reads the available bytes, then either
#       answers its connect request (`Relay.admit`: a 101 that opens it with
#       its ticket's shares, or the refusal, after which it is closed) or
#       decodes and routes each complete frame;
#   (3) flushes the connection's queued writes (a frame routed to a connection
#       served earlier in the same call waits in its queue for the next call);
#   (4) drops the connection when its peer left, a read or write failed, or its
#       close has been flushed.
# Every socket call is non-blocking, so one call never blocks. There is no
# readiness poller, no clock and no timeout: the caller calls the step again.
#
# The only bytes this step interprets are the HTTP upgrade head of a connection
# in its handshake phase and each frame's header (opcode, length, mask). A data
# frame's payload is copied into the routing and never parsed.
#
# No pointer type appears in the public surface; the relay is passed as a
# `mut` borrow.
# =============================================================================


from async_rt.reactor.socket_io import (
    try_io_accept,
    try_io_read,
    try_io_write,
)
from async_rt.reactor.socket_setup import (
    bind_inet,
    close_fd,
    getsockname_port,
    listen_socket,
    set_so_reuseaddr,
    set_tcp_nodelay,
    socket_tcp_nonblocking,
)

from http_auth import AuthClock

from .relay_core import (
    RelayRegistry,
    CONN_PHASE_HANDSHAKE,
    CONN_PHASE_OPEN,
    CONN_PHASE_CLOSING,
)
from .relay_service import Relay
from .ws_handshake import (
    compute_accept_key,
    build_accept_response,
    build_reject_response,
)
from .ws_frame import (
    decode_frame,
    encode_pong,
    encode_close,
    WS_DECODE_FRAME,
    WS_DECODE_NEED_MORE,
    WS_DECODE_ERROR,
)


# The most bytes read off one socket per iteration; a longer payload accumulates
# across iterations in the connection's rx buffer.
comptime _READ_CHUNK: Int = 16 * 1024
# The cap on the HTTP head before the handshake: a connection whose head does
# not end within this many bytes is answered 400 `bad_upgrade` and closed.
comptime _MAX_HANDSHAKE_HEAD: Int = 8 * 1024
# The listen backlog for the relay's single shared listener.
comptime _RELAY_BACKLOG: Int32 = Int32(1024)


# -----------------------------------------------------------------------------
# bind_relay_listener_check: bind and listen a non-blocking relay listener with
# SO_REUSEADDR. Returns the fd, which the caller owns and closes. When a step
# fails, the socket is closed and the error raised.
# -----------------------------------------------------------------------------
def bind_relay_listener_check(bind_be: UInt32, port: UInt16) raises -> Int32:
    var fd = socket_tcp_nonblocking()
    try:
        set_so_reuseaddr(fd)
        bind_inet(fd, bind_be, port)
        listen_socket(fd, _RELAY_BACKLOG)
    except e:
        close_fd(fd)
        raise e^
    return fd


def relay_bound_port(listen_fd: Int32) raises -> UInt16:
    """The port a relay listener is bound to (the one the kernel chose when it
    was bound to port 0)."""
    return getsockname_port(listen_fd)


@fieldwise_init
struct ServeOutcome(Copyable, Movable, Deinitable):
    """What one `serve_one_iteration` call did: connections accepted,
    handshakes completed, deliveries (one per target connection a data frame
    was queued on) and connections dropped."""

    var accepted: Int
    var handshakes_completed: Int
    var frames_routed: Int
    var conns_dropped: Int


# -----------------------------------------------------------------------------
# _accept_pending: drain the listener's accept queue (non-blocking).
# -----------------------------------------------------------------------------
def _accept_pending(mut reg: RelayRegistry, listen_fd: Int32) -> Int:
    var accepted = 0
    while True:
        var r = try_io_accept(listen_fd)
        if r.is_ready():
            var new_fd = Int32(r.value())
            # TCP_NODELAY, best effort: a failure leaves the socket as it is.
            try:
                set_tcp_nodelay(new_fd)
            except e:
                _ = e
            _ = reg.register(new_fd)
            accepted += 1
            continue
        # WOULD_BLOCK (queue drained) or ERROR: stop accepting this iteration.
        break
    return accepted


# -----------------------------------------------------------------------------
# _read_into_rx: read the available bytes off `fd` into the connection's rx.
# Returns 1 = read some bytes, 0 = would block (no data), -1 = peer closed or
# error.
# -----------------------------------------------------------------------------
def _read_into_rx(mut reg: RelayRegistry, conn_id: Int, fd: Int32) -> Int:
    var buf = List[UInt8]()
    buf.resize(unsafe_uninit_length=_READ_CHUNK)
    var r = try_io_read(fd, Span[UInt8](buf))
    if r.is_ready():
        var n = Int(r.value())
        if n == 0:
            return -1  # peer cleanly closed the read side.
        # Copy exactly the n bytes the kernel delivered into the rx buffer.
        var chunk = List[UInt8]()
        chunk.reserve(n)
        var i = 0
        while i < n:
            chunk.append(buf[i])
            i += 1
        reg.rx_append(conn_id, Span[UInt8](chunk))
        return 1
    if r.is_would_block():
        return 0
    return -1  # hard error.


# -----------------------------------------------------------------------------
# _try_complete_handshake: when the connection's rx holds a complete HTTP head,
# ask the relay to admit it, then queue the 101 and open the connection with
# its ticket, or queue the refusal and mark it closing. Returns 1 = handshake
# completed, 0 = need more head bytes, -1 = refused.
# -----------------------------------------------------------------------------
def _try_complete_handshake[
    C: AuthClock
](mut relay: Relay[C], conn_id: Int) -> Int:
    var rx = relay.registry().rx_snapshot(conn_id)
    # The head ends at the first blank line (\r\n\r\n).
    var head_end = _find_crlf_crlf(rx)
    if head_end < 0 and len(rx) <= _MAX_HANDSHAKE_HEAD:
        return 0  # need more bytes.
    if head_end < 0 or head_end > _MAX_HANDSHAKE_HEAD:
        # The head does not end within the cap, whether its blank line has
        # arrived or not: refuse and close.
        var rej = build_reject_response(
            String("400 Bad Request"), String("bad_upgrade")
        )
        relay.registry().tx_enqueue(conn_id, Span[UInt8](rej))
        relay.registry().mark_closing(conn_id)
        return -1

    # The head as a String for parsing (the head is ASCII).
    var head = String("")
    var i = 0
    while i < head_end:
        head += chr(Int(rx[i]))
        i += 1
    relay.registry().rx_consume(conn_id, head_end)

    var adm = relay.admit(head)
    if not adm.ticket:
        var rej = build_reject_response(
            adm.status_line, adm.code, adm.extra_header
        )
        relay.registry().tx_enqueue(conn_id, Span[UInt8](rej))
        relay.registry().mark_closing(conn_id)
        return -1

    var resp = build_accept_response(compute_accept_key(adm.sec_key))
    var now = relay.now()
    relay.registry().tx_enqueue(conn_id, Span[UInt8](resp))
    relay.registry().open_ticketed(conn_id, adm.ticket.value(), now)
    return 1


def _find_crlf_crlf(buf: List[UInt8]) -> Int:
    """The index just past the first \r\n\r\n (the head length), or -1."""
    var n = len(buf)
    var i = 0
    while i + 4 <= n:
        if (
            buf[i] == UInt8(13)
            and buf[i + 1] == UInt8(10)
            and buf[i + 2] == UInt8(13)
            and buf[i + 3] == UInt8(10)
        ):
            return i + 4
        i += 1
    return -1


# -----------------------------------------------------------------------------
# _drain_frames: decode and handle every complete frame in the connection's rx.
# A data frame is routed; a PING is answered with a PONG; a PONG is ignored; a
# CLOSE is echoed and marks the connection closing, as does a decode error.
# Returns the number of deliveries the routed data frames made.
# -----------------------------------------------------------------------------
def _drain_frames(mut reg: RelayRegistry, conn_id: Int) -> Int:
    var routed = 0
    while True:
        var rx = reg.rx_snapshot(conn_id)
        if len(rx) < 2:
            break
        var dr = decode_frame(Span[UInt8](rx))
        if dr.state == WS_DECODE_NEED_MORE:
            break
        if dr.state == WS_DECODE_ERROR:
            # Protocol violation: close the connection.
            reg.mark_closing(conn_id)
            break
        # A complete frame: consume its bytes, then handle by opcode.
        reg.rx_consume(conn_id, dr.consumed)
        ref frame = dr.frame
        if frame.is_close():
            # Echo a bare CLOSE and mark closing (the close body is not read).
            var c = encode_close()
            reg.tx_enqueue(conn_id, Span[UInt8](c))
            reg.mark_closing(conn_id)
            break
        if frame.is_ping():
            # Answer with a PONG echoing the ping's application data.
            var pong = encode_pong(
                Span[UInt8](frame.payload)
            )
            reg.tx_enqueue(conn_id, Span[UInt8](pong))
            continue
        if frame.is_pong():
            continue  # an unsolicited pong: ignored.
        if frame.is_data():
            # Route the opaque payload by share id; it is copied, never read.
            var n = reg.route_data_frame(
                conn_id,
                frame.opcode,
                Span[UInt8](frame.payload),
            )
            routed += n
            continue
    return routed


# -----------------------------------------------------------------------------
# _flush_tx: write as much of the connection's tx queue as the socket accepts.
# Returns 0 = ok (some, all or would block), -1 = write error.
# -----------------------------------------------------------------------------
def _flush_tx(mut reg: RelayRegistry, conn_id: Int, fd: Int32) -> Int:
    while reg.tx_len(conn_id) > 0:
        var pending = reg.tx_snapshot(conn_id)
        var w = try_io_write(fd, Span[UInt8](pending))
        if w.is_ready():
            var n = Int(w.value())
            if n <= 0:
                return -1
            reg.tx_consume(conn_id, n)
            if n < len(pending):
                # A short write: stop; the rest flushes on a later iteration.
                break
            continue
        if w.is_would_block():
            break
        return -1
    return 0


# =============================================================================
# serve_one_iteration: one non-blocking serve step over the whole relay.
# =============================================================================
def serve_one_iteration[
    C: AuthClock
](mut relay: Relay[C], listen_fd: Int32) -> ServeOutcome:
    """One non-blocking step over `listen_fd` and every connection of
    `relay` (see the file header)."""
    var accepted = _accept_pending(relay.registry(), listen_fd)
    var handshakes = 0
    var routed = 0
    var dropped = 0

    var ids = relay.registry().all_conn_ids()
    for ref cid_ref in ids:
        var cid = cid_ref
        if not relay.registry().has(cid):
            continue
        var fd = relay.registry().fd_of(cid)
        if fd < 0:
            continue

        # 1) Read available bytes into rx.
        var read_rc = _read_into_rx(relay.registry(), cid, fd)

        # 2) Advance the per-conn state machine on whatever is buffered.
        var phase = relay.registry().phase_of(cid)
        if phase == CONN_PHASE_HANDSHAKE:
            var hc = _try_complete_handshake(relay, cid)
            if hc == 1:
                handshakes += 1
        elif phase == CONN_PHASE_OPEN:
            routed += _drain_frames(relay.registry(), cid)

        # 3) Flush whatever is queued to write.
        var flush_rc = _flush_tx(relay.registry(), cid, fd)

        # 4) Drop the connection on peer close, a read or write error, or a
        #    closing connection whose writes are flushed.
        var should_drop = False
        if read_rc < 0 or flush_rc < 0:
            should_drop = True
        elif relay.registry().phase_of(cid) == CONN_PHASE_CLOSING and relay.registry().tx_len(cid) == 0:
            should_drop = True
        if should_drop:
            var dfd = relay.registry().drop(cid)
            close_fd(dfd)
            dropped += 1

    return ServeOutcome(accepted, handshakes, routed, dropped)
