"""`relay`: the environment's WebSocket relay. A socket is admitted only with
a ticket the environment's issuer signed; apps push stale-view signals to the
shares they own and list and close their sockets with their service token.

A ticket names its app, its subject and the shares the socket subscribes to.
The relay sends a host's data frame (a socket whose ticket's subject is its
app's own name) to every joiner sharing one of its shares, and a joiner's to
the hosts only. It never reads a payload: it decodes a frame's header, copies
the body, and keeps nothing but in-memory state that clients and apps rebuild
after a restart.

The modules:
- `ws_frame`: the RFC 6455 frame codec (client frames decoded and unmasked,
  server frames encoded unmasked with FIN set).
- `ws_handshake`: the opening handshake (the accept key over `crypto.sha1` and
  `encoding.base64_encode`, the `/v1/connect` request with its ticket in the
  subprotocols, the 101 and error responses).
- `relay_ticket`: the grammars, `TicketPolicy`, `check_ticket` over `jose`,
  and `TicketLedger`, which spends each ticket once.
- `relay_signal`: the signal frame and its `ref` and `cursor` grammar.
- `relay_core`: `RelayRegistry`, the connection table, the routing and the
  app-scoped publish, send, close and list.
- `relay_admin`: the admin HTTP calls and their service-token check.
- `relay_service`: `Relay`, the state both listeners step: connect admission,
  and the admin listener's `RequestDispatcher`.
- `relay_serve`: `serve_one_iteration`, one non-blocking step over the
  WebSocket listener and every connection, and the listener's bind.

No pointer type appears in its public surface.
"""

from .ws_frame import (
    WS_DECODE_ERROR,
    WS_DECODE_FRAME,
    WS_DECODE_NEED_MORE,
    WS_MAX_PAYLOAD_BYTES,
    WS_OP_BINARY,
    WS_OP_CLOSE,
    WS_OP_CONTINUATION,
    WS_OP_PING,
    WS_OP_PONG,
    WS_OP_TEXT,
    WsDecodeResult,
    WsFrame,
    decode_frame,
    encode_close,
    encode_close_code,
    encode_frame,
    encode_pong,
    encode_text,
)
from .ws_handshake import (
    CONNECT_PATH,
    ConnectRequest,
    RELAY_SUBPROTOCOL,
    build_accept_response,
    build_reject_response,
    compute_accept_key,
    parse_connect,
)
from .relay_core import (
    CLOSE_BY_CONN,
    CLOSE_BY_SHARE,
    CLOSE_BY_SUB,
    CONN_PHASE_CLOSING,
    CONN_PHASE_HANDSHAKE,
    CONN_PHASE_OPEN,
    ConnPage,
    ConnRow,
    ROLE_HOST,
    ROLE_JOINER,
    RelayConnection,
    RelayRegistry,
    SessionStats,
    conn_id_of_name,
    conn_name,
)
from .relay_ticket import (
    RELAY_DEFAULT_LEEWAY_S,
    RELAY_DEFAULT_MAX_TICKET_IDS,
    RELAY_MAX_LEEWAY_S,
    TICKET_MAX_BYTES,
    TICKET_MAX_MAX_AGE_S,
    TICKET_MAX_SHARES,
    TICKET_MAX_WINDOW_S,
    TICKET_MIN_MAX_AGE_S,
    TICKET_TYP,
    Ticket,
    TicketLedger,
    TicketOutcome,
    TicketPolicy,
    check_ticket,
    is_app_name,
    is_share_id,
    is_subject,
    is_ticket_id,
    share_app,
)
from .relay_signal import (
    SIGNAL_CURSOR_MAX_BYTES,
    SIGNAL_REF_MAX_BYTES,
    is_signal_cursor,
    is_signal_ref,
    signal_frame,
    signal_text,
)
from .relay_admin import (
    ADMIN_MAX_BODY_BYTES,
    AdminCaller,
    CLOSE_CODE_APP_CLOSED,
    LIST_DEFAULT_LIMIT,
    LIST_MAX_LIMIT,
    admin_error,
    authenticate_app,
    handle_admin,
)
from .relay_service import Admission, Relay
from .relay_serve import (
    ServeOutcome,
    bind_relay_listener_check,
    relay_bound_port,
    serve_one_iteration,
)
