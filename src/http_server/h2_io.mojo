# =============================================================================
# src/http_server/h2_io.mojo — the bytes of an h2 connection, TLS or plain
# =============================================================================
#
# `serve_read_round_h2` speaks HTTP/2 on a connection that ALPN chose it for
# (TLS) or whose client started with the HTTP/2 preface on a plaintext port
# (prior knowledge, RFC 9113 §3.3). The frame codec works on the connection's
# `H2ConnectionState` alone; only the read and the write differ, and these
# two functions are them: through the `TlsStream` when the connection has
# one, on the socket otherwise. Both report in the TLS stream's outcome codes,
# so the round has one shape for both.
#
# `sniff_preface` tells the two protocols apart on a plaintext port that takes
# both (`HttpServerConfig.h2_prior_knowledge`), as hyper's automatic builder
# does: a connection whose first bytes are the 24-byte client preface is
# HTTP/2, any other is HTTP/1.1. No HTTP/1.1 request starts with the preface
# (its method would be `PRI`), so a mismatch in any byte decides.
# =============================================================================

from async_rt.reactor.socket_io import try_io_read, try_io_write
from http_core.codec.h2.connection_preface import (
    H2_CLIENT_PREFACE,
    H2_CLIENT_PREFACE_LEN,
)
from http_core.codec.h2.connection_state import H2ConnectionState
from http_core.tls.s2n_shim import (
    TLS_OUTCOME_BLOCKED_ON_READ,
    TLS_OUTCOME_BLOCKED_ON_WRITE,
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
)
from http_server.connection import (
    CONN_STATE_H2_PREFACE_WAIT,
    ConnEntry,
    HEAD_READ_BLOCKED,
    REQ_BUF_BYTES,
    read_after_head_carry,
)


def h2_read(
    mut entry: ConnEntry, mut buf: List[UInt8], capacity: Int
) -> Tuple[UInt8, Int]:
    """Read up to `capacity` bytes the peer sent into the front of `buf`
    (whose length is at least `capacity`). Returns `(outcome, n)` in the TLS
    stream's codes: `TLS_OUTCOME_DONE` with `n` bytes (0 at the end of the
    stream), `TLS_OUTCOME_BLOCKED_ON_READ` when nothing is there yet, or
    `TLS_OUTCOME_ERROR` for a failed read."""
    if entry.is_tls():
        return entry.tls_stream_ref().value().read_app(buf, capacity)
    var rr = try_io_read(entry.fd(), Span(buf)[0:capacity])
    if rr.is_would_block():
        return Tuple[UInt8, Int](TLS_OUTCOME_BLOCKED_ON_READ, 0)
    if rr.is_error():
        return Tuple[UInt8, Int](TLS_OUTCOME_ERROR, 0)
    return Tuple[UInt8, Int](TLS_OUTCOME_DONE, Int(rr.value()))


def h2_write(mut entry: ConnEntry, data: Span[UInt8, _]) -> Tuple[UInt8, Int]:
    """Write what the socket takes of `data`. Returns `(outcome, n)` in the
    TLS stream's codes: `TLS_OUTCOME_DONE` with the `n` bytes taken,
    `TLS_OUTCOME_BLOCKED_ON_WRITE` when the send buffer is full, or
    `TLS_OUTCOME_ERROR` for a failed write."""
    if entry.is_tls():
        return entry.tls_stream_ref().value().write_app(data)
    var wr = try_io_write(entry.fd(), data)
    if wr.is_would_block():
        return Tuple[UInt8, Int](TLS_OUTCOME_BLOCKED_ON_WRITE, 0)
    if wr.is_error():
        return Tuple[UInt8, Int](TLS_OUTCOME_ERROR, 0)
    return Tuple[UInt8, Int](TLS_OUTCOME_DONE, Int(wr.value()))


comptime SNIFF_WAIT: Int = 0
"""`sniff_preface`: the bytes so far begin the preface, or none arrived."""
comptime SNIFF_H1: Int = 1
"""`sniff_preface`: HTTP/1.1. The bytes read wait in the entry's `_carry`,
which the HTTP/1.1 round serves before it reads the socket."""
comptime SNIFF_H2: Int = 2
"""`sniff_preface`: HTTP/2. The entry holds h2 state in the preface wait,
with the bytes read in its receive buffer."""
comptime SNIFF_ENDED: Int = 3
"""`sniff_preface`: the stream ended or the read failed: drop the conn."""


def sniff_preface(
    mut entry: ConnEntry, mut io_buf: Array[UInt8, REQ_BUF_BYTES]
) -> Int:
    """Read the first bytes of a plaintext conn and tell its protocol: one of
    `SNIFF_WAIT`, `SNIFF_H1`, `SNIFF_H2` or `SNIFF_ENDED`. Bytes that begin
    the preface but are fewer than its 24 wait in the entry's head carry for
    the next read, so a preface split across segments is still seen."""
    var got = read_after_head_carry(entry, io_buf)
    if got == HEAD_READ_BLOCKED:
        return SNIFF_WAIT
    if got <= 0:
        return SNIFF_ENDED
    var preface = H2_CLIENT_PREFACE()
    var n = min(got, H2_CLIENT_PREFACE_LEN)
    var same = 0
    while same < n and io_buf[same] == preface[same]:
        same += 1
    if same < n:
        entry._sniffed = True
        for i in range(got):
            entry._carry.append(io_buf[i])
        return SNIFF_H1
    if got < H2_CLIENT_PREFACE_LEN:
        # Fewer than 24 bytes always fit the carry (REQ_BUF_BYTES - 1).
        _ = entry.carry_head(Span[UInt8](io_buf)[0:got])
        return SNIFF_WAIT
    entry._sniffed = True
    var h2 = H2ConnectionState()
    h2.append_recv_bytes(Span[UInt8](io_buf)[0:got])
    entry.install_h2_state(h2^)
    entry._state = CONN_STATE_H2_PREFACE_WAIT
    return SNIFF_H2
