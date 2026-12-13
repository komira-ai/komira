# =============================================================================
# test_signal_fake_relay.mojo: `RelayInboxSignal` over a real socket on
#   127.0.0.1 against a fake relay that answers what each test scripts.
# =============================================================================
#
# One `HttpServer` on an ephemeral loopback port serves `_FakeRelay`, which
# keeps every request (path, authorization, body) and answers with the next
# of its scripted replies. The port runs on its own thread
# (komira_http_tls_e2e's `serve_while`). The service token is real:
# oauth's `ClientCredentialSource` gets it from komira_test_issuer in this
# process; the fake relay does not check it.
#
# What each test proves:
#   * test_one_signal_per_person: a person named twice is published once, in
#     order; each request is to `/v1/publish` with the service's bearer
#     token and exactly `{"share":"notifications/inbox/<sub>","ref":"inbox"}`;
#     the report sums the sockets the relay answered; an empty list sends
#     nothing; nothing is named.
#   * test_a_failing_relay_never_raises: a refusal on the first call ends the
#     round with every person failed and one request sent; a refusal after a
#     success keeps the success and fails the rest; a reply that is not the
#     relay's is `relay: bad_reply`; each such call is named in exactly one
#     line, kept as `last_failure`.
#   * test_a_bad_sub_fails_only_that_person: a sub that cannot be read is
#     failed and named, and the people around it are still signalled.
#   * test_the_first_failure_is_the_one_reported: two bad subs, then a
#     relay refusal, in one call: every person failed, one request sent, one
#     line, and the failure reported is the first (`relay: bad_body`).
#   * test_relay_outage: a relay with no listener (`relay: unreachable`) and
#     a service token that cannot be had (`relay: no_service_token`) fail
#     every person, raise nothing, and are named once per call.
#   * test_construction_refuses_a_bad_app: the service's app name is
#     accepted; an upper-case or empty one, which no share can start with, is
#     refused at construction as `relay: bad_share`.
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
from jwks import Jwk, parse_jwk_set, render_jwk_set
from oauth import ClientCredentialSource, ClientMetadata
from komira_http_tls_e2e import ClientLeg, DispatchServeLoop, serve_while
from komira_test_issuer import IssuerTokenTransport, TestIssuer, derived_key
from relay_sdk import RelayClient

from notify_signal import RelayInboxSignal


comptime ISS = "https://id.example.test"
comptime NOW: Int64 = 1800000030
comptime SEED = "notify-signal-issuer"
comptime APP = "notifications"
comptime _REQUEST_TIMEOUT_US = 10_000_000

comptime _Client = RelayClient[KernelTcpConnector, IssuerTokenTransport, FixedAuthClock]
comptime _Port = RelayInboxSignal[KernelTcpConnector, IssuerTokenTransport, FixedAuthClock]
comptime _Loop = DispatchServeLoop[_FakeRelay]


def _json(status: Int, body: String) -> HttpResponse:
    var r = HttpResponse(Int32(status))
    r.headers[String("content-type")] = String("application/json")
    r.headers[String("content-length")] = String(body.byte_length())
    var bytes = List[UInt8]()
    bytes.extend(body.as_bytes())
    r.body = bytes^
    return r^


@fieldwise_init
struct _Reply(Copyable, Movable):
    var status: Int
    var body: String


struct _FakeRelay(RequestDispatcher):
    var base: String
    var replies: List[_Reply]
    var next: Int
    var paths: List[String]
    var auths: List[String]
    var bodies: List[String]

    def __init__(out self, base: String):
        self.base = base.copy()
        self.replies = List[_Reply]()
        self.next = 0
        self.paths = List[String]()
        self.auths = List[String]()
        self.bodies = List[String]()

    def dispatch[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest) raises -> HttpResponse:
        self.paths.append(String(req.path))
        self.auths.append(req.headers.get(String("authorization")).or_else(String("<absent>")))
        self.bodies.append(String(from_utf8=Span(req.body)))
        if self.next >= len(self.replies):
            return _json(500, '{"code":"unscripted","message":"m"}')
        var r = self.replies[self.next].copy()
        self.next += 1
        return _json(r.status, r.body)


def _loop() raises -> _Loop:
    var server = HttpServer(HttpServerConfig.default_ephemeral(), Router())
    var base = String("http://127.0.0.1:") + String(Int(server.local_port()))
    return _Loop(server^, _FakeRelay(base))


def _app_key_seed() -> String:
    return String("notify-signal client ") + APP


def _port(base: String, *, app: String = APP, down: Bool = False) raises -> _Port:
    """The service's port to the relay at `base`, its service token from a
    token source that fails when `down`."""
    var iss = TestIssuer(
        issuer=ISS, alg="ES256", typ="at+jwt", max_ttl_s=3600, leeway_s=0,
        publish_lead_s=0, seed=SEED, now=NOW,
    )
    var keys = List[Jwk]()
    keys.append(derived_key("ES256", _app_key_seed(), 0).public_jwk())
    var record = ClientMetadata.with_jwks(
        client_id=APP, client_name="", signing_alg="ES256", scope="relay",
        jwks=parse_jwk_set(render_jwk_set(keys)), resource_types=List[String](),
    )
    var resources: List[String] = [base.copy()]
    iss.register_client(record, resources)
    var transport = IssuerTokenTransport(iss^)
    transport.down = down
    var source = ClientCredentialSource[IssuerTokenTransport](
        transport^,
        derived_key("ES256", _app_key_seed(), 0),
        client_id=APP,
        token_endpoint=ISS + "/token",
        assertion_audience=ISS,
        resource=base,
        scope="",
    )
    var client = _Client(
        relay_url=base,
        issuer_token_url=base + "/token",
        client_id=APP,
        assertion_signer=derived_key("ES256", _app_key_seed(), 0),
        credentials=source^,
        http=HttpClient[KernelTcpConnector].with_request_timeout_us(KernelTcpConnector.new(), _REQUEST_TIMEOUT_US),
        clock=FixedAuthClock(NOW),
    )
    return _Port(client^, app)


def _publish(sub: String) -> String:
    return String('{"share":"notifications/inbox/') + sub + '","ref":"inbox"}'


# -----------------------------------------------------------------------------
# A leg that runs a list of calls on one port and keeps what each came to.
# -----------------------------------------------------------------------------
struct _CallsLeg(ClientLeg):
    var base: String
    var calls: List[List[String]]
    var reports: List[String]
    var named: List[Int]
    var lines: List[String]

    def __init__(out self, base: String, var calls: List[List[String]]):
        self.base = base.copy()
        self.calls = calls^
        self.reports = List[String]()
        self.named = List[Int]()
        self.lines = List[String]()

    def run(mut self) raises:
        var port = _port(self.base)
        for c in self.calls:
            self.reports.append(String(port.inbox_stale(c)))
            self.named.append(port.failures_named())
            self.lines.append(port.last_failure())


def _people(a: String, b: String = "", c: String = "") -> List[String]:
    var out = List[String]()
    for p in [a, b, c]:
        if p.byte_length() > 0:
            out.append(p)
    return out^


# -----------------------------------------------------------------------------
# test_one_signal_per_person
# -----------------------------------------------------------------------------
def test_one_signal_per_person() raises:
    var loop = _loop()
    loop.dispatcher.replies.append(_Reply(200, '{"delivered":2}'))
    loop.dispatcher.replies.append(_Reply(200, '{"delivered":0}'))
    loop.dispatcher.replies.append(_Reply(200, '{"delivered":1,"x_later":"ignored"}'))
    var calls = List[List[String]]()
    calls.append(_people("u-a", "u-b", "u-a"))
    calls.append(List[String]())
    calls.append(_people("u-c"))
    var leg = _CallsLeg(loop.dispatcher.base, calls^)
    serve_while(loop, leg)

    assert_equal(leg.reports[0], "people=2 signalled=2 sockets=2 failed=0")
    assert_equal(leg.reports[1], "people=0 signalled=0 sockets=0 failed=0")
    assert_equal(leg.reports[2], "people=1 signalled=1 sockets=1 failed=0")
    for i in range(3):
        assert_equal(leg.named[i], 0)
        assert_equal(leg.lines[i], "")
    ref relay = loop.dispatcher
    var want: List[String] = [_publish("u-a"), _publish("u-b"), _publish("u-c")]
    assert_equal(len(relay.bodies), len(want), "one request per distinct person, none for an empty list")
    for i in range(len(want)):
        assert_equal(relay.paths[i], "/v1/publish")
        assert_true(relay.auths[i].startswith("Bearer ey"), "the service token")
        assert_equal(relay.bodies[i], want[i], "request " + String(i))


# -----------------------------------------------------------------------------
# test_a_failing_relay_never_raises
# -----------------------------------------------------------------------------
def test_a_failing_relay_never_raises() raises:
    var loop = _loop()
    loop.dispatcher.replies.append(_Reply(503, '{"code":"keys_unavailable","message":"m"}'))
    loop.dispatcher.replies.append(_Reply(200, '{"delivered":3}'))
    loop.dispatcher.replies.append(_Reply(403, '{"code":"share_forbidden","message":"m"}'))
    loop.dispatcher.replies.append(_Reply(200, "ok"))
    var calls = List[List[String]]()
    calls.append(_people("u-a", "u-b", "u-c"))
    calls.append(_people("u-a", "u-b", "u-c"))
    calls.append(_people("u-d"))
    var leg = _CallsLeg(loop.dispatcher.base, calls^)
    serve_while(loop, leg)

    assert_equal(leg.reports[0], "people=3 signalled=0 sockets=0 failed=3 failure=relay: keys_unavailable")
    assert_equal(leg.reports[1], "people=3 signalled=1 sockets=3 failed=2 failure=relay: share_forbidden")
    assert_equal(leg.reports[2], "people=1 signalled=0 sockets=0 failed=1 failure=relay: bad_reply")
    assert_equal(leg.named[0], 1)
    assert_equal(leg.named[1], 2)
    assert_equal(leg.named[2], 3, "one line per failed call")
    assert_equal(leg.lines[0], "notify_signal: 3 of 3 inbox signals not sent: relay: keys_unavailable")
    assert_equal(leg.lines[1], "notify_signal: 2 of 3 inbox signals not sent: relay: share_forbidden")
    assert_equal(leg.lines[2], "notify_signal: 1 of 1 inbox signals not sent: relay: bad_reply")
    ref relay = loop.dispatcher
    var want: List[String] = [_publish("u-a"), _publish("u-a"), _publish("u-b"), _publish("u-d")]
    assert_equal(len(relay.bodies), len(want), "nobody is tried after the relay failed a call")
    for i in range(len(want)):
        assert_equal(relay.bodies[i], want[i], "request " + String(i))


# -----------------------------------------------------------------------------
# test_a_bad_sub_fails_only_that_person
# -----------------------------------------------------------------------------
def test_a_bad_sub_fails_only_that_person() raises:
    var loop = _loop()
    loop.dispatcher.replies.append(_Reply(200, '{"delivered":1}'))
    loop.dispatcher.replies.append(_Reply(200, '{"delivered":1}'))
    var calls = List[List[String]]()
    calls.append(_people("u-a", "u b", "u-c"))
    var leg = _CallsLeg(loop.dispatcher.base, calls^)
    serve_while(loop, leg)

    assert_equal(leg.reports[0], "people=3 signalled=2 sockets=2 failed=1 failure=relay: bad_body")
    assert_equal(leg.named[0], 1)
    assert_equal(leg.lines[0], "notify_signal: 1 of 3 inbox signals not sent: relay: bad_body")
    ref relay = loop.dispatcher
    assert_equal(len(relay.bodies), 2)
    assert_equal(relay.bodies[0], _publish("u-a"))
    assert_equal(relay.bodies[1], _publish("u-c"))


def test_the_first_failure_is_the_one_reported() raises:
    var loop = _loop()
    loop.dispatcher.replies.append(_Reply(503, '{"code":"keys_unavailable","message":"m"}'))
    var calls = List[List[String]]()
    calls.append(_people("u b", "u c", "u-a"))
    var leg = _CallsLeg(loop.dispatcher.base, calls^)
    serve_while(loop, leg)

    assert_equal(leg.reports[0], "people=3 signalled=0 sockets=0 failed=3 failure=relay: bad_body")
    assert_equal(leg.named[0], 1)
    ref relay = loop.dispatcher
    assert_equal(len(relay.bodies), 1)
    assert_equal(relay.bodies[0], _publish("u-a"))


# -----------------------------------------------------------------------------
# test_relay_outage
# -----------------------------------------------------------------------------
def _closed_port() raises -> UInt16:
    var s = HttpServer(HttpServerConfig.default_ephemeral(), Router())
    var port = s.local_port()
    _ = s^
    return port


def test_relay_outage() raises:
    var gone = _port(String("http://127.0.0.1:") + String(Int(_closed_port())))
    var r = gone.inbox_stale(_people("u-a", "u-b"))
    assert_equal(String(r), "people=2 signalled=0 sockets=0 failed=2 failure=relay: unreachable")
    assert_false(r.ok())
    _ = gone.inbox_stale(_people("u-c"))
    assert_equal(gone.failures_named(), 2)
    assert_equal(gone.last_failure(), "notify_signal: 1 of 1 inbox signals not sent: relay: unreachable")

    # The token source fails before any request, so the URL is never dialled.
    var tokenless = _port("http://127.0.0.1:9", down=True)
    var t = tokenless.inbox_stale(_people("u-a", "u-b", "u-c"))
    assert_equal(String(t), "people=3 signalled=0 sockets=0 failed=3 failure=relay: no_service_token")
    assert_equal(tokenless.failures_named(), 1)


# -----------------------------------------------------------------------------
# test_construction_refuses_a_bad_app
# -----------------------------------------------------------------------------
def _refused(app: String) -> String:
    try:
        _ = _port("http://127.0.0.1:9", app=app)
        return String("built")
    except e:
        return String(e)


def test_construction_refuses_a_bad_app() raises:
    assert_equal(_refused(APP), "built")
    assert_equal(_refused("Notifications"), "relay: bad_share")
    assert_equal(_refused(""), "relay: bad_share")


def main() raises:
    test_one_signal_per_person()
    test_a_failing_relay_never_raises()
    test_a_bad_sub_fails_only_that_person()
    test_the_first_failure_is_the_one_reported()
    test_relay_outage()
    test_construction_refuses_a_bad_app()
    print("PASS notify_signal test_signal_fake_relay")
