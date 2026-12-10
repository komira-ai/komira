"""`relay_sdk`: an app's six calls to the environment's relay
(docs/design/environment_relay.md, section 5.1): `grant` a ticket at the
issuer, and `publish`, `send`, `bridge`, `close` and `list` at the relay with
the app's service token, over `http_client`.

  ids.mojo     the checked values the calls take: `ShareId`, `ConnId`,
               `TicketId`, `BridgeId`, `Signal`, `CloseTarget`, `ConnFilter`
               and `BridgeOptions`.
  grant.mojo   `Grant`, the ticket with the URL and subprotocols a client
               dials with, and `read_grant_reply`.
  wire.mojo    the bytes of every request and reply, plain JSON and form
               encoding, so another language binds to the same wire;
               `ConnRow` and `ConnPage`.
  client.mojo  `RelayClient[C: Connector, T: TokenEndpointTransport,
               K: AuthClock]` and its six calls.

Every refusal raises `relay: <code>`. No pointer type appears in the public
surface.
"""

from .ids import (
    CLOSE_TARGET_BRIDGE,
    CLOSE_TARGET_CONN,
    CLOSE_TARGET_SHARE,
    CLOSE_TARGET_SUB,
    BridgeId,
    BridgeOptions,
    CloseTarget,
    ConnFilter,
    ConnId,
    ShareId,
    Signal,
    TicketId,
    check_subject,
    is_bridge_name,
)
from .grant import (
    GRANT_REPLY_MAX_BYTES,
    RELAY_TICKET_TOKEN_TYPE,
    Grant,
    read_grant_reply,
)
from .wire import (
    ADMIN_REPLY_MAX_BYTES,
    CLIENT_ASSERTION_TYPE_JWT_BEARER,
    GRANT_TYPE_TOKEN_EXCHANGE,
    SUBJECT_TOKEN_TYPE_ACCESS_TOKEN,
    ConnPage,
    ConnRow,
    bridge_body,
    close_body,
    grant_form,
    list_query,
    publish_body,
    read_bridge_reply,
    read_count_reply,
    read_page_reply,
    relay_error_code,
    send_body,
)
from .client import (
    GRANT_ASSERTION_TTL_S,
    GRANT_DEFAULT_MAX_AGE_S,
    RelayClient,
)
