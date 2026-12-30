# =============================================================================
# webpush/tests/test_webpush_loopback.mojo: `WebPushProvider` over a real
#   socket, against a fake push service on 127.0.0.1
# =============================================================================
#
# `_FakePushService` is a http_server `RequestDispatcher` on an ephemeral
# loopback port. It records every request as it arrived (method, path, Host,
# TTL, Urgency, Content-Encoding, Content-Type, Authorization, body) and
# answers by the last segment of the path:
#
#   ok 201, accepted 200, missing 404, gone 410, bad 400, unauthorized 401,
#   forbidden 403, too-large 413, throttled 429, broken 500, unavailable 503
#
# The subscription's keys are RFC 8291 section 5's user agent key pair and
# authentication secret, so the test decrypts each body as the browser would.
#
# The client leg runs on its own thread (komira_http_tls_e2e's
# `serve_while`) with a real `KernelTcpConnector`, and every send runs on the
# reactor of the `BlockingRuntime` the leg builds there, in order:
#   1. one `send_one` per answer above, through one provider: each outcome;
#   2. a `ProviderRegistry` fan-out, through the provider bound to the leg's
#      reactor (`on_reactor`), over ok, gone, a credential whose p256dh
#      key is not a point, throttled and an FCM credential: the counts
#      balance, and the dead ones are named by position;
#   3. a provider whose clock reads 0 sends to ok and raises;
#   4. a wake whose id makes it longer than a push message holds raises;
#   5. a provider pointed at a port nothing listens on: TRANSIENT.
#
#   test_webpush_send_over_loopback        steps 1 to 5: what reached the
#                                          fake (every header, a VAPID token
#                                          for the endpoint's origin that
#                                          verifies, a body that decrypts to
#                                          exactly {id, kind}), each status's
#                                          outcome, the fan-out's counts, and
#                                          nothing sent for a malformed
#                                          credential or a raise.
#   test_https_endpoint_over_plaintext_raises   an https endpoint over a
#                                          plaintext connector raises with
#                                          its exact message, not a
#                                          TRANSIENT outcome every
#                                          credential would get.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from crypto.ecdsa_p256 import ecdsa_p256_verify
from encoding import base64_url_decode_nopad, base64_url_encode_nopad
from http_client.client import HttpClient
from http_core.codec import HttpMethod, HttpRequest, HttpResponse
from http_core.transport.kernel_tcp import KernelTcpConnector
from http_server.dispatch import RequestDispatcher
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig
from push_provider import (
    DeliveryOutcome,
    DeviceCredential,
    DeviceTransport,
    ProviderRegistry,
)

from komira_http_tls_e2e import ClientLeg, DispatchServeLoop, serve_while

from webpush import (
    VAPID_TOKEN_LIFETIME_SECONDS,
    VapidClock,
    VapidKey,
    WebPushEndpoints,
    WebPushProvider,
    p256_public_key,
    webpush_decrypt,
)


comptime _VAPID_KEY = "yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw"
comptime _UA_PRIVATE = "q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94"
comptime _AUTH = "BTBZMqHH6r4Tts7J_aSIgg"
comptime _SUB = "mailto:push-ops@example.com"
comptime _NOW = 1_790_000_000
comptime _ID = "notif-42"
comptime _KIND = "build_failed"
comptime _WAKE = '{"id":"notif-42","kind":"build_failed"}'
comptime _REQUEST_TIMEOUT_US = 10_000_000
comptime _HEADER_SEGMENT = "eyJ0eXAiOiJKV1QiLCJhbGciOiJFUzI1NiJ9"

comptime _Provider = WebPushProvider[KernelTcpConnector, _FixedClock]
comptime _RT = BlockingRuntime[NoopSink]


def _runtime() raises -> _RT:
    return _RT.new(NoopSink(_placeholder=UInt8(0)))


@fieldwise_init
struct _FixedClock(VapidClock):
    var unix_seconds: Int

    def now_unix_seconds(mut self) -> Int:
        return self.unix_seconds


def _answers() -> List[String]:
    return [
        String("ok"),
        String("accepted"),
        String("missing"),
        String("gone"),
        String("bad"),
        String("unauthorized"),
        String("forbidden"),
        String("too-large"),
        String("throttled"),
        String("broken"),
        String("unavailable"),
    ]


def _expected_outcomes() -> List[String]:
    return [
        String("accepted"),
        String("accepted"),
        String("dead"),
        String("dead"),
        String("transient"),
        String("transient"),
        String("transient"),
        String("transient"),
        String("transient"),
        String("transient"),
        String("transient"),
    ]


def _status_of(answer: String) -> Int:
    if answer == "ok":
        return 201
    if answer == "accepted":
        return 200
    if answer == "missing":
        return 404
    if answer == "gone":
        return 410
    if answer == "bad":
        return 400
    if answer == "unauthorized":
        return 401
    if answer == "forbidden":
        return 403
    if answer == "too-large":
        return 413
    if answer == "throttled":
        return 429
    if answer == "broken":
        return 500
    return 503


# -----------------------------------------------------------------------------
# The fake push service, stepped on the server's thread.
# -----------------------------------------------------------------------------


def _header(req: HttpRequest, name: String) -> String:
    return req.headers.get(name).or_else(String("<absent>"))


struct _FakePushService(RequestDispatcher):
    var methods: List[String]
    var paths: List[String]
    var hosts: List[String]
    var ttls: List[String]
    var urgencies: List[String]
    var encodings: List[String]
    var types: List[String]
    var auths: List[String]
    var bodies: List[List[UInt8]]

    def __init__(out self):
        self.methods = List[String]()
        self.paths = List[String]()
        self.hosts = List[String]()
        self.ttls = List[String]()
        self.urgencies = List[String]()
        self.encodings = List[String]()
        self.types = List[String]()
        self.auths = List[String]()
        self.bodies = List[List[UInt8]]()

    def dispatch[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        self.methods.append(
            String("POST") if req.method.code == HttpMethod.post().code else String("other")
        )
        var path = String(req.path)
        self.paths.append(path.copy())
        self.hosts.append(_header(req, String("host")))
        self.ttls.append(_header(req, String("ttl")))
        self.urgencies.append(_header(req, String("urgency")))
        self.encodings.append(_header(req, String("content-encoding")))
        self.types.append(_header(req, String("content-type")))
        self.auths.append(_header(req, String("authorization")))
        self.bodies.append(req.body.copy())
        var answer = String(path[byte = path.rfind("/").or_else(-1) + 1 :])
        var resp = HttpResponse(Int32(_status_of(answer)))
        resp.headers[String("content-length")] = String("0")
        return resp^


# -----------------------------------------------------------------------------
# The client leg.
# -----------------------------------------------------------------------------


def _http() -> HttpClient[KernelTcpConnector]:
    return HttpClient[KernelTcpConnector].with_request_timeout_us(
        KernelTcpConnector.new(), _REQUEST_TIMEOUT_US
    )


def _provider(port_clock: Int) raises -> _Provider:
    return _Provider(
        _http(),
        VapidKey.from_base64url(_VAPID_KEY),
        String(_SUB),
        _FixedClock(port_clock),
        WebPushEndpoints.loopback_plaintext(),
    )


def _p256dh() raises -> String:
    var private = base64_url_decode_nopad(_UA_PRIVATE)
    var public = p256_public_key(Span[UInt8](private))
    return base64_url_encode_nopad(Span[UInt8](public))


def _endpoint(port: UInt16, answer: String) -> String:
    return String("http://127.0.0.1:") + String(Int(port)) + "/push/v2/" + answer


def _credential(port: UInt16, answer: String) raises -> DeviceCredential:
    return DeviceCredential(
        DeviceTransport.webpush(), _endpoint(port, answer), _p256dh(), String(_AUTH)
    )


struct _PushLeg(ClientLeg):
    var port: UInt16
    var closed_port: UInt16
    var outcomes: List[String]
    var sent: Int
    var accepted: Int
    var dead: Int
    var transient: Int
    var dead_positions: List[Int]
    var clock_error: String
    var size_error: String
    var closed: String

    def __init__(out self, port: UInt16, closed_port: UInt16):
        self.port = port
        self.closed_port = closed_port
        self.outcomes = List[String]()
        self.sent = -1
        self.accepted = -1
        self.dead = -1
        self.transient = -1
        self.dead_positions = List[Int]()
        self.clock_error = String("<not run>")
        self.size_error = String("<not run>")
        self.closed = String("<not run>")

    def run(mut self) raises:
        # The program's runtime: every send below runs on its reactor.
        var rt = _runtime()
        ref reactor = rt.reactor()

        # 1. One send per answer.
        var provider = _provider(_NOW)
        for answer in _answers():
            var o = provider.send_one[_RT](
                _credential(self.port, answer), String(_ID), String(_KIND), reactor
            )
            self.outcomes.append(o.name())

        # 2. The registry's fan-out.
        var off_curve = base64_url_decode_nopad(_p256dh())
        off_curve[64] = off_curve[64] ^ UInt8(1)
        var credentials = List[DeviceCredential]()
        credentials.append(_credential(self.port, String("ok")))
        credentials.append(_credential(self.port, String("gone")))
        credentials.append(
            DeviceCredential(
                DeviceTransport.webpush(),
                _endpoint(self.port, String("ok")),
                base64_url_encode_nopad(Span[UInt8](off_curve)),
                String(_AUTH),
            )
        )
        credentials.append(_credential(self.port, String("throttled")))
        credentials.append(DeviceCredential.fcm(String("fcm-token")))
        var registry = ProviderRegistry(
            _provider(_NOW).on_reactor[_RT](reactor)
        )
        var response = registry.notify(credentials, String(_ID), String(_KIND))
        self.sent = response.sent()
        self.accepted = response.accepted()
        self.dead = response.dead()
        self.transient = response.transient()
        self.dead_positions = response.dead_positions()

        # 3. A clock that cannot be read.
        var stopped = _provider(0)
        try:
            _ = stopped.send_one[_RT](
                _credential(self.port, String("ok")),
                String(_ID),
                String(_KIND),
                reactor,
            )
            self.clock_error = String("<no error>")
        except e:
            self.clock_error = String(e)

        # 4. A wake longer than a push message holds.
        try:
            _ = provider.send_one[_RT](
                _credential(self.port, String("ok")),
                _long_id(3990),
                String(_KIND),
                reactor,
            )
            self.size_error = String("<no error>")
        except e:
            self.size_error = String(e)

        # 5. Nothing listening.
        self.closed = provider.send_one[_RT](
            _credential(self.closed_port, String("ok")),
            String(_ID),
            String(_KIND),
            reactor,
        ).name()


def _long_id(n: Int) -> String:
    var out = String()
    for _ in range(n):
        out += "x"
    return out^


def _closed_port() raises -> UInt16:
    """A loopback port that was just bound and released."""
    var router = Router()
    router.add(HttpMethod.post(), "/", 0)
    var s = HttpServer(config=HttpServerConfig.default_ephemeral(), router=router^)
    var port = s.local_port()
    _ = s^
    return port


def _text(bytes: List[UInt8]) -> String:
    return String(unsafe_from_utf8=Span[UInt8](bytes))


def _check_authorization(auth: String, port: UInt16, what: String) raises:
    """`vapid t=<jwt>, k=<key>`: the key is the provider's, and the token's
    claims are the endpoint's origin, the clock plus the lifetime and the
    subject, under a signature that verifies."""
    var key = VapidKey.from_base64url(_VAPID_KEY)
    assert_true(auth.startswith("vapid t="), what)
    var comma = auth.find(", k=").or_else(-1)
    assert_true(comma > 0, what)
    assert_equal(String(auth[byte = comma + 4 :]), key.public_key_base64url(), what)
    var token = String(auth[byte = 8 : comma])
    var parts = List[String]()
    for p in token.split("."):
        parts.append(String(p))
    assert_equal(len(parts), 3, what)
    assert_equal(parts[0], _HEADER_SEGMENT, what)
    assert_equal(
        _text(base64_url_decode_nopad(parts[1])),
        String('{"aud":"http://127.0.0.1:')
        + String(Int(port))
        + '","exp":'
        + String(_NOW + VAPID_TOKEN_LIFETIME_SECONDS)
        + ',"sub":"mailto:push-ops@example.com"}',
        what,
    )
    var public = key.public_key()
    var xy = List[UInt8](capacity=64)
    for i in range(64):
        xy.append(public[1 + i])
    var signing_input = parts[0] + "." + parts[1]
    var sig = base64_url_decode_nopad(parts[2])
    assert_true(
        ecdsa_p256_verify(Span[UInt8](xy), signing_input.as_bytes(), Span[UInt8](sig)),
        what + ": the token verifies",
    )


def test_webpush_send_over_loopback() raises:
    var closed_port = _closed_port()
    var router = Router()
    router.add(HttpMethod.post(), "/", 0)
    var server = HttpServer(
        config=HttpServerConfig.default_ephemeral(), router=router^
    )
    var port = server.local_port()
    var loop = DispatchServeLoop(server^, _FakePushService())
    var leg = _PushLeg(port, closed_port)
    serve_while(loop, leg)

    # Step 1: each status read off the socket.
    var expected = _expected_outcomes()
    var answers = _answers()
    assert_equal(len(leg.outcomes), len(answers))
    for i in range(len(answers)):
        assert_equal(leg.outcomes[i], expected[i], answers[i])

    # Step 2: one outcome per credential, counts that balance, the dead ones
    # (gone, the malformed key, the unserved FCM credential) by position.
    assert_equal(leg.sent, 5)
    assert_equal(leg.accepted, 1)
    assert_equal(leg.dead, 3)
    assert_equal(leg.transient, 1)
    assert_equal(leg.accepted + leg.dead + leg.transient, leg.sent)
    assert_equal(len(leg.dead_positions), 3)
    assert_equal(leg.dead_positions[0], 1)
    assert_equal(leg.dead_positions[1], 2)
    assert_equal(leg.dead_positions[2], 4)

    # Steps 3 and 4 raise, naming that nothing was sent.
    assert_equal(
        leg.clock_error,
        "webpush: the clock could not be read, so no VAPID token can be"
        " signed; nothing was sent",
    )
    assert_equal(
        leg.size_error,
        "webpush: the wake is 4021 bytes, more than the 3993 a push message"
        " holds; nothing was sent",
    )
    # Step 5: a connection that failed is TRANSIENT, not a raise.
    assert_equal(leg.closed, "transient")

    # What reached the fake: the eleven sends of step 1 and the three
    # webpush credentials of step 2 that could be sent to (ok, gone,
    # throttled). The malformed key, the FCM credential and the raises of
    # steps 3 and 4 sent nothing.
    ref fake = loop.dispatcher
    assert_equal(len(fake.paths), 14, "requests the fake received")
    var sent_answers = answers.copy()
    sent_answers.append(String("ok"))
    sent_answers.append(String("gone"))
    sent_answers.append(String("throttled"))
    var host = String("127.0.0.1:") + String(Int(port))
    var ua_private = base64_url_decode_nopad(_UA_PRIVATE)
    var ua_public = p256_public_key(Span[UInt8](ua_private))
    var auth = base64_url_decode_nopad(_AUTH)
    for i in range(14):
        var what = String("request #") + String(i)
        assert_equal(fake.methods[i], "POST", what)
        assert_equal(fake.paths[i], String("/push/v2/") + sent_answers[i], what)
        assert_equal(fake.hosts[i], host, what)
        assert_equal(fake.ttls[i], "3600", what)
        assert_equal(fake.urgencies[i], "high", what)
        assert_equal(fake.encodings[i], "aes128gcm", what)
        assert_equal(fake.types[i], "application/octet-stream", what)
        _check_authorization(fake.auths[i], port, what)
        # The body decrypts, with the subscriber's own key, to the wake's
        # whole data and nothing else.
        var opened = webpush_decrypt(
            Span[UInt8](ua_private),
            Span[UInt8](ua_public),
            Span[UInt8](auth),
            Span[UInt8](fake.bodies[i]),
        )
        assert_equal(_text(opened), _WAKE, what)
    # A fresh salt and sender key per message: two bodies of one wake differ.
    assert_false(
        _text(fake.bodies[0]) == _text(fake.bodies[1]),
        "two encryptions of one wake",
    )


def test_https_endpoint_over_plaintext_raises() raises:
    var provider = WebPushProvider[KernelTcpConnector, _FixedClock](
        _http(),
        VapidKey.from_base64url(_VAPID_KEY),
        String(_SUB),
        _FixedClock(_NOW),
    )
    var credential = DeviceCredential(
        DeviceTransport.webpush(),
        String("https://push.example.com/push/v2/ok"),
        _p256dh(),
        String(_AUTH),
    )
    var rt = _runtime()
    var msg = String("<not refused>")
    try:
        var o = provider.send_one[_RT](
            credential, String(_ID), String(_KIND), rt.reactor()
        )
        msg = String("<an outcome: ") + o.name() + ">"
    except e:
        msg = String(e)
    assert_equal(
        msg,
        "webpush: http_client refused the request URL"
        " (HttpError[URL_INVALID]: the endpoints' scheme and the connector"
        " disagree); nothing was sent",
    )


def main() raises:
    test_https_endpoint_over_plaintext_raises()
    print("PASS an https endpoint over a plaintext connector raises")
    test_webpush_send_over_loopback()
    print("PASS the provider over loopback")
