# `relay`

## Responsibility

The environment's WebSocket relay
([docs/design/environment_relay.md](https://github.com/komira-ai/komira/blob/main/docs/design/environment_relay.md)).
A socket is admitted only with a ticket that the environment's issuer signed
and that verifies against the issuer's keys, for this relay's audience and
environment, once. Apps push stale-view signals into the shares they own, and
list and close their own sockets, with their service token. The relay keeps
nothing but in-memory state that clients and apps rebuild after a restart.

- `ws_frame`: the RFC 6455 frame codec. Client frames are decoded and
  unmasked; an unmasked client frame, an RSV bit, or a payload over
  `WS_MAX_PAYLOAD_BYTES` (16 MiB) is a decode error. Server frames are
  encoded unmasked with FIN set; `encode_close_code` writes a CLOSE with a
  status code. Fragments are not reassembled.
- `ws_handshake`: the opening handshake. `parse_connect` checks
  `GET /v1/connect` with `Upgrade: websocket`, `upgrade` in `Connection`, a
  `Sec-WebSocket-Key` of 16 bytes (else `bad_upgrade`), version 13 (else
  `bad_version`), and a `Sec-WebSocket-Protocol` list offering
  `komira-relay.v1` and exactly one `ticket.<JWS>` (else `ticket_missing`).
  The query string is never read. `compute_accept_key` is RFC 6455 section
  4.2.2 over `crypto`'s SHA-1 and `encoding`'s base64.
- `relay_ticket`: the grammars of an app name, a share id, a ticket id and a
  subject; `TicketPolicy` (issuer, audience, environment id, leeway);
  `check_ticket`, which verifies the JWS with `jose` (`typ`
  `komira-relay-ticket+jwt`, `kid` required, the verifier's one algorithm)
  and checks the claims of section 4.1, answering the first failure's code;
  and `TicketLedger`, which spends each ticket id once.
- `relay_signal`: the signal frame `{"type":"stale","share":..,"ref":..,
  "cursor":..}`, fixed bytes for fixed inputs, and the `ref` and `cursor`
  grammar.
- `relay_core`: `RelayRegistry`, the connection table. A connection opened by
  a ticket carries its app, sub, shares and ticket id; it is a host when the
  ticket's sub is its app's name, else a joiner. A host's data frame goes to
  every joiner sharing one of its shares and a joiner's to the hosts; payloads
  are copied, never read. `publish`, `send_signal`, `close_where` and `rows`
  see only the calling app's open connections.
- `relay_admin`: `handle_admin`, the admin calls `POST /v1/publish`,
  `POST /v1/send`, `POST /v1/close` and `GET /v1/conns`, each with an app's
  service token (its own `at+jwt` access token: `sub` equal to `client_id`,
  `aud` this relay), and every error as `{"code":..,"message":..}`.
- `relay_service`: `Relay[C]`, the whole relay's state over a clock `C`:
  `admit(head)` runs the connect checks in order (the start window, the
  request, the ticket, the ledger), and `Relay` is `http_server`'s
  `RequestDispatcher` for the admin listener.
- `relay_serve`: `serve_one_iteration(relay, listen_fd)`, one non-blocking
  step on the WebSocket listener: accept everything pending, then for each
  connection read up to 16 KiB, answer its connect request (the 101 with
  `Sec-WebSocket-Protocol: komira-relay.v1`, or the refusal and a close) or
  route its frames, flush its queued writes, and drop it when its peer left,
  a read or write failed, or its close was flushed. A PING is answered with a
  PONG and a CLOSE echoed. A head that does not end within 8 KiB gets 400
  `bad_upgrade`.

One thread steps both listeners: `serve_one_iteration` on the WebSocket
listener and `HttpServer.serve_one_iteration_dispatch` on the admin listener,
both passed the same `Relay`. The issuer's keys come in as a `jose`
`JwsVerifier`; fetching and refreshing them is the caller's.

Not here yet: bridges, the limits of section 8 (connection caps, the
pending-handshake limit, queue bounds, frame and control-frame sizes), the
JWKS refresh and its 503 `keys_unavailable`, a ticket's `max_age`, pings and
timeouts, a readiness poller, and the `relay_server` binary.

## API

Everything is exported from `relay`:

- Frames: `WsFrame(opcode, fin, payload)` with `is_data()`, `is_close()`,
  `is_ping()`, `is_pong()`; `decode_frame(buf) -> WsDecodeResult` (`state` is
  `WS_DECODE_FRAME`, `WS_DECODE_NEED_MORE` or `WS_DECODE_ERROR`; `consumed`
  and `frame`); `encode_frame(opcode, payload)`, `encode_text(payload)`,
  `encode_close()`, `encode_close_code(code)`, `encode_pong(payload)`; the
  `WS_OP_*` opcodes.
- Handshake: `compute_accept_key(key)`, `parse_connect(head,
  max_ticket_bytes) -> ConnectRequest` (`code`, `sec_key`, `ticket`),
  `build_accept_response(accept)`, `build_reject_response(status_line,
  reason, extra_header)`, `CONNECT_PATH`, `RELAY_SUBPROTOCOL`.
- Tickets: `TicketPolicy(issuer=, audience=, environment_id=, leeway_s=)`,
  `check_ticket(token, verifier, policy, now, started_at) -> TicketOutcome`
  (`code`, `ticket`, `ok()`), `Ticket` (`sub`, `app`, `shares`, `max_age_s`,
  `iat`, `exp`, `jti`), `TicketLedger(max_ids)` with `spend(jti, forget_at,
  now)`; `is_app_name`, `is_share_id`, `share_app`, `is_ticket_id`,
  `is_subject`; `TICKET_TYP` and the limits `TICKET_*` and `RELAY_*`.
- Signals: `signal_text(share, ref, cursor)`, `signal_frame(...)`,
  `is_signal_ref`, `is_signal_cursor`.
- Table: `RelayRegistry` (`register(fd)`, `drop(id)`, `open_connection(id,
  share, role)`, `open_ticketed(id, ticket, opened_at)`,
  `route_data_frame(id, opcode, payload)`, `publish(app, share, frame)`,
  `send_signal(app, id, frame)`, `close_where(app, by, value, frame)`,
  `rows(app, share, sub, after, limit) -> ConnPage`, `stats_for(share) ->
  SessionStats`, the per-id accessors and the rx and tx queues),
  `conn_name(id)` and `conn_id_of_name(name)`, `ConnRow`, `ROLE_HOST`,
  `ROLE_JOINER`, `CLOSE_BY_*`, `CONN_PHASE_*`.
- Admin: `handle_admin(reg, req, verifier, token_policy, now)`,
  `authenticate_app(...) -> AdminCaller`, `admin_error(status, code)`,
  `ADMIN_MAX_BODY_BYTES`, `LIST_DEFAULT_LIMIT`, `LIST_MAX_LIMIT`,
  `CLOSE_CODE_APP_CLOSED`.
- The relay: `Relay[C](policy, verifier, clock, max_ticket_ids)` with
  `registry()`, `started_at()`, `now()`, `spent_ticket_count()`,
  `admit(head) -> Admission`, `handle_admin(req)` and `dispatch`.
- Serving: `bind_relay_listener_check(bind_be, port)` (the listener fd, owned by
  the caller), `relay_bound_port(fd)`, `serve_one_iteration(relay, listen_fd)
  -> ServeOutcome` (`accepted`, `handshakes_completed`, `frames_routed` (one
  per target a data frame was queued on), `conns_dropped`).

No pointer type appears in the public surface.

## Examples

Every example below runs as a test when the package is built. Only the last
opens a socket: a listener on 127.0.0.1, port 0.

The handshake: the accept key of RFC 6455's example key, and a connect
request read for its key and ticket:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from relay import TICKET_MAX_BYTES, compute_accept_key, parse_connect

assert_equal(compute_accept_key("dGhlIHNhbXBsZSBub25jZQ=="), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")

var req = parse_connect(
    "GET /v1/connect HTTP/1.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
    "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n"
    "Sec-WebSocket-Protocol: komira-relay.v1, ticket.h.p.s\r\n\r\n",
    TICKET_MAX_BYTES,
)
assert_equal(req.code, "ok")
assert_equal(req.ticket, "h.p.s")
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
reg.open_connection(host, "demo/a", ROLE_HOST)
reg.open_connection(joiner_1, "demo/a", ROLE_JOINER)
reg.open_connection(joiner_2, "demo/a", ROLE_JOINER)

var delivered = reg.route_data_frame(host, WS_OP_TEXT, Span[UInt8](decoded.frame.payload))
assert_equal(delivered, 2)
# Each joiner's queue holds the unmasked server frame: FIN and TEXT, length 5, "Hello".
var server_frame: List[UInt8] = [0x81, 0x05, 0x48, 0x65, 0x6C, 0x6C, 0x6F]
assert_true(reg.tx_snapshot(joiner_1) == server_frame)
assert_true(reg.tx_snapshot(joiner_2) == server_frame)
assert_equal(reg.tx_len(host), 0)
```

A ticket signed by the issuer's key (here a `jose` signer from a fixed seed)
and admitted by a relay whose clock is past its start window, then a publish
by the app over the admin call, with its own access token, which queues the
signal on the admitted socket. The same ticket is refused the second time:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from encoding import base64_url_decode_nopad
from http_auth import FixedAuthClock
from http_core.codec import HttpMethod, HttpRequest
from jose import JwsSigner, JwsVerifier
from jwks import Jwk, parse_jwk_set, render_jwk_set
from relay import TICKET_TYP, Relay, TicketPolicy, signal_frame
from secret_store import SecretValue

var seed = base64_url_decode_nopad("nWGxne_9WmC6hEr0kuwsxERJxWl7MmkZcDusAxyuf2A")
var issuer_key = JwsSigner.eddsa(SecretValue(Span(seed)))
var published = List[Jwk]()
published.append(issuer_key.public_jwk())
var clock = FixedAuthClock(1800000000)
var relay = Relay[FixedAuthClock](
    TicketPolicy(
        issuer="https://id.example.test", audience="https://relay.example.test",
        environment_id="example",
    ),
    JwsVerifier("EdDSA", parse_jwk_set(render_jwk_set(published))),
    clock.share(),
)
clock.advance(30)
var claims = String(
    '{"iss":"https://id.example.test","aud":"https://relay.example.test",'
    '"env":"example","sub":"u-7f3a","app":"notifications",'
    '"shares":["notifications/inbox/u-7f3a"],"max_age":7200,'
    '"iat":1800000030,"exp":1800000090,"jti":"q3Jt0kq1Vb8m2l9TQm7cXw"}'
)
var ticket = issuer_key.sign(claims.as_bytes(), Optional[String](TICKET_TYP))
var head = String(
    "GET /v1/connect HTTP/1.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
    "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n"
    "Sec-WebSocket-Protocol: komira-relay.v1, ticket."
) + ticket + "\r\n\r\n"
var admitted = relay.admit(head)
assert_equal(admitted.code, "ok")
var conn = relay.registry().register(Int32(100))
relay.registry().open_ticketed(conn, admitted.ticket.value(), relay.now())
assert_equal(relay.admit(head).code, "ticket_reused")

# The app's own access token: typ at+jwt, sub equal to client_id.
var service = String(
    '{"iss":"https://id.example.test","aud":"https://relay.example.test",'
    '"sub":"notifications","client_id":"notifications",'
    '"iat":1800000030,"exp":1800000330}'
)
var req = HttpRequest(HttpMethod.post(), "/v1/publish")
req.headers["authorization"] = "Bearer " + issuer_key.sign(
    service.as_bytes(), Optional[String](String("at+jwt"))
)
req.body.extend(String('{"share":"notifications/inbox/u-7f3a","ref":"inbox"}').as_bytes())
var reply = relay.handle_admin(req)
assert_equal(Int(reply.status), 200)
assert_true(
    relay.registry().tx_snapshot(conn)
    == signal_frame(
        Optional[String](String("notifications/inbox/u-7f3a")), "inbox", Optional[String]()
    )
)
```

The serve step over a listener on 127.0.0.1, port 0. With nothing pending, a
step accepts, completes, routes and drops nothing:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from async_rt.reactor.socket_setup import close_fd, inet_loopback_be
from encoding import base64_url_decode_nopad
from http_auth import FixedAuthClock
from jose import JwsSigner, JwsVerifier
from jwks import Jwk, parse_jwk_set, render_jwk_set
from relay import (
    Relay, TicketPolicy, bind_relay_listener_check, relay_bound_port, serve_one_iteration,
)
from secret_store import SecretValue

var seed = base64_url_decode_nopad("nWGxne_9WmC6hEr0kuwsxERJxWl7MmkZcDusAxyuf2A")
var published = List[Jwk]()
published.append(JwsSigner.eddsa(SecretValue(Span(seed))).public_jwk())
var relay = Relay[FixedAuthClock](
    TicketPolicy(
        issuer="https://id.example.test", audience="https://relay.example.test",
        environment_id="example",
    ),
    JwsVerifier("EdDSA", parse_jwk_set(render_jwk_set(published))),
    FixedAuthClock(1800000000),
)
var listen_fd = bind_relay_listener_check(inet_loopback_be(), UInt16(0))
assert_true(relay_bound_port(listen_fd) > 0)
var out = serve_one_iteration(relay, listen_fd)
assert_equal(out.accepted + out.handshakes_completed + out.frames_routed + out.conns_dropped, 0)
close_fd(listen_fd)
```
