# =============================================================================
# src/http_server/src/http_server/conn_limits.mojo — what a client may hold open
# =============================================================================
#
# `ConnectionLimits` bounds what one client can make the server hold (a
# connection cap, time limits, a cap of answers per connection), and
# `_enforce_limits` applies the time limits and the drain once per serve
# iteration, after the poll's events are served.
# `HttpServer` reads the time from its `Clock`, so a test moves it by hand.
#
# What each limit does (0 turns a limit off; `ConnectionLimits.none()` has
# every one off, the server's behaviour before limits existed):
#
#   * max_connections: at the cap the server stops accepting; the kernel
#     queues the rest in the listen backlog until a connection ends. Every
#     connection counts: handshaking, idle or busy.
#   * header_timeout_ns: an HTTP/1.1 request head must arrive within this of
#     the connection's start (its accept, or the end of its TLS handshake)
#     and of the end of each answer. It also closes an idle keep-alive
#     connection. HTTP/2 has no header clock.
#   * handshake_timeout_ns: a TLS handshake must finish within this of the
#     accept.
#   * read_timeout_ns: a connection waiting to read that has had no reactor
#     event for this long is cut, HTTP/1.1 or HTTP/2. It is a limit on a
#     stall, not on total time: each event, and each answer written,
#     restarts it. A connection whose request a suspended handler holds (the
#     suspendable and erased loops) is waiting on the server, and no time
#     limit runs for it. An HTTP/2 connection with output it cannot write yet
#     still counts as reading: the write limit is for a parked HTTP/1.1
#     answer.
#   * write_timeout_ns: a connection whose answer is parked (the client does
#     not read) that has had no event for this long is cut.
#   * max_requests: the answer that reaches it is the connection's last: it
#     says `Connection: close` (a canned answer, which is fixed bytes, does
#     not), the connection closes after it, and requests pipelined behind it
#     are not answered. HTTP/2 is bounded by its stream limit instead.
#   * drain_timeout_ns: how long a drain (`HttpServer.begin_drain`) waits for
#     connections to finish before it cuts the ones still open.
#
# A cut connection is closed without an answer. The limits are checked at the end of each iteration, so a cut lands
# on the first iteration at or after its limit: the caller's poll timeout is
# how late that can be. The clocks are stamped from the events the poll
# reported, not from bytes: an event that brought nothing of a head still
# counts as progress for the read limit.
#
# The drain: no connection is accepted (the listener stays open; what queues
# on it ends when the server is dropped). On each iteration an idle HTTP/1.1
# connection is closed, one that is mid-head or whose request a suspended
# handler holds gets its answer as its last, and a parked answer
# drains and then closes. An HTTP/2 connection is told GOAWAY (NO_ERROR) and
# closed once that is written: its streams end with it. A TLS connection
# still in its handshake is closed.
# =============================================================================

from std.collections.dict import Dict

from async_rt.reactor.completion_queue import Completion
from containers.slab import Slab
from http_core.codec.h2.frame import H2_ERR_NO_ERROR
from http_core.tls.handshake_state import is_tls_handshake_state
from http_server.accept_loop import close_and_remove
from http_server.connection import (
    CONN_STATE_H2_ACTIVE,
    CONN_STATE_WAITING_FOR_WRITABLE,
    ConnEntry,
)
from http_server.serve_h2 import (
    _FLUSH_PARTIAL,
    _discard_input,
    _flush_pending_out,
)
from http_server.serve_h2_flow import _emit_goaway


@fieldwise_init
struct ConnectionLimits(Copyable, ImplicitlyCopyable, Movable, Deinitable):
    """What one client may hold open on an `HttpServer` (see the module
    header for what each field does). A field of 0 sets no limit; times are
    nanoseconds of the server's `Clock`.

    Fields:
      max_connections      — connections open at once; at the cap the
                             server stops accepting.
      max_requests         — answers per HTTP/1.1 connection.
      header_timeout_ns    — time for a request head to arrive.
      handshake_timeout_ns — time for a TLS handshake.
      read_timeout_ns      — time a connection may wait to read with no
                             progress.
      write_timeout_ns     — time a parked answer may make no progress.
      drain_timeout_ns     — time a drain waits before it cuts.
    """

    var max_connections: Int
    var max_requests: Int
    var header_timeout_ns: UInt64
    var handshake_timeout_ns: UInt64
    var read_timeout_ns: UInt64
    var write_timeout_ns: UInt64
    var drain_timeout_ns: UInt64

    @staticmethod
    def none() -> ConnectionLimits:
        """No limit at all: the default of `HttpServerConfig`."""
        return ConnectionLimits(
            max_connections=0,
            max_requests=0,
            header_timeout_ns=0,
            handshake_timeout_ns=0,
            read_timeout_ns=0,
            write_timeout_ns=0,
            drain_timeout_ns=0,
        )


def _note_progress(
    mut conns: Slab[ConnEntry],
    fd_to_idx: Dict[Int, Int],
    completions: List[Completion],
    now_ns: UInt64,
):
    """Restart the progress clock of each connection the poll reported an
    event for; an event for anything else (the listener, a parked handler)
    is skipped."""
    for i in range(len(completions)):
        var idx = fd_to_idx.find(Int(completions[i].op_id))
        if idx:
            conns[idx.value()]._active_ns = now_ns


def _enforce_limits(
    mut conns: Slab[ConnEntry],
    mut fd_to_idx: Dict[Int, Int],
    limits: ConnectionLimits,
    now_ns: UInt64,
    draining: Bool,
    drain_started_ns: UInt64,
    mut bytes_sent: Int64,
) raises:
    """Close each connection past one of `limits` at `now_ns`, and, while
    the server drains (since `drain_started_ns`), take each a step towards
    its end: see the module header. Raises only if a connection is missing
    from `fd_to_idx`, which `close_and_remove` refuses."""
    var cut_all = draining and _over(
        now_ns, drain_started_ns, limits.drain_timeout_ns
    )
    # Downwards: a removal moves the last entry, already visited, into `idx`.
    var idx = conns.len() - 1
    while idx >= 0:
        var close = cut_all or _past_a_limit(conns[idx], limits, now_ns)
        if not close and draining:
            close = _drain_step(conns[idx], bytes_sent)
        if close:
            close_and_remove(conns, fd_to_idx, idx)
        idx -= 1


@always_inline
def _over(now_ns: UInt64, since_ns: UInt64, limit_ns: UInt64) -> Bool:
    """`limit_ns` is set and has run out since `since_ns`."""
    return limit_ns > 0 and now_ns >= since_ns and now_ns - since_ns >= limit_ns


def _past_a_limit(
    mut entry: ConnEntry, limits: ConnectionLimits, now_ns: UInt64
) -> Bool:
    """Whether `entry` has run past one of its time limits. An answer since
    the last look restarts its header clock and its stall clock, and a
    parked answer or a suspended handler holds the header clock for as long
    as it lasts: the clock runs from the end of the answer. A suspended
    handler waits on the server, not the client, so no limit runs while it
    holds the request."""
    if entry._answered != entry._answered_seen:
        entry._answered_seen = entry._answered
        entry._since_ns = now_ns
        entry._active_ns = now_ns  # an answer written is progress too
    if is_tls_handshake_state(entry._state):
        return _over(now_ns, entry._since_ns, limits.handshake_timeout_ns)
    if entry._state == CONN_STATE_WAITING_FOR_WRITABLE:
        entry._since_ns = now_ns
        return _over(now_ns, entry._active_ns, limits.write_timeout_ns)
    if entry._in_flight:
        entry._since_ns = now_ns
        entry._active_ns = now_ns
        return False
    if _over(now_ns, entry._active_ns, limits.read_timeout_ns):
        return True
    if entry.is_h2():
        return False
    return _over(now_ns, entry._since_ns, limits.header_timeout_ns)


def _drain_step(mut entry: ConnEntry, mut bytes_sent: Int64) -> Bool:
    """One step of a drain for `entry`; True when it is to be closed now."""
    if entry.is_h2():
        if entry._state != CONN_STATE_H2_ACTIVE:
            return True  # still in the preface wait: no stream to end
        _emit_goaway(entry.h2_state_ref().value(), H2_ERR_NO_ERROR)
        if _flush_pending_out(entry, bytes_sent) == _FLUSH_PARTIAL:
            return False
        # What the client sent since is dropped, so the close is a FIN and
        # not a reset that could overtake the GOAWAY.
        _discard_input(entry)
        return True
    if is_tls_handshake_state(entry._state):
        return True
    if entry._state == CONN_STATE_WAITING_FOR_WRITABLE:
        entry._keep_alive = False
        return False
    if not entry._in_flight and entry.head_carry_len() == 0 and len(entry._carry) == 0:
        return True  # idle: no request held, none begun
    entry._answer_cap = entry._answered + 1
    return False
