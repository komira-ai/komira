# =============================================================================
# src/relay_sdk/client.mojo
#   `RelayClient`: an app's six relay calls over http_client
#   (docs/design/environment_relay.md, section 5.1).
# =============================================================================
#
#   grant    POST <issuer token URL>   the token exchange of section 4.2
#   publish  POST <relay>/v1/publish
#   send     POST <relay>/v1/send
#   bridge   POST <relay>/v1/bridges
#   close    POST <relay>/v1/close
#   list     GET  <relay>/v1/conns?...
#
# The five relay calls carry `Authorization: Bearer <service token>`, the
# app's own access token for the relay's audience, which oauth's
# `ClientCredentialSource` holds and refreshes; the client asks it for the
# token on every call, at the clock's time. `grant` authenticates the app to
# the issuer with a `private_key_jwt` assertion that jose's
# `mint_client_assertion` signs with the app's key (`iss` and `sub` the
# client id, `aud` the issuer's token URL, 60 seconds), and asks for a ticket
# whose `audience` is the relay's URL. The bytes of every request and reply
# are wire.mojo's.
#
# THE URLS. The relay's URL is `https://host[:port]`, and the issuer's token
# URL any https URL. For a test, either may be plain `http://127.0.0.1:port`;
# no other host is accepted over plain http, because the service token and
# the client assertion would cross the network in clear. A URL with a user,
# a query or a fragment, a scheme not written in lower case, or a relay URL
# with a path, is refused. The
# connector `C` follows the scheme (http_client refuses an https URL over a
# plaintext connector, and the reverse). `Grant.url()` is the relay's URL with
# the `wss` scheme (`ws` for plain http) and the path `/v1/connect`.
#
# ERRORS. Every refusal raises an Error whose text is `relay: <code>`:
#   * a value made with a bad grammar: the codes of ids.mojo;
#   * the relay's refusal: its code; the issuer's: its OAuth `error`;
#     a reply the SDK cannot read: `bad_reply`; a grant whose ticket it
#     cannot read: `ticket_malformed` (wire.mojo, grant.mojo);
#   * no service token could be had (the token source raised):
#     `no_service_token`;
#   * the request got no answer (no connection, a timeout, a body that is
#     not UTF-8): `unreachable`.
# No text carries a token, a ticket, an assertion or a byte of a reply but a
# code. The constructor raises `relay: bad_relay_url`,
# `relay: bad_issuer_token_url` or `relay: bad_client_id` (an id outside the
# app-name grammar), checked once when the app starts.
#
# Nothing is retried: each call is one request. The deadline of a call is the
# `HttpClient`'s, which the caller configures.
#
# ENCAPSULATION: values in and out; the signer, the token source and the HTTP
# client are moved in and never leave. No pointer crosses this file's API.
# =============================================================================

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from http_auth import AuthClock
from http_client.body import BytesBody, EmptyBody
from http_client.client import HttpClient, build_get_request, build_request_with_body
from http_client.header_map import HeaderMap
from http_client.url import Url
from http_core.codec.types import HttpMethod
from http_core.transport.io_stream import Connector
from jose import JwsSigner, mint_client_assertion
from oauth import ClientCredentialSource, TokenEndpointTransport
from relay import CONNECT_PATH, is_app_name

from .grant import Grant, read_grant_reply
from .ids import BridgeId, BridgeOptions, CloseTarget, ConnFilter, ConnId, ShareId, Signal, TicketId
from .wire import (
    ConnPage,
    bridge_body,
    close_body,
    grant_form,
    list_query,
    publish_body,
    read_bridge_reply,
    read_count_reply,
    read_page_reply,
    send_body,
)


comptime JSON_CONTENT_TYPE: String = "application/json"
comptime FORM_CONTENT_TYPE: String = "application/x-www-form-urlencoded"
comptime LOOPBACK_HOST: String = "127.0.0.1"
# The lifetime of the client assertion `grant` signs, in seconds.
comptime GRANT_ASSERTION_TTL_S: Int64 = 60
# The default `max_age` of a granted ticket's socket, in seconds.
comptime GRANT_DEFAULT_MAX_AGE_S: Int = 7200


def _url_allowed(url: Url, path_allowed: Bool) -> Bool:
    """https to any host, or http to 127.0.0.1; no user, query or fragment;
    a path only when `path_allowed`."""
    if url.userinfo.byte_length() > 0 or url.query.byte_length() > 0 or url.fragment.byte_length() > 0:
        return False
    if not path_allowed and url.path != "/":
        return False
    if url.is_https():
        return True
    return url.host == LOOPBACK_HOST


def _check_url(text: String, path_allowed: Bool, code: String) raises:
    """Raises `relay: <code>` unless `_url_allowed` holds; the scheme is
    written in lower case (the URL is sent as the relay's audience and turned
    into the dial URL as written), and a URL without a path must not end in
    `/`, so `<url>/v1/...` has one slash."""
    var ok = (path_allowed or not text.endswith("/")) and (
        text.startswith("https://") or text.startswith("http://")
    )
    if ok:
        try:
            ok = _url_allowed(Url.parse(text), path_allowed)
        except:
            ok = False
    if not ok:
        raise Error(String("relay: ") + code)


@fieldwise_init
struct _Reply(Movable):
    var status: Int
    var body: String


struct RelayClient[C: Connector, T: TokenEndpointTransport, K: AuthClock](Movable):
    """An app's six relay calls (see the file header).

    - `C`: the connector `HttpClient` dials (TLS for https, plaintext for a
      loopback test).
    - `T`: the transport of the app's `ClientCredentialSource`.
    - `K`: the clock that dates the service token and the grant's assertion."""

    var _relay_url: String
    var _issuer_token_url: String
    var _client_id: String
    var _signer: JwsSigner
    var _credentials: ClientCredentialSource[Self.T]
    var _http: HttpClient[Self.C]
    var _clock: Self.K
    var _rt: BlockingRuntime[NoopSink]

    def __init__(
        out self,
        *,
        relay_url: String,
        issuer_token_url: String,
        client_id: String,
        var assertion_signer: JwsSigner,
        var credentials: ClientCredentialSource[Self.T],
        var http: HttpClient[Self.C],
        var clock: Self.K,
    ) raises:
        """Raises `relay: bad_relay_url`, `relay: bad_issuer_token_url` or
        `relay: bad_client_id` (see the file header)."""
        _check_url(relay_url, False, "bad_relay_url")
        _check_url(issuer_token_url, True, "bad_issuer_token_url")
        if not is_app_name(client_id):
            raise Error("relay: bad_client_id")
        self._relay_url = relay_url.copy()
        self._issuer_token_url = issuer_token_url.copy()
        self._client_id = client_id.copy()
        self._signer = assertion_signer^
        self._credentials = credentials^
        self._http = http^
        self._clock = clock^
        self._rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))

    def credentials(mut self) -> ref [self._credentials] ClientCredentialSource[Self.T]:
        """The app's service-token source."""
        return self._credentials

    def connect_url(self) -> String:
        """The URL a client dials with a ticket (`Grant.url()`)."""
        var n = self._relay_url.byte_length()
        if self._relay_url.startswith("https://"):
            return String("wss://") + String(self._relay_url[byte=8:n]) + CONNECT_PATH
        return String("ws://") + String(self._relay_url[byte=7:n]) + CONNECT_PATH

    # -------------------------------------------------------------------------
    # The six calls.
    # -------------------------------------------------------------------------
    def grant(
        mut self,
        shares: List[ShareId],
        subject_token: Optional[String] = None,
        max_age_s: Int = GRANT_DEFAULT_MAX_AGE_S,
    ) raises -> Grant:
        """A ticket for `shares` (none for a socket to bridge), naming the
        person of `subject_token` when given, else the app itself."""
        var assertion = mint_client_assertion(
            self._signer,
            client_id=self._client_id,
            audience=self._issuer_token_url,
            now=self._clock.now_unix_seconds(),
            ttl_s=GRANT_ASSERTION_TTL_S,
        )
        var form = grant_form(
            audience=self._relay_url,
            shares=shares,
            max_age_s=max_age_s,
            subject_token=subject_token,
            client_assertion=assertion,
        )
        var headers = HeaderMap()
        headers.append(String("Content-Type"), String(FORM_CONTENT_TYPE))
        headers.append(String("Accept"), String("application/json"))
        var reply = self._post(self._issuer_token_url.copy(), headers^, form)
        return read_grant_reply(reply.status, reply.body, self.connect_url())

    def publish(mut self, share: ShareId, signal: Signal) raises -> Int:
        """Push `signal` to every socket of `share`; the number of sockets
        it was queued for (a count, not an acknowledgement)."""
        var reply = self._admin_post("/v1/publish", publish_body(share, signal))
        return read_count_reply(reply.status, reply.body, "delivered")

    def send(mut self, conn: ConnId, signal: Signal) raises -> Int:
        """Push `signal` to one socket: 1, or 0 when it is gone, not the
        caller's, or bridged."""
        var reply = self._admin_post("/v1/send", send_body(conn, signal))
        return read_count_reply(reply.status, reply.body, "delivered")

    def bridge(mut self, a: TicketId, b: TicketId, options: BridgeOptions = BridgeOptions()) raises -> BridgeId:
        """Pair the sockets of tickets `a` and `b`, two tickets with no
        shares; the bridge's id."""
        var reply = self._admin_post("/v1/bridges", bridge_body(a, b, options))
        return read_bridge_reply(reply.status, reply.body)

    def close(mut self, target: CloseTarget) raises -> Int:
        """Close the caller's sockets that `target` names, each with 4002;
        how many were closed."""
        var reply = self._admin_post("/v1/close", close_body(target))
        return read_count_reply(reply.status, reply.body, "closed")

    def list(mut self, filter: ConnFilter, page_token: String = "", limit: Int = 100) raises -> ConnPage:
        """A page of the caller's open connections, in `conn` order. Pass
        the page's `next_page_token` for the next page; it is empty on the
        last."""
        var bearer = self._bearer()
        var url = self._url("/v1/conns")
        url.query = list_query(filter, page_token, limit)
        var headers = HeaderMap()
        headers.append(String("Authorization"), bearer^)
        headers.append(String("Accept"), String("application/json"))
        var reply: _Reply
        try:
            var req = build_get_request(url^, headers^)
            ref reactor = self._rt.reactor()
            var resp = self._http.send_buffered[BlockingRuntime[NoopSink], EmptyBody](req^, reactor)
            reply = _Reply(Int(resp.status), _utf8(resp.body.take_bytes()))
        except:
            raise Error("relay: unreachable")
        return read_page_reply(reply.status, reply.body)

    # -------------------------------------------------------------------------
    # The plumbing.
    # -------------------------------------------------------------------------
    def _bearer(mut self) raises -> String:
        try:
            return String("Bearer ") + self._credentials.access_token(self._clock.now_unix_seconds())
        except:
            raise Error("relay: no_service_token")

    def _url(self, path: String) raises -> Url:
        var url = Url.parse(self._relay_url)
        url.path = path.copy()
        return url^

    def _admin_post(mut self, path: String, body: String) raises -> _Reply:
        var bearer = self._bearer()
        var headers = HeaderMap()
        headers.append(String("Authorization"), bearer^)
        headers.append(String("Content-Type"), String(JSON_CONTENT_TYPE))
        headers.append(String("Accept"), String("application/json"))
        return self._post(self._relay_url + path, headers^, body)

    def _post(mut self, url: String, var headers: HeaderMap, body: String) raises -> _Reply:
        try:
            var req = build_request_with_body[BytesBody](
                HttpMethod.post(), Url.parse(url), headers^, BytesBody.from_str(body)
            )
            ref reactor = self._rt.reactor()
            var resp = self._http.send_buffered[BlockingRuntime[NoopSink], BytesBody](req^, reactor)
            return _Reply(Int(resp.status), _utf8(resp.body.take_bytes()))
        except:
            raise Error("relay: unreachable")


def _utf8(var bytes: List[UInt8]) raises -> String:
    return String(from_utf8=Span(bytes))
