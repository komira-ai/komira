"""`relay`: a content-blind WebSocket relay that routes opaque frames between the
connections of one share id.

A host connects and registers under a share id; joiners connect with the same
share id. The relay sends each host data frame to every joiner of the share, and
each joiner data frame to the host only. It never reads a payload: it decodes a
frame's header, copies the body, and keeps nothing but an in-memory table of its
connections.

The package is four modules:
- `ws_frame`: the RFC 6455 frame codec (client frames decoded and unmasked,
  server frames encoded unmasked with FIN set).
- `ws_handshake`: the opening handshake (the accept key over `crypto.sha1` and
  `encoding.base64_encode`, the share id, role and token read from the request
  target, the 101 and error responses).
- `relay_core`: `RelayRegistry`, the connection table and the routing.
- `relay_serve`: `serve_one_iteration`, one non-blocking step over a listener
  and every connection, and the listener's bind.

It depends on `async_rt` (non-blocking sockets), `containers` (`Slab`), `crypto`
and `encoding`. No pointer type appears in its public surface.
"""

from .ws_frame import (
    WsFrame,
    WsDecodeResult,
    decode_frame,
    encode_frame,
    encode_text,
    encode_close,
    encode_pong,
    WS_OP_CONTINUATION,
    WS_OP_TEXT,
    WS_OP_BINARY,
    WS_OP_CLOSE,
    WS_OP_PING,
    WS_OP_PONG,
    WS_DECODE_FRAME,
    WS_DECODE_NEED_MORE,
    WS_DECODE_ERROR,
    WS_MAX_PAYLOAD_BYTES,
)
from .ws_handshake import (
    compute_accept_key,
    parse_handshake,
    build_accept_response,
    build_reject_response,
    HandshakeRequest,
    ROLE_HOST,
    ROLE_JOINER,
)
from .relay_core import (
    RelayRegistry,
    RelayConnection,
    SessionStats,
    CONN_PHASE_HANDSHAKE,
    CONN_PHASE_OPEN,
    CONN_PHASE_CLOSING,
)
from .relay_serve import (
    serve_one_iteration,
    ServeOutcome,
    bind_relay_listener_check,
    relay_bound_port,
)
