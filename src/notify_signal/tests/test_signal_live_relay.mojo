# =============================================================================
# test_signal_live_relay.mojo: `RelayInboxSignal` over a real socket on
#   127.0.0.1 against the real `relay.Relay`, in this process.
# =============================================================================
#
# One `HttpServer` on an ephemeral loopback port serves a real `relay.Relay`'s
# admin dispatch, which checks the service token komira_test_issuer signs (in
# this process) against the issuer's keys and this relay's audience. The
# browsers are connections opened in the relay's table with the tickets the
# service would grant them: one share each, the person's inbox share. The
# port runs on its own thread (komira_http_tls_e2e's `serve_while`); after
# each run the test owns the relay again and reads what was queued on each
# socket.
#
# What each test proves:
#   * test_signal_reaches_only_the_people_named: a signal for one person
#     reaches both of that person's open tabs as exactly the relay's stale
#     frame `{"type":"stale","share":"notifications/inbox/<sub>","ref":"inbox"}`
#     and nothing else; another person's tab, the same person's socket
#     on another app's share, and another share of the service get nothing; a
#     person with a hashed segment is reached on that share; a person with
#     no tab open is signalled with no socket and is not a failure.
# =============================================================================

from std.testing import assert_equal, assert_true

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from http_auth import FixedAuthClock
from http_client.client import HttpClient
from http_core.codec import HttpRequest, HttpResponse
from http_core.transport.kernel_tcp import KernelTcpConnector
from http_server.dispatch import RequestDispatcher
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig
from jose import JwsVerifier
from jwks import Jwk, parse_jwk_set, render_jwk_set
from oauth import ClientCredentialSource, ClientMetadata
from komira_http_tls_e2e import ClientLeg, DispatchServeLoop, serve_while
from komira_test_issuer import IssuerTokenTransport, TestIssuer, derived_key
from relay import Relay, Ticket, TicketPolicy, signal_frame
from relay_sdk import RelayClient

from notify_signal import RelayInboxSignal, inbox_share


comptime ISS = "https://id.example.test"
comptime ENV = "example"
comptime START: Int64 = 1800000000
comptime LEEWAY: Int64 = 30
comptime NOW: Int64 = START + LEEWAY
comptime SEED = "notify-signal-live-issuer"
comptime APP = "notifications"
comptime HASHED_SUB = "alice@example.test"
comptime _REQUEST_TIMEOUT_US = 10_000_000

comptime _Client = RelayClient[KernelTcpConnector, IssuerTokenTransport, FixedAuthClock]
comptime _Port = RelayInboxSignal[KernelTcpConnector, IssuerTokenTransport, FixedAuthClock]
comptime _Loop = DispatchServeLoop[_Env]


def _issuer() raises -> TestIssuer:
    return TestIssuer(
        issuer=ISS, alg="ES256", typ="at+jwt", max_ttl_s=3600, leeway_s=0,
        publish_lead_s=0, seed=SEED, now=NOW,
    )


struct _Env(RequestDispatcher):
    var relay: Relay[FixedAuthClock]
    var clock: FixedAuthClock
    var base: String

    def __init__(out self, base: String) raises:
        var iss = _issuer()
        # The relay starts at START and accepts from START + LEEWAY, when the
        # issuer (at NOW) signs the service token.
        var clock = FixedAuthClock(START)
        var relay = Relay[FixedAuthClock](
            TicketPolicy(issuer=ISS, audience=base, environment_id=ENV),
            JwsVerifier("ES256", parse_jwk_set(iss.jwks())),
            clock.share(),
        )
        clock.advance(LEEWAY)
        self.relay = relay^
        self.clock = clock^
        self.base = base.copy()

    def dispatch[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest) raises -> HttpResponse:
        return self.relay.dispatch[RT](reactor, req^)


def _loop() raises -> _Loop:
    var server = HttpServer(HttpServerConfig.default_ephemeral(), Router())
    var base = String("http://127.0.0.1:") + String(Int(server.local_port()))
    return _Loop(server^, _Env(base))


def _app_key_seed() -> String:
    return String("notify-signal live client ") + APP


def _port(base: String) raises -> _Port:
    var iss = _issuer()
    var keys = List[Jwk]()
    keys.append(derived_key("ES256", _app_key_seed(), 0).public_jwk())
    var record = ClientMetadata.with_jwks(
        client_id=APP, client_name="", signing_alg="ES256", scope="relay",
        jwks=parse_jwk_set(render_jwk_set(keys)), resource_types=List[String](),
    )
    var resources: List[String] = [base.copy()]
    iss.register_client(record, resources)
    var source = ClientCredentialSource[IssuerTokenTransport](
        IssuerTokenTransport(iss^),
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
    return _Port(client^, APP)


def _open(mut env: _Env, app: String, sub: String, share: String, fd: Int) -> Int:
    """A browser's socket, open with the ticket it would be granted: `sub`
    for `app`, subscribed to `share`."""
    var shares: List[String] = [share.copy()]
    var jti = String("jti-notify-signal-") + String(fd)
    var t = Ticket(sub.copy(), app.copy(), shares^, Int64(7200), NOW, NOW + 60, jti^)
    var id = env.relay.registry().register(Int32(fd))
    env.relay.registry().open_ticketed(id, t, env.relay.now())
    return id


struct _Leg(ClientLeg):
    var base: String
    var reports: List[String]

    def __init__(out self, base: String):
        self.base = base.copy()
        self.reports = List[String]()

    def run(mut self) raises:
        var port = _port(self.base)
        var first: List[String] = ["u-a"]
        self.reports.append(String(port.inbox_stale(first)))
        var second: List[String] = ["u-b", HASHED_SUB, "u-nobody"]
        self.reports.append(String(port.inbox_stale(second)))


def _frame(sub: String) raises -> List[UInt8]:
    return signal_frame(Optional[String](inbox_share(APP, sub).value()), "inbox", Optional[String]())


def test_signal_reaches_only_the_people_named() raises:
    var loop = _loop()
    var a1 = _open(loop.dispatcher, APP, "u-a", inbox_share(APP, "u-a").value(), 100)
    var a2 = _open(loop.dispatcher, APP, "u-a", inbox_share(APP, "u-a").value(), 101)
    var b = _open(loop.dispatcher, APP, "u-b", inbox_share(APP, "u-b").value(), 102)
    var hashed = _open(loop.dispatcher, APP, HASHED_SUB, inbox_share(APP, HASHED_SUB).value(), 103)
    var other_app = _open(loop.dispatcher, "other", "u-a", "other/inbox/u-a", 104)
    var hub = _open(loop.dispatcher, APP, "u-a", "notifications/hub", 105)

    var leg = _Leg(loop.dispatcher.base)
    serve_while(loop, leg)
    assert_equal(leg.reports[0], "people=1 signalled=1 sockets=2 failed=0")
    assert_equal(leg.reports[1], "people=3 signalled=3 sockets=2 failed=0", "nobody's tab open is not a failure")

    ref reg = loop.dispatcher.relay.registry()
    var frame_a = _frame("u-a")
    assert_equal(
        String(from_utf8=Span(frame_a)[2:]),
        '{"type":"stale","share":"notifications/inbox/u-a","ref":"inbox"}',
        "the whole signal: the share and `inbox`, no notification",
    )
    assert_true(reg.tx_snapshot(a1) == frame_a, "the person's first tab")
    assert_true(reg.tx_snapshot(a2) == frame_a, "the person's second tab")
    assert_true(reg.tx_snapshot(b) == _frame("u-b"), "the second call's person, once")
    assert_true(reg.tx_snapshot(hashed) == _frame(HASHED_SUB), "a hashed segment's share")
    assert_equal(reg.tx_len(other_app), 0, "the same person's socket on another app's share gets nothing")
    assert_equal(reg.tx_len(hub), 0, "another share of the service gets nothing")


def main() raises:
    test_signal_reaches_only_the_people_named()
    print("PASS notify_signal test_signal_live_relay")
