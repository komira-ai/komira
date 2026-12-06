# `relay_sdk`

## Responsibility

An app's six calls to the environment's relay
([docs/design/environment_relay.md](https://github.com/komira-ai/komira/blob/main/docs/design/environment_relay.md),
section 5.1), over `http_client`:

| Call | HTTP | Returns |
|---|---|---|
| `grant(shares, subject_token?, max_age_s = 7200)` | `POST <issuer token URL>`, the token exchange of section 4.2, authenticated with a `private_key_jwt` assertion | `Grant` |
| `publish(share, signal)` | `POST /v1/publish` | how many sockets the signal was queued for |
| `send(conn, signal)` | `POST /v1/send` | 1, or 0 when the socket is gone, another app's, or bridged |
| `bridge(a, b, options?)` | `POST /v1/bridges` | `BridgeId` |
| `close(target)` | `POST /v1/close` | how many sockets were closed |
| `list(filter, page_token = "", limit = 100)` | `GET /v1/conns` | `ConnPage` |

The five relay calls carry the app's service token, which oauth's `ClientCredentialSource` gets and
refreshes; the client asks it for the token on every call, at the time of the clock it was given.

- `ids`: `ShareId`, `ConnId`, `TicketId` and `BridgeId`, newtypes checked when they are made
  against the grammars of the `relay` library itself; `Signal` (a `ref` and an optional `cursor`);
  `CloseTarget` (exactly one of a conn, a bridge, a sub or a share); `ConnFilter`;
  `BridgeOptions` (`idle_timeout_s` and `max_age_s`, each sent only when set).
- `grant`: `Grant`, which is not Writable so the ticket cannot reach a log by printing it:
  `url()`, `ticket_id()`, `expires_at()` and `subprotocols()` (`komira-relay.v1` and
  `ticket.<JWS>`, what a client offers in `Sec-WebSocket-Protocol`). The issuer's reply does not
  carry the `jti`, so `read_grant_reply` decodes the ticket's payload without verifying it, for
  `jti` and `exp`.
- `wire`: the bytes of each request and the reading of each reply, plain JSON and form encoding,
  so a client in another language binds to the same wire. Members the SDK does not read are
  ignored.
- `client`: `RelayClient[C: Connector, T: TokenEndpointTransport, K: AuthClock]`.

Every refusal raises an `Error` whose text is `relay: <code>`: a value outside its grammar
(`bad_share`, `bad_conn`, `bad_ticket_id`, `bad_bridge`, `bad_ref`, `bad_cursor`, `bad_body` for a
sub); the relay's own code (`share_forbidden`, `token_invalid`, `no_route`, ...); the issuer's
OAuth `error` for a refused grant (`invalid_target`, `invalid_request`, `invalid_grant`,
`invalid_client`); `ticket_malformed` for a grant whose ticket cannot be read; `bad_reply` for
an answer that is not the relay's or the issuer's; `no_service_token` when the token source
raised; `unreachable` when a request got no answer. No text carries a token, a ticket or a byte
of a reply but a code.

The relay's URL is `https://host[:port]` and the issuer's token URL any https URL; either may be
plain `http://127.0.0.1:port` for a test, and no other host is accepted over plain http. The
constructor refuses the rest with `relay: bad_relay_url` or `relay: bad_issuer_token_url`, and a
client id outside the app-name grammar with `relay: bad_client_id`.

Nothing is retried; the deadline of a call is the `HttpClient`'s. No pointer type appears in the
public surface.

## Examples

Every example below runs as a test when the package is built. None opens a socket.

The ids and the signal, checked when they are made:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from relay_sdk import CloseTarget, ConnId, ShareId, Signal

var share = ShareId("demo/inbox/u-7f3a")
assert_equal(share.value(), "demo/inbox/u-7f3a")
var signal = Signal("inbox", Optional[String]("c-000193"))
assert_equal(signal.cursor.value(), "c-000193")
assert_equal(CloseTarget.conn(ConnId("c_0000000000000001")).member(), "conn")

var refused = String("")
try:
    _ = ShareId("demo")
except e:
    refused = String(e)
assert_equal(refused, "relay: bad_share")
```

The bytes on the wire, and a reply read; the relay's refusal raises its code:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from relay_sdk import ConnFilter, ShareId, Signal, list_query, publish_body, read_count_reply

assert_equal(
    publish_body(ShareId("demo/a"), Signal("board", Optional[String]("9"))),
    '{"share":"demo/a","ref":"board","cursor":"9"}',
)
assert_equal(
    list_query(ConnFilter(share=Optional[ShareId](ShareId("demo/a"))), "", 100),
    "share=demo%2Fa&limit=100",
)
assert_equal(read_count_reply(200, '{"delivered":2}', "delivered"), 2)
var refused = String("")
try:
    _ = read_count_reply(403, '{"code":"share_forbidden","message":"m"}', "delivered")
except e:
    refused = String(e)
assert_equal(refused, "relay: share_forbidden")
```

A grant's reply read: the ticket's `jti` and `exp` come from its payload, and the ticket leaves
only through the subprotocols a client offers:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from encoding import base64_url_encode_nopad
from relay_sdk import RELAY_TICKET_TOKEN_TYPE, read_grant_reply

var payload = String('{"jti":"q3Jt0kq1Vb8m2l9TQm7cXw","exp":1800000090}')
var ticket = String("eyJhbGciOiJFUzI1NiJ9.") + base64_url_encode_nopad(payload.as_bytes()) + ".c2ln"
var reply = (
    String('{"access_token":"') + ticket + '","issued_token_type":"' + RELAY_TICKET_TOKEN_TYPE
    + '","token_type":"N_A","expires_in":60}'
)
var g = read_grant_reply(200, reply, "wss://relay.example.test/v1/connect")
assert_equal(g.ticket_id().value(), "q3Jt0kq1Vb8m2l9TQm7cXw")
assert_equal(g.expires_at(), 1800000090)
assert_equal(g.subprotocols()[0], "komira-relay.v1")
assert_equal(g.subprotocols()[1], String("ticket.") + ticket)
```

A client: an https relay is dialled at `wss://.../v1/connect`, and a call whose service token
cannot be had raises `relay: no_service_token` before any request is sent:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo module
from encoding import base64_url_decode_nopad
from http_auth import FixedAuthClock
from http_client.client import HttpClient
from http_core.transport.kernel_tcp import KernelTcpConnector
from jose import JwsSigner
from oauth import ClientCredentialSource, TokenEndpointReply, TokenEndpointTransport
from secret_store import SecretValue
from relay_sdk import RelayClient, ShareId, Signal


struct NoIssuer(TokenEndpointTransport, Movable):
    def __init__(out self):
        pass

    def post_form(mut self, url: String, form: String) raises -> TokenEndpointReply:
        raise Error("no issuer in this example")


def key() raises -> JwsSigner:
    var d = base64_url_decode_nopad("jpsQnnGQmL-YBIffH1136cspYG6-0iY7X1fCE9-E9LI")
    return JwsSigner.es256(SecretValue(Span(d)))


def main() raises:
    var tokens = ClientCredentialSource[NoIssuer](
        NoIssuer(),
        key(),
        client_id="demo",
        token_endpoint="https://id.example.test/token",
        assertion_audience="https://id.example.test",
        resource="https://relay.example.test",
        scope="",
    )
    var client = RelayClient[KernelTcpConnector, NoIssuer, FixedAuthClock](
        relay_url="https://relay.example.test",
        issuer_token_url="https://id.example.test/token",
        client_id="demo",
        assertion_signer=key(),
        credentials=tokens^,
        http=HttpClient[KernelTcpConnector].with_defaults(KernelTcpConnector.new()),
        clock=FixedAuthClock(1800000000),
    )
    assert_equal(client.connect_url(), "wss://relay.example.test/v1/connect")
    var refused = String("")
    try:
        _ = client.publish(ShareId("demo/a"), Signal("board"))
    except e:
        refused = String(e)
    assert_equal(refused, "relay: no_service_token")
```
