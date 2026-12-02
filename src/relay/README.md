# `relay`

## Responsibility

A content-blind WebSocket relay. Connections join a share by its id: a host
publishes, joiners receive. The relay sends each host data frame to every
joiner of the same share, and each joiner data frame to the host only. It
decodes each frame's header and copies its payload; it never reads a payload,
and it keeps nothing but an in-memory table of its live connections.

- `ws_frame`: the RFC 6455 frame codec. Client frames are decoded and
  unmasked; an unmasked client frame, an RSV bit, or a payload over
  `WS_MAX_PAYLOAD_BYTES` (16 MiB) is a decode error. Server frames are
  encoded unmasked with FIN set. Fragments are not reassembled.
- `ws_handshake`: the opening handshake. `parse_handshake` reads the share id,
  role (`host`, or a joiner for anything else) and token from
  `GET /relay?share=<id>&role=<host|joiner>&token=<t>` and the
  `Sec-WebSocket-Key`; the request is valid with a key, `Upgrade: websocket`
  and a non-empty share id. The token, the path, `Connection`, `Origin` and
  the version are not checked. `compute_accept_key` is RFC 6455 section 4.2.2
  over `crypto`'s SHA-1 and `encoding`'s base64.
- `relay_core`: `RelayRegistry`, the connection table and the routing.
- `relay_serve`: `serve_one_iteration(reg, listen_fd)`, one non-blocking step:
  accept everything pending, then for each connection read up to 16 KiB,
  advance its handshake or route its frames, flush its queued writes, and drop
  it when its peer left, a read or write failed, or its close was flushed. A
  PING is answered with a PONG and a CLOSE echoed. A connection with more than
  8 KiB buffered and no blank line yet gets 400. Connections are served in table order, so a frame
  routed to one the step has already served is written on the next step. The
  caller runs the step in its loop: there is no readiness poller, no clock and
  no timeout.

Not here yet: any check of the token, a limit on connections or queued bytes,
pings from the relay, and timeouts.

## API

Everything is exported from `relay`:

- Frames: `WsFrame(opcode, fin, payload)` with `is_data()`, `is_close()`,
  `is_ping()`, `is_pong()`; `decode_frame(buf) -> WsDecodeResult` (`state` is
  `WS_DECODE_FRAME`, `WS_DECODE_NEED_MORE` or `WS_DECODE_ERROR`; `consumed`
  and `frame`); `encode_frame(opcode, payload)`, `encode_text(payload)`,
  `encode_close()`, `encode_pong(payload)`; the `WS_OP_*` opcodes.
- Handshake: `compute_accept_key(key)`, `parse_handshake(head) ->
  HandshakeRequest` (`valid`, `share_id`, `role`, `token`, `sec_key`,
  `version_ok`), `build_accept_response(accept)`,
  `build_reject_response(status_line, reason)`, `ROLE_HOST`, `ROLE_JOINER`.
- Table: `RelayRegistry` (`register(fd)`, `drop(id)`, `open_connection(id,
  share, role)`, `route_data_frame(id, opcode, payload)`, `stats_for(share) ->
  SessionStats`, the per-id accessors and the rx and tx queues),
  `CONN_PHASE_HANDSHAKE`, `CONN_PHASE_OPEN`, `CONN_PHASE_CLOSING`.
- Serving: `bind_relay_listener_check(bind_be, port)` (the listener fd, owned by
  the caller), `relay_bound_port(fd)`, `serve_one_iteration(reg, listen_fd)
  -> ServeOutcome` (`accepted`, `handshakes_completed`, `frames_routed` (one
  per target a data frame was queued on), `conns_dropped`).

No pointer type appears in the public surface.

## Examples

Every example below runs as a test when the package is built. Only the last
opens a socket: a listener on 127.0.0.1, port 0.

The handshake: the accept key of RFC 6455's example key, and a request read
for its routing metadata:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from relay import ROLE_HOST, compute_accept_key, parse_handshake

assert_equal(compute_accept_key("dGhlIHNhbXBsZSBub25jZQ=="), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")

var hs = parse_handshake(
    "GET /relay?share=demo&role=host HTTP/1.1\r\nUpgrade: websocket\r\n"
    "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n"
)
assert_true(hs.valid)
assert_equal(hs.share_id, "demo")
assert_equal(hs.role, ROLE_HOST)
```

A client frame decoded (RFC 6455 section 5.7's masked "Hello"), then routed
through a table that has a host and two joiners. The fds are placeholders: the
table stores them and never uses them.

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from relay import (
    ROLE_HOST, ROLE_JOINER, WS_DECODE_FRAME, WS_OP_TEXT, RelayRegistry, decode_frame,
)

var wire: List[UInt8] = [0x81, 0x85, 0x37, 0xFA, 0x21, 0x3D, 0x7F, 0x9F, 0x4D, 0x51, 0x58]
var decoded = decode_frame(Span[UInt8](wire))
assert_equal(decoded.state, WS_DECODE_FRAME)
assert_equal(decoded.consumed, 11)
var hello: List[UInt8] = [0x48, 0x65, 0x6C, 0x6C, 0x6F]
assert_true(decoded.frame.payload == hello)

var reg = RelayRegistry()
var host = reg.register(Int32(100))
var joiner_1 = reg.register(Int32(101))
var joiner_2 = reg.register(Int32(102))
reg.open_connection(host, "demo", ROLE_HOST)
reg.open_connection(joiner_1, "demo", ROLE_JOINER)
reg.open_connection(joiner_2, "demo", ROLE_JOINER)

var delivered = reg.route_data_frame(host, WS_OP_TEXT, Span[UInt8](decoded.frame.payload))
assert_equal(delivered, 2)
# Each joiner's queue holds the unmasked server frame: FIN and TEXT, length 5, "Hello".
var server_frame: List[UInt8] = [0x81, 0x05, 0x48, 0x65, 0x6C, 0x6C, 0x6F]
assert_true(reg.tx_snapshot(joiner_1) == server_frame)
assert_true(reg.tx_snapshot(joiner_2) == server_frame)
assert_equal(reg.tx_len(host), 0)
```

The serve step over a listener on 127.0.0.1, port 0. With nothing pending, a
step accepts, completes, routes and drops nothing:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from async_rt.reactor.socket_setup import close_fd, inet_loopback_be
from relay import (
    RelayRegistry, bind_relay_listener_check, relay_bound_port, serve_one_iteration,
)

var listen_fd = bind_relay_listener_check(inet_loopback_be(), UInt16(0))
assert_true(relay_bound_port(listen_fd) > 0)
var reg = RelayRegistry()
var out = serve_one_iteration(reg, listen_fd)
assert_equal(out.accepted + out.handshakes_completed + out.frames_routed + out.conns_dropped, 0)
close_fd(listen_fd)
```
