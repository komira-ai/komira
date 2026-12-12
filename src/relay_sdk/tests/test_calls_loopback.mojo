# =============================================================================
# test_calls_loopback.mojo: `RelayClient` over real sockets on 127.0.0.1
#   against the real relay library, in this process.
# =============================================================================
#
# One `HttpServer` on an ephemeral loopback port serves `_Env`: `POST /token`
# is the issuer's token exchange of section 4.2 (below), and every other
# request goes to a real `relay.Relay`'s admin dispatch. The client runs on its
# own thread (komira_http_tls_e2e's `serve_while`); after each run the test
# owns the relay again and checks what the calls did to its table.
#
# The service token is real: oauth's `ClientCredentialSource` gets it from
# komira_test_issuer's client-credentials endpoint (in process, through
# `IssuerTokenTransport`), signed by the same derived key the relay trusts.
#
# The token exchange (`_Env._exchange`) keeps section 4.2's rules, in order:
# the client is authenticated by its assertion with komira_test_issuer's
# `ClientRegistry` (`invalid_client`; an `audience` the client may not ask
# for is `invalid_target`); a share outside the app's prefix is
# `invalid_target`; more than 16 shares, a malformed one or a `relay_max_age`
# outside 60 to 28800 is `invalid_request`; a `subject_token` that is not the
# issuer's `at+jwt` for this app and a person is `invalid_grant`. It signs the
# ticket claims of section 4.1 with the issuer's key and answers with an
# extra member, which the SDK ignores.
#
# What each test proves:
#   * test_grant_is_admitted_by_the_relay: a ticket from `grant` is admitted
#     by `Relay.admit` once, with the shares asked for, the app's own name as
#     its sub or the person's with a subject token, no shares for a socket to
#     bridge, the asked `max_age`; its `ticket_id` is the admitted `jti`, its
#     `expires_at` the `exp`, its URL `ws://` and `/v1/connect`; a second
#     admit is `ticket_reused`. The form arrived as section 4.2 writes it,
#     with no bearer token.
#   * test_grant_refusals: each issuer refusal comes back as `relay: <its
#     OAuth error>`: another app's share and another audience
#     (`invalid_target`), 17 shares and a `max_age` of 59 and 28801
#     (`invalid_request`), another app's person token and the app's own
#     token as a subject (`invalid_grant`), an unregistered client
#     (`invalid_client`); while 16 shares and a `max_age` of 60 and 28800
#     are granted.
#   * test_admin_calls_reach_the_relay: publish, send, list and close
#     against sockets opened with granted tickets: the counts the relay
#     answers, the exact signal and 4002 CLOSE bytes queued on each socket
#     and nothing on another app's, list's rows, filters and pages, close
#     by bridge, conn, sub and share; another app sees none of it.
#   * test_relay_refusals_raise_their_code: `share_forbidden` for publish,
#     list and close of another app's share, `bad_cursor` and `bad_limit`
#     for list, `no_route` for bridge (the relay has no bridges yet),
#     `token_invalid` for a service token of another audience and
#     `token_expired` for one past its `exp` by the relay's clock.
#   * test_local_failures: a token source that cannot get a token is
#     `no_service_token` before any request; a closed port is `unreachable`
#     for a POST and a GET; the constructor's URL and client-id refusals and
#     the https URL's `wss` dial URL.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from http_auth import FixedAuthClock
from http_client.client import HttpClient
from http_core.codec import HttpRequest, HttpResponse
from http_core.transport.kernel_tcp import KernelTcpConnector
from http_server.dispatch import RequestDispatcher
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig
from jose import ClaimPolicy, JwsVerifier, new_jti, verify_jwt
from json import JSON_STRING, write_i64_dec, write_json_string
from jwks import Jwk, parse_jwk_set, render_jwk_set
from oauth import (
    ClientCredentialSource,
    ClientCredentialsRequest,
    ClientMetadata,
    FormParams,
    parse_form,
    render_oauth_error,
)
from komira_http_tls_e2e import ClientLeg, DispatchServeLoop, serve_while
from komira_test_issuer import ClientRegistry, IssuerTokenTransport, TestIssuer, derived_key
from relay import (
    CONN_PHASE_CLOSING,
    CONN_PHASE_OPEN,
    TICKET_TYP,
    Relay,
    TicketPolicy,
    conn_name,
    is_share_id,
    share_app,
    signal_frame,
)

from relay_sdk import (
    BridgeId,
    CloseTarget,
    ConnFilter,
    ConnId,
    RelayClient,
    ShareId,
    Signal,
    TicketId,
)
from websocket import encode_close_code


comptime ISS = "https://id.example.test"
comptime ENV = "example"
comptime START: Int64 = 1800000000
comptime LEEWAY: Int64 = 30
comptime NOW: Int64 = START + LEEWAY
comptime SEED = "relay-sdk-issuer"
comptime PERSON_AUD = "https://app.example.test"
comptime ELSEWHERE = "https://elsewhere.example.test"
comptime PERSON = "u-7f3a"
comptime _REQUEST_TIMEOUT_US = 10_000_000

comptime _Client = RelayClient[KernelTcpConnector, IssuerTokenTransport, FixedAuthClock]
comptime _Loop = DispatchServeLoop[_Env]


# -----------------------------------------------------------------------------
# The issuer: keys, clients, and the token exchange beside the real relay.
# -----------------------------------------------------------------------------
def _issuer() raises -> TestIssuer:
    return TestIssuer(
        issuer=ISS, alg="ES256", typ="at+jwt", max_ttl_s=3600, leeway_s=0,
        publish_lead_s=0, seed=SEED, now=NOW,
    )


def _app_key_seed(app: String) -> String:
    return String("relay-sdk client ") + app


def _registry(base: String) raises -> ClientRegistry:
    """The apps `demo` and `other`, each allowed tokens for the relay and for
    `ELSEWHERE`."""
    var reg = ClientRegistry()
    for app in [String("demo"), String("other")]:
        var keys = List[Jwk]()
        keys.append(derived_key("ES256", _app_key_seed(app), 0).public_jwk())
        var record = ClientMetadata.with_jwks(
            client_id=app, client_name="", signing_alg="ES256", scope="relay",
            jwks=parse_jwk_set(render_jwk_set(keys)), resource_types=List[String](),
        )
        var resources: List[String] = [base.copy(), String(ELSEWHERE)]
        reg.register(record, resources)
    return reg^


def _oauth(code: String) -> HttpResponse:
    return _json(401 if code == "invalid_client" else 400, render_oauth_error(code))


def _json(status: Int, body: String) -> HttpResponse:
    var r = HttpResponse(Int32(status))
    r.headers[String("content-type")] = String("application/json")
    r.headers[String("content-length")] = String(body.byte_length())
    var bytes = List[UInt8]()
    bytes.extend(body.as_bytes())
    r.body = bytes^
    return r^


def _decimal(s: String) -> Int:
    """`s` as a non-negative decimal of at most 9 digits, else -1."""
    var b = s.as_bytes()
    if len(b) == 0 or len(b) > 9:
        return -1
    var v = 0
    for i in range(len(b)):
        if b[i] < UInt8(ord("0")) or b[i] > UInt8(ord("9")):
            return -1
        v = v * 10 + Int(b[i]) - ord("0")
    return v


struct _Env(RequestDispatcher):
    var relay: Relay[FixedAuthClock]
    var clock: FixedAuthClock
    var issuer: TestIssuer
    var clients: ClientRegistry
    var base: String
    var paths: List[String]
    var types: List[String]
    var auths: List[String]
    var bodies: List[String]

    def __init__(out self, base: String) raises:
        var iss = _issuer()
        # The relay starts at START and admits from START + LEEWAY, when the
        # issuer (at NOW) signs every ticket and token.
        var clock = FixedAuthClock(START)
        var relay = Relay[FixedAuthClock](
            TicketPolicy(issuer=ISS, audience=base, environment_id=ENV),
            JwsVerifier("ES256", parse_jwk_set(iss.jwks())),
            clock.share(),
        )
        clock.advance(LEEWAY)
        self.relay = relay^
        self.clock = clock^
        self.issuer = iss^
        self.clients = _registry(base)
        self.base = base.copy()
        self.paths = List[String]()
        self.types = List[String]()
        self.auths = List[String]()
        self.bodies = List[String]()

    def dispatch[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest) raises -> HttpResponse:
        self.paths.append(String(req.path))
        self.types.append(req.headers.get(String("content-type")).or_else(String("<absent>")))
        self.auths.append(req.headers.get(String("authorization")).or_else(String("<absent>")))
        self.bodies.append(String(from_utf8=Span(req.body)))
        if req.path == "/token":
            return self._exchange(String(from_utf8=Span(req.body)))
        return self.relay.dispatch[RT](reactor, req^)

    def _exchange(mut self, body: String) raises -> HttpResponse:
        var form: FormParams
        try:
            form = parse_form(body)
        except:
            return _oauth("invalid_request")
        if (
            form.get("grant_type").or_else("") != "urn:ietf:params:oauth:grant-type:token-exchange"
            or form.get("requested_token_type").or_else("") != "urn:komira:params:oauth:token-type:relay-ticket"
        ):
            return _oauth("invalid_request")
        var audience = form.get("audience").or_else("")
        var d = self.clients.authenticate(
            ClientCredentialsRequest(
                client_assertion=form.get("client_assertion").or_else(""), resource=audience, scope=""
            ),
            issuer=ISS,
            token_endpoint=self.base + "/token",
            now=self.issuer.now(),
            leeway_s=0,
        )
        if d.error.byte_length() > 0:
            return _oauth(d.error)
        var app = d.client_id.copy()
        if audience != self.base:
            return _oauth("invalid_target")
        var shares = List[String]()
        var raw = form.get("relay_shares").or_else("")
        if raw.byte_length() > 0:
            for part in raw.split(" "):
                shares.append(String(part))
        for s in shares:
            if share_app(s) != app:
                return _oauth("invalid_target")
        if len(shares) > 16:
            return _oauth("invalid_request")
        for s in shares:
            if not is_share_id(s):
                return _oauth("invalid_request")
        var max_age = _decimal(form.get("relay_max_age").or_else("7200"))
        if max_age < 60 or max_age > 28800:
            return _oauth("invalid_request")
        var sub = app.copy()
        var subject = form.get("subject_token")
        if subject:
            try:
                var jwt = verify_jwt(
                    subject.value(),
                    JwsVerifier("ES256", parse_jwk_set(self.issuer.jwks())),
                    ClaimPolicy(
                        issuer=ISS, audience=PERSON_AUD, accept_typ="at+jwt",
                        now=self.issuer.now(), leeway_s=0, max_ttl_s=3600,
                    ),
                )
                var c = jwt.claims.get("client_id")
                if c.kind != JSON_STRING or c.text != app or jwt.subject == app:
                    return _oauth("invalid_grant")
                sub = jwt.subject.copy()
            except:
                return _oauth("invalid_grant")
        var now = self.issuer.now()
        var claims = List[UInt8]()
        claims.extend(String('{"iss":').as_bytes())
        write_json_string(claims, ISS)
        claims.extend(String(',"aud":').as_bytes())
        write_json_string(claims, audience)
        claims.extend(String(',"env":').as_bytes())
        write_json_string(claims, ENV)
        claims.extend(String(',"sub":').as_bytes())
        write_json_string(claims, sub)
        claims.extend(String(',"app":').as_bytes())
        write_json_string(claims, app)
        claims.extend(String(',"shares":[').as_bytes())
        for i in range(len(shares)):
            if i > 0:
                claims.append(UInt8(ord(",")))
            write_json_string(claims, shares[i])
        claims.extend(String('],"max_age":').as_bytes())
        write_i64_dec(claims, Int64(max_age))
        claims.extend(String(',"iat":').as_bytes())
        write_i64_dec(claims, now)
        claims.extend(String(',"exp":').as_bytes())
        write_i64_dec(claims, now + 60)
        claims.extend(String(',"jti":').as_bytes())
        write_json_string(claims, new_jti())
        claims.append(UInt8(ord("}")))
        var ticket = self.issuer.sign_claims(String(unsafe_from_utf8=Span(claims)), Optional[String](TICKET_TYP))
        return _json(
            200,
            String('{"access_token":"') + ticket
            + '","issued_token_type":"urn:komira:params:oauth:token-type:relay-ticket",'
            + '"token_type":"N_A","expires_in":60,"x_later":"ignored"}',
        )


def _loop() raises -> _Loop:
    var server = HttpServer(HttpServerConfig.default_ephemeral(), Router())
    var base = String("http://127.0.0.1:") + String(Int(server.local_port()))
    return _Loop(server^, _Env(base))


# -----------------------------------------------------------------------------
# The client.
# -----------------------------------------------------------------------------
def _client(
    base: String,
    app: String,
    *,
    resource: String = "",
    down: Bool = False,
    now: Int64 = NOW,
) raises -> _Client:
    """`app`'s client of the relay at `base`, its service token for
    `resource` (the relay when empty), from a token source that fails when
    `down`, dated by a clock at `now`."""
    var iss = _issuer()
    var keys = List[Jwk]()
    keys.append(derived_key("ES256", _app_key_seed(app), 0).public_jwk())
    var record = ClientMetadata.with_jwks(
        client_id=app, client_name="", signing_alg="ES256", scope="relay",
        jwks=parse_jwk_set(render_jwk_set(keys)), resource_types=List[String](),
    )
    var resources: List[String] = [base.copy(), String(ELSEWHERE)]
    iss.register_client(record, resources)
    var transport = IssuerTokenTransport(iss^)
    transport.down = down
    var source = ClientCredentialSource[IssuerTokenTransport](
        transport^,
        derived_key("ES256", _app_key_seed(app), 0),
        client_id=app,
        token_endpoint=ISS + "/token",
        assertion_audience=ISS,
        resource=base if resource.byte_length() == 0 else resource,
        scope="",
    )
    return _Client(
        relay_url=base,
        issuer_token_url=base + "/token",
        client_id=app,
        assertion_signer=derived_key("ES256", _app_key_seed(app), 0),
        credentials=source^,
        http=HttpClient[KernelTcpConnector].with_request_timeout_us(KernelTcpConnector.new(), _REQUEST_TIMEOUT_US),
        clock=FixedAuthClock(now),
    )


def _person_token(app: String) raises -> String:
    """A person's access token the issuer gave to `app`."""
    var iss = _issuer()
    return iss.mint_user_token(subject=PERSON, audience=PERSON_AUD, client_id=app, scope="")


def _shares(names: List[String]) raises -> List[ShareId]:
    var out = List[ShareId]()
    for n in names:
        out.append(ShareId(n))
    return out^


@fieldwise_init
struct _Granted(Copyable, Movable):
    """What a test reads of a `Grant` (a Grant is not Copyable)."""

    var url: String
    var ticket_id: String
    var expires_at: Int64
    var subprotocols: List[String]


def _grant(
    mut c: _Client, names: List[String], subject: Optional[String] = None, max_age_s: Int = 7200
) -> Optional[_Granted]:
    try:
        var g = c.grant(_shares(names), subject, max_age_s)
        return Optional[_Granted](_Granted(g.url(), g.ticket_id().value(), g.expires_at(), g.subprotocols()))
    except:
        return Optional[_Granted]()


def _grant_error(
    mut c: _Client, names: List[String], subject: Optional[String] = None, max_age_s: Int = 7200
) -> String:
    try:
        _ = c.grant(_shares(names), subject, max_age_s)
        return String("granted")
    except e:
        return String(e)


def _head(g: _Granted) -> String:
    return (
        String("GET /v1/connect HTTP/1.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n")
        + "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n"
        + "Sec-WebSocket-Protocol: " + g.subprotocols[0] + ", " + g.subprotocols[1] + "\r\n\r\n"
    )


def _seventeen() -> List[String]:
    var out = List[String]()
    for i in range(17):
        out.append(String("demo/s") + String(i))
    return out^


# -----------------------------------------------------------------------------
# test_grant_is_admitted_by_the_relay
# -----------------------------------------------------------------------------
struct _GrantLeg(ClientLeg):
    var base: String
    var granted: List[Optional[_Granted]]

    def __init__(out self, base: String):
        self.base = base.copy()
        self.granted = List[Optional[_Granted]]()

    def run(mut self) raises:
        var c = _client(self.base, "demo")
        self.granted.append(_grant(c, [String("demo/a")]))
        self.granted.append(
            _grant(c, [String("demo/a"), String("demo/b")], Optional[String](_person_token("demo")), 600)
        )
        self.granted.append(_grant(c, List[String]()))


def test_grant_is_admitted_by_the_relay() raises:
    var loop = _loop()
    var leg = _GrantLeg(loop.dispatcher.base)
    serve_while(loop, leg)
    ref env = loop.dispatcher

    assert_equal(len(leg.granted), 3)
    for i in range(3):
        assert_true(Bool(leg.granted[i]), "grant " + String(i))
    ref own = leg.granted[0].value()
    assert_equal(own.url, env.base.replace("http://", "ws://") + "/v1/connect")
    assert_equal(own.expires_at, NOW + 60)
    assert_equal(own.subprotocols[0], "komira-relay.v1")
    assert_true(own.subprotocols[1].startswith("ticket."))

    var a = env.relay.admit(_head(own))
    assert_equal(a.code, "ok")
    ref t = a.ticket.value()
    assert_equal(t.jti, own.ticket_id)
    assert_equal(t.app, "demo")
    assert_equal(t.sub, "demo", "no subject token: the app's own name")
    assert_equal(len(t.shares), 1)
    assert_equal(t.shares[0], "demo/a")
    assert_equal(t.max_age_s, 7200)
    assert_equal(t.exp, own.expires_at)
    assert_equal(env.relay.admit(_head(own)).code, "ticket_reused")

    var p = env.relay.admit(_head(leg.granted[1].value()))
    assert_equal(p.code, "ok")
    assert_equal(p.ticket.value().sub, PERSON, "the subject token's person")
    assert_equal(len(p.ticket.value().shares), 2)
    assert_equal(p.ticket.value().shares[1], "demo/b")
    assert_equal(p.ticket.value().max_age_s, 600)

    var bare = env.relay.admit(_head(leg.granted[2].value()))
    assert_equal(bare.code, "ok")
    assert_equal(len(bare.ticket.value().shares), 0, "a ticket for a socket to bridge")

    # The form as it arrived: no bearer token, form-encoded, section 4.2's
    # fields; the assertion verified (the exchange answered).
    assert_equal(len(env.paths), 3)
    for i in range(3):
        assert_equal(env.paths[i], "/token")
        assert_equal(env.types[i], "application/x-www-form-urlencoded")
        assert_equal(env.auths[i], "<absent>")
    var first = parse_form(env.bodies[0])
    assert_equal(first.get("grant_type").value(), "urn:ietf:params:oauth:grant-type:token-exchange")
    assert_equal(first.get("requested_token_type").value(), "urn:komira:params:oauth:token-type:relay-ticket")
    assert_equal(first.get("audience").value(), env.base)
    assert_equal(first.get("relay_shares").value(), "demo/a")
    assert_equal(first.get("relay_max_age").value(), "7200")
    assert_false(Bool(first.get("subject_token")))
    assert_equal(
        first.get("client_assertion_type").value(), "urn:ietf:params:oauth:client-assertion-type:jwt-bearer"
    )
    var second = parse_form(env.bodies[1])
    assert_equal(second.get("relay_shares").value(), "demo/a demo/b")
    assert_equal(second.get("subject_token_type").value(), "urn:ietf:params:oauth:token-type:access_token")
    assert_equal(parse_form(env.bodies[2]).get("relay_shares").value(), "")


# -----------------------------------------------------------------------------
# test_grant_refusals
# -----------------------------------------------------------------------------
struct _RefusedGrantLeg(ClientLeg):
    var base: String
    var got: List[String]

    def __init__(out self, base: String):
        self.base = base.copy()
        self.got = List[String]()

    def run(mut self) raises:
        var c = _client(self.base, "demo")
        self.got.append(_grant_error(c, [String("other/x")]))
        self.got.append(_grant_error(c, _seventeen()))
        var sixteen = _seventeen()
        _ = sixteen.pop()
        self.got.append(_grant_error(c, sixteen))
        self.got.append(_grant_error(c, [String("demo/a")], max_age_s=59))
        self.got.append(_grant_error(c, [String("demo/a")], max_age_s=60))
        self.got.append(_grant_error(c, [String("demo/a")], max_age_s=28800))
        self.got.append(_grant_error(c, [String("demo/a")], max_age_s=28801))
        self.got.append(_grant_error(c, [String("demo/a")], Optional[String](_person_token("other"))))
        # The app's own token is not a person's.
        var iss = _issuer()
        var own = iss.mint_user_token(subject="demo", audience=PERSON_AUD, client_id="demo", scope="")
        self.got.append(_grant_error(c, [String("demo/a")], Optional[String](own)))
        var stranger = _client(self.base, "stranger")
        self.got.append(_grant_error(stranger, [String("stranger/a")]))


def test_grant_refusals() raises:
    var loop = _loop()
    var leg = _RefusedGrantLeg(loop.dispatcher.base)
    serve_while(loop, leg)
    var want: List[String] = [
        "relay: invalid_target",
        "relay: invalid_request",
        "granted",
        "relay: invalid_request",
        "granted",
        "granted",
        "relay: invalid_request",
        "relay: invalid_grant",
        "relay: invalid_grant",
        "relay: invalid_client",
    ]
    assert_equal(len(leg.got), len(want))
    for i in range(len(want)):
        assert_equal(leg.got[i], want[i], "call " + String(i))


# -----------------------------------------------------------------------------
# test_admin_calls_reach_the_relay
# -----------------------------------------------------------------------------
struct _SetupLeg(ClientLeg):
    """Grants the tickets the admin test's sockets open with."""

    var base: String
    var granted: List[Optional[_Granted]]

    def __init__(out self, base: String):
        self.base = base.copy()
        self.granted = List[Optional[_Granted]]()

    def run(mut self) raises:
        var demo = _client(self.base, "demo")
        self.granted.append(_grant(demo, [String("demo/a")]))
        self.granted.append(
            _grant(demo, [String("demo/a"), String("demo/b")], Optional[String](_person_token("demo")))
        )
        self.granted.append(_grant(demo, List[String]()))
        var other = _client(self.base, "other")
        self.granted.append(_grant(other, [String("other/x")]))


def _open(mut env: _Env, g: _Granted, fd: Int) raises -> Int:
    var a = env.relay.admit(_head(g))
    assert_equal(a.code, "ok")
    var id = env.relay.registry().register(Int32(fd))
    env.relay.registry().open_ticketed(id, a.ticket.value(), env.relay.now())
    return id


def _names(page_rows: List[String]) -> String:
    var out = String("")
    for i in range(len(page_rows)):
        if i > 0:
            out += ","
        out += page_rows[i]
    return out^


struct _AdminLeg(ClientLeg):
    var base: String
    var conns: List[String]
    var tickets: List[String]
    var got: List[String]

    def __init__(out self, base: String, var conns: List[String], var tickets: List[String]):
        self.base = base.copy()
        self.conns = conns^
        self.tickets = tickets^
        self.got = List[String]()

    def _list(mut self, mut c: _Client, filter: ConnFilter, token: String = "", limit: Int = 100) raises -> String:
        var page = c.list(filter, token, limit)
        var rows = List[String]()
        for r in page.conns:
            var shares = String("")
            for s in r.shares:
                shares += String("[") + s.value() + "]"
            rows.append(r.conn.value() + " " + r.sub + " " + r.ticket.value() + " " + shares)
        return _names(rows) + " | " + page.next_page_token

    def run(mut self) raises:
        var demo = _client(self.base, "demo")
        var other = _client(self.base, "other")
        var g1 = ConnId(self.conns[0])
        var g2 = ConnId(self.conns[1])
        var g3 = ConnId(self.conns[2])
        var o1 = ConnId(self.conns[3])
        self.got.append(String(demo.publish(ShareId("demo/a"), Signal("board", Optional[String]("c-1")))))
        self.got.append(String(demo.publish(ShareId("demo/b"), Signal("board"))))
        self.got.append(String(demo.send(g1, Signal("row:7"))))
        self.got.append(String(demo.send(o1, Signal("row:7"))))
        self.got.append(String(other.send(g1, Signal("row:7"))))
        self.got.append(self._list(demo, ConnFilter()))
        self.got.append(self._list(other, ConnFilter()))
        self.got.append(self._list(demo, ConnFilter(share=Optional[ShareId](ShareId("demo/b")))))
        self.got.append(self._list(demo, ConnFilter(sub=Optional[String](PERSON))))
        # Pages of one row, until the token is empty.
        var token = String("")
        var pages = 0
        while True:
            var page = demo.list(ConnFilter(), token, 1)
            pages += 1
            self.got.append(page.conns[0].conn.value() + " | " + page.next_page_token)
            token = page.next_page_token.copy()
            if token.byte_length() == 0 or pages > 3:
                break
        self.got.append(String(demo.close(CloseTarget.bridge(BridgeId("b_0000000000000001")))))
        self.got.append(String(other.close(CloseTarget.conn(g1))))
        self.got.append(String(demo.close(CloseTarget.conn(g3))))
        self.got.append(String(demo.close(CloseTarget.sub(PERSON))))
        self.got.append(String(demo.close(CloseTarget.share(ShareId("demo/a")))))
        self.got.append(self._list(demo, ConnFilter()))
        self.got.append(String(demo.publish(ShareId("demo/a"), Signal("board"))))


def test_admin_calls_reach_the_relay() raises:
    var loop = _loop()
    var setup = _SetupLeg(loop.dispatcher.base)
    serve_while(loop, setup)
    assert_equal(len(setup.granted), 4)
    var ids = List[Int]()
    var names = List[String]()
    var tickets = List[String]()
    for i in range(4):
        ref g = setup.granted[i].value()
        ids.append(_open(loop.dispatcher, g, 100 + i))
        names.append(conn_name(ids[i]))
        tickets.append(g.ticket_id.copy())
    var leg = _AdminLeg(loop.dispatcher.base, names.copy(), tickets.copy())
    serve_while(loop, leg)

    var g1 = names[0] + " demo " + tickets[0] + " [demo/a]"
    var g2 = names[1] + " " + PERSON + " " + tickets[1] + " [demo/a][demo/b]"
    var g3 = names[2] + " demo " + tickets[2] + " "
    var o1 = names[3] + " other " + tickets[3] + " [other/x]"
    var want: List[String] = [
        "2",
        "1",
        "1",
        "0",
        "0",
        g1 + "," + g2 + "," + g3 + " | ",
        o1 + " | ",
        g2 + " | ",
        g2 + " | ",
        names[0] + " | " + names[0],
        names[1] + " | " + names[1],
        names[2] + " | ",
        "0",
        "0",
        "1",
        "1",
        "1",
        " | ",
        "0",
    ]
    assert_equal(len(leg.got), len(want))
    for i in range(len(want)):
        assert_equal(leg.got[i], want[i], "call " + String(i))

    # What the calls queued on each socket, byte for byte.
    ref reg = loop.dispatcher.relay.registry()
    var stale_a = signal_frame(Optional[String]("demo/a"), "board", Optional[String]("c-1"))
    var stale_b = signal_frame(Optional[String]("demo/b"), "board", Optional[String]())
    var row = signal_frame(Optional[String](), "row:7", Optional[String]())
    var closing = encode_close_code(4002)
    var want_1 = stale_a.copy()
    want_1.extend(Span(row))
    want_1.extend(Span(closing))
    var want_2 = stale_a.copy()
    want_2.extend(Span(stale_b))
    want_2.extend(Span(closing))
    assert_true(reg.tx_snapshot(ids[0]) == want_1, "the app's own socket")
    assert_true(reg.tx_snapshot(ids[1]) == want_2, "the person's socket")
    assert_true(reg.tx_snapshot(ids[2]) == closing, "the socket with no shares gets only its CLOSE")
    assert_equal(reg.tx_len(ids[3]), 0, "another app's socket gets nothing")
    for i in range(3):
        assert_equal(reg.phase_of(ids[i]), CONN_PHASE_CLOSING)
    assert_equal(reg.phase_of(ids[3]), CONN_PHASE_OPEN)

    # Every admin request carried the app's bearer token and JSON.
    ref env = loop.dispatcher
    for i in range(len(env.paths)):
        if env.paths[i] == "/token":
            continue
        assert_true(env.auths[i].startswith("Bearer ey"), env.paths[i])
        if env.paths[i] != "/v1/conns":
            assert_equal(env.types[i], "application/json")


# -----------------------------------------------------------------------------
# test_relay_refusals_raise_their_code
# -----------------------------------------------------------------------------
def _try_publish(mut c: _Client, share: String) -> String:
    try:
        return String(c.publish(ShareId(share), Signal("board")))
    except e:
        return String(e)


def _try_list(mut c: _Client, filter: ConnFilter, token: String = "", limit: Int = 100) -> String:
    try:
        return String(len(c.list(filter, token, limit).conns))
    except e:
        return String(e)


def _try_close(mut c: _Client, target: CloseTarget) -> String:
    try:
        return String(c.close(target))
    except e:
        return String(e)


def _try_bridge(mut c: _Client) -> String:
    try:
        return c.bridge(TicketId("AAAAAAAAAAAAAAAA"), TicketId("BBBBBBBBBBBBBBBB")).value()
    except e:
        return String(e)


struct _RefusalLeg(ClientLeg):
    var base: String
    var got: List[String]

    def __init__(out self, base: String):
        self.base = base.copy()
        self.got = List[String]()

    def run(mut self) raises:
        var c = _client(self.base, "demo")
        self.got.append(_try_publish(c, "other/x"))
        self.got.append(_try_list(c, ConnFilter(share=Optional[ShareId](ShareId("other/x")))))
        self.got.append(_try_close(c, CloseTarget.share(ShareId("other/x"))))
        self.got.append(_try_list(c, ConnFilter(), "nope"))
        self.got.append(_try_list(c, ConnFilter(), "", 0))
        self.got.append(_try_list(c, ConnFilter(), "", 501))
        self.got.append(_try_bridge(c))
        var elsewhere = _client(self.base, "demo", resource=ELSEWHERE)
        self.got.append(_try_publish(elsewhere, "demo/a"))


struct _ExpiredLeg(ClientLeg):
    var base: String
    var got: List[String]

    def __init__(out self, base: String):
        self.base = base.copy()
        self.got = List[String]()

    def run(mut self) raises:
        # The client's clock says the token is fresh; the relay's says it
        # expired an hour and a leeway ago.
        var c = _client(self.base, "demo")
        self.got.append(_try_publish(c, "demo/a"))


def test_relay_refusals_raise_their_code() raises:
    var loop = _loop()
    var leg = _RefusalLeg(loop.dispatcher.base)
    serve_while(loop, leg)
    var want: List[String] = [
        "relay: share_forbidden",
        "relay: share_forbidden",
        "relay: share_forbidden",
        "relay: bad_cursor",
        "relay: bad_limit",
        "0",
        "relay: no_route",
        "relay: token_invalid",
    ]
    assert_equal(len(leg.got), len(want))
    for i in range(len(want)):
        assert_equal(leg.got[i], want[i], "call " + String(i))

    loop.dispatcher.clock.advance(3600 + LEEWAY + 1)
    var late = _ExpiredLeg(loop.dispatcher.base)
    serve_while(loop, late)
    assert_equal(late.got[0], "relay: token_expired")


# -----------------------------------------------------------------------------
# test_local_failures
# -----------------------------------------------------------------------------
def _closed_port() raises -> UInt16:
    var s = HttpServer(HttpServerConfig.default_ephemeral(), Router())
    var port = s.local_port()
    _ = s^
    return port


def _construct_error(relay_url: String, issuer_token_url: String, client_id: String) -> String:
    try:
        var iss = _issuer()
        var source = ClientCredentialSource[IssuerTokenTransport](
            IssuerTokenTransport(iss^),
            derived_key("ES256", _app_key_seed("demo"), 0),
            client_id="demo",
            token_endpoint=ISS + "/token",
            assertion_audience=ISS,
            resource="https://relay.example.test",
            scope="",
        )
        var c = _Client(
            relay_url=relay_url,
            issuer_token_url=issuer_token_url,
            client_id=client_id,
            assertion_signer=derived_key("ES256", _app_key_seed("demo"), 0),
            credentials=source^,
            http=HttpClient[KernelTcpConnector].with_request_timeout_us(KernelTcpConnector.new(), _REQUEST_TIMEOUT_US),
            clock=FixedAuthClock(NOW),
        )
        return String("ok ") + c.connect_url()
    except e:
        return String(e)


def test_local_failures() raises:
    # No request is sent: the token source fails first, so the relay URL
    # names no listener and is never dialled.
    var down = _client("http://127.0.0.1:9", "demo", down=True)
    assert_equal(_try_publish(down, "demo/a"), "relay: no_service_token")
    assert_equal(_try_list(down, ConnFilter()), "relay: no_service_token")
    assert_equal(down.credentials().transport().posts, 2, "asked twice, sent nothing")

    var base = String("http://127.0.0.1:") + String(Int(_closed_port()))
    var gone = _client(base, "demo")
    assert_equal(_try_publish(gone, "demo/a"), "relay: unreachable")
    assert_equal(_try_list(gone, ConnFilter()), "relay: unreachable")
    assert_equal(_grant_error(gone, [String("demo/a")]), "relay: unreachable")

    var token = "https://id.example.test/token"
    assert_equal(
        _construct_error("https://relay.example.test:8443", token, "demo"),
        "ok wss://relay.example.test:8443/v1/connect",
    )
    assert_equal(_construct_error("https://relay.example.test", token, "demo"), "ok wss://relay.example.test/v1/connect")
    assert_equal(_construct_error("http://127.0.0.1:8080", "http://127.0.0.1:8080/token", "demo"), "ok ws://127.0.0.1:8080/v1/connect")
    var bad_relay = "relay: bad_relay_url"
    assert_equal(_construct_error("http://relay.example.test", token, "demo"), bad_relay, "plain http to another host")
    assert_equal(_construct_error("http://192.0.2.1:80", token, "demo"), bad_relay)
    assert_equal(_construct_error("https://relay.example.test/", token, "demo"), bad_relay, "a trailing slash")
    assert_equal(_construct_error("https://relay.example.test/v1", token, "demo"), bad_relay, "a path")
    assert_equal(_construct_error("https://u@relay.example.test", token, "demo"), bad_relay, "a user")
    assert_equal(_construct_error("https://relay.example.test?a=1", token, "demo"), bad_relay, "a query")
    assert_equal(_construct_error("https://relay.example.test#f", token, "demo"), bad_relay, "a fragment")
    assert_equal(_construct_error("wss://relay.example.test", token, "demo"), bad_relay, "another scheme")
    assert_equal(_construct_error("", token, "demo"), bad_relay, "empty")
    assert_equal(_construct_error("HTTPS://relay.example.test", token, "demo"), bad_relay, "an upper-case scheme")
    assert_equal(_construct_error("HTTP://127.0.0.1:8080", token, "demo"), bad_relay, "an upper-case plain scheme")
    var bad_token = "relay: bad_issuer_token_url"
    var relay = "https://relay.example.test"
    assert_equal(_construct_error(relay, "https://id.example.test", "demo"), "ok wss://relay.example.test/v1/connect")
    assert_equal(_construct_error(relay, "https://id.example.test/a/token/", "demo"), "ok wss://relay.example.test/v1/connect")
    assert_equal(_construct_error(relay, "http://id.example.test/token", "demo"), bad_token, "plain http")
    assert_equal(_construct_error(relay, "https://id.example.test/token?x=1", "demo"), bad_token, "a query")
    assert_equal(_construct_error(relay, "https://id.example.test/token#f", "demo"), bad_token, "a fragment")
    assert_equal(_construct_error(relay, "https://u:p@id.example.test/token", "demo"), bad_token, "a user")
    assert_equal(_construct_error(relay, "id.example.test/token", "demo"), bad_token, "no scheme")
    assert_equal(_construct_error(relay, "Https://id.example.test/token", "demo"), bad_token, "an upper-case scheme")
    assert_equal(_construct_error(relay, token, "Demo"), "relay: bad_client_id")
    assert_equal(_construct_error(relay, token, ""), "relay: bad_client_id")


def main() raises:
    test_grant_is_admitted_by_the_relay()
    test_grant_refusals()
    test_admin_calls_reach_the_relay()
    test_relay_refusals_raise_their_code()
    test_local_failures()
    print("PASS relay_sdk test_calls_loopback")
