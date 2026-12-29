# =============================================================================
# apns/tests/test_apns_provider.mojo -- `ApnsProvider` over a real socket,
#   against a fake APNs on 127.0.0.1.
# =============================================================================
#
# `_FakeApns` is a http_server `RequestDispatcher` on an ephemeral loopback
# port. It records every request as it arrived (method, path, the
# authorization, apns-push-type, apns-priority, apns-topic, apns-expiration
# and content-type headers, the body) and answers by the device token in the
# path, with APNs's error bodies:
#
#   aa01  200, no body
#   aa02  410 {"reason":"Unregistered","timestamp":...}
#   aa03  400 {"reason":"BadDeviceToken"}
#   aa04  400 {"reason":"DeviceTokenNotForTopic"}
#   aa05  403 {"reason":"ExpiredProviderToken"}
#   aa06  429 {"reason":"TooManyRequests"}
#   aa07  503 {"reason":"ServiceUnavailable"}
#
# The client leg runs on its own thread (komira_http_tls_e2e's
# `serve_while`) with a real `KernelTcpConnector`. The provider starts no
# runtime: the leg builds a `BlockingRuntime`, as a synchronous program does,
# and passes its reactor to every send:
#
#   1. one provider, its clock at T, sends to each token above, then to a
#      credential whose token is not hex (DEAD; nothing is sent);
#   2. the same provider at T + 2999 (the token in hand is reused), at
#      T + 3000 (a new one, issued then) and at T + 10 (the clock went back
#      before the token's `iat`: a new one, issued then);
#   3. the provider bound to that reactor (`on_reactor`) inside a
#      `ProviderRegistry`, fanning one wake out to an apns token APNs
#      accepts, an fcm token (no provider serves it) and an apns token APNs
#      answers 410;
#   4. a provider pointed at a port nothing listens on.
#
#   test_send_over_loopback
#       every request: POST to /3/device/<token>, `bearer <provider token>`
#       whose claims name the team and the send's time and whose signature
#       verifies, the alert push type, priority 10, the topic, the expiry
#       one hour after the send, the JSON content type and the payload byte
#       for byte; the outcome of each answer read off the socket; no request
#       for the token that is not hex; the token reused under 50 minutes and
#       signed again at 50 and after the clock went back; the registry's
#       counts; the closed port TRANSIENT, not a raise.
#   test_configuration_refusals
#       an https endpoint over a plaintext connector and a plaintext endpoint
#       for a host other than 127.0.0.1 raise from send_one with their exact
#       messages (the fan-out stops, every send would fail alike); a topic
#       that is not a bundle id is refused when the provider is built; the
#       endpoints' hosts, ports and schemes; port 0 refused.
#   test_serves_only_apns
#       `apns`, and not `fcm`, `webpush`, `wns`, `APNS` or the empty name,
#       for the provider and for it bound to a reactor (`on_reactor`); the
#       bound provider answers DEAD for a token that is not hex and sends
#       nothing (its endpoint is a closed port, which would be TRANSIENT).
#   test_system_clock_reads_the_wall_clock
#       `SystemApnsClock` reads between two reads of `clock.now_unix_ms`.
#   test_send_from_a_work_stealing_task
#       a task on `WorkStealingRuntime`, on a worker thread (one marked as
#       driving a runtime), builds a provider and sends one wake on a reactor
#       the task passes in: the task finishes with ACCEPTED, not
#       `NestedRuntimeError`, and the fake gets the one request.
# =============================================================================

from std.memory import ArcPointer
from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.nested_runtime import thread_drives_runtime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_DONE,
    StealableTask,
    TaskStep,
)
from clock import now_unix_ms
from crypto.ecdsa_p256 import ecdsa_p256_verify
from encoding import base64_url_decode_nopad, hex_decode, pem_encode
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
    PushDeliveryProvider,
)
from secret_store import SecretValue

from komira_http_tls_e2e import ClientLeg, DispatchServeLoop, serve_while

from apns import (
    ApnsClock,
    ApnsEndpoint,
    ApnsProvider,
    ApnsSigningKey,
    SystemApnsClock,
    apns_wake_json,
)


comptime _KEY_ID = "ABC123DEFG"
comptime _TEAM_ID = "DEF123GHIJ"
comptime _TOPIC = "com.example.app"
comptime _T: Int64 = 1_790_000_000
comptime _REQUEST_TIMEOUT_US = 10_000_000

# RFC 6979 appendix A.2.5: the private key x and the public key (Ux, Uy).
comptime _D = "C9AFA9D845BA75166B5C215767B1D6934E50C3DB36E89B127B8A622B120F6721"
comptime _UX = "60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6"
comptime _UY = "7903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299"


# -----------------------------------------------------------------------------
# The signing key: a `.p8` around the RFC 6979 key (test_apns_signing_key
# builds every form; this is the full one).
# -----------------------------------------------------------------------------


def _hex(s: String) raises -> List[UInt8]:
    return hex_decode(s.as_bytes())


def _cat(a: List[UInt8], b: List[UInt8]) -> List[UInt8]:
    var out = a.copy()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _tlv(identifier: UInt8, contents: List[UInt8]) -> List[UInt8]:
    var out = List[UInt8]()
    out.append(identifier)
    var n = len(contents)
    if n >= 128:
        out.append(0x81)
    out.append(UInt8(n))
    for i in range(n):
        out.append(contents[i])
    return out^


def _key() raises -> ApnsSigningKey:
    var point = _cat(_hex("0004"), _cat(_hex(_UX), _hex(_UY)))
    var ec = _cat(_hex("020101"), _tlv(0x04, _hex(_D)))
    ec = _cat(ec, _tlv(0xA0, _hex("06082A8648CE3D030107")))
    ec = _cat(ec, _tlv(0xA1, _tlv(0x03, point)))
    var info = _cat(
        _hex("020100"), _tlv(0x30, _hex("06072A8648CE3D020106082A8648CE3D030107"))
    )
    info = _cat(info, _tlv(0x04, _tlv(0x30, ec)))
    var pem = pem_encode("PRIVATE KEY", Span(_tlv(0x30, info)))
    return ApnsSigningKey.from_p8(
        SecretValue.from_string(pem), String(_KEY_ID), String(_TEAM_ID)
    )


def _claims_of(bearer: String) raises -> String:
    """The claims of `bearer <token>`, after checking its signature."""
    assert_true(bearer.startswith("bearer "), "the authorization scheme")
    var token = String(bearer[byte=7:])
    var parts = token.split(".")
    assert_equal(len(parts), 3)
    var signing_input = String(parts[0]) + "." + String(parts[1])
    var signature = base64_url_decode_nopad(String(parts[2]))
    var public = _cat(_hex(_UX), _hex(_UY))
    assert_true(
        ecdsa_p256_verify(Span(public), signing_input.as_bytes(), Span(signature)),
        "the provider token verifies under the key",
    )
    var header = base64_url_decode_nopad(String(parts[0]))
    assert_equal(
        String(unsafe_from_utf8=Span(header)), '{"alg":"ES256","kid":"ABC123DEFG"}'
    )
    var claims = base64_url_decode_nopad(String(parts[1]))
    return String(unsafe_from_utf8=Span(claims))


def _claims_at(at: Int64) -> String:
    return String('{"iss":"DEF123GHIJ","iat":') + String(at) + "}"


# -----------------------------------------------------------------------------
# The clock a test moves after handing it to the provider.
# -----------------------------------------------------------------------------


struct _Cell(Movable):
    var now: Int64

    def __init__(out self, now: Int64):
        self.now = now


struct _MovableClock(ApnsClock, Movable, Deinitable):
    var _p: ArcPointer[_Cell]

    def __init__(out self, now: Int64):
        self._p = ArcPointer[_Cell](_Cell(now))

    def __init__(out self, *, var _share: ArcPointer[_Cell]):
        self._p = _share^

    def share(self) -> _MovableClock:
        return _MovableClock(_share=self._p.copy())

    def set(mut self, now: Int64):
        self._p[].now = now

    def now_unix_seconds(mut self) -> Int64:
        return self._p[].now


# -----------------------------------------------------------------------------
# The fake APNs, stepped on the server's thread.
# -----------------------------------------------------------------------------


def _response(status: Int, body: String) -> HttpResponse:
    var resp = HttpResponse(Int32(status))
    resp.headers[String("content-length")] = String(body.byte_length())
    if body.byte_length() > 0:
        resp.headers[String("content-type")] = String("application/json")
    var bytes = List[UInt8]()
    bytes.extend(Span(body.as_bytes()))
    resp.body = bytes^
    return resp^


def _reason(reason: String) -> String:
    return String('{"reason":"') + reason + '"}'


struct _FakeApns(RequestDispatcher):
    var methods: List[String]
    var paths: List[String]
    var auths: List[String]
    var push_types: List[String]
    var priorities: List[String]
    var topics: List[String]
    var expirations: List[String]
    var types: List[String]
    var bodies: List[String]

    def __init__(out self):
        self.methods = List[String]()
        self.paths = List[String]()
        self.auths = List[String]()
        self.push_types = List[String]()
        self.priorities = List[String]()
        self.topics = List[String]()
        self.expirations = List[String]()
        self.types = List[String]()
        self.bodies = List[String]()

    def _header(self, req: HttpRequest, name: String) -> String:
        return req.headers.get(name).or_else(String("<absent>"))

    def dispatch[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        self.methods.append(
            String("POST") if req.method.code == HttpMethod.post().code else String("other")
        )
        self.paths.append(String(req.path))
        self.auths.append(self._header(req, String("authorization")))
        self.push_types.append(self._header(req, String("apns-push-type")))
        self.priorities.append(self._header(req, String("apns-priority")))
        self.topics.append(self._header(req, String("apns-topic")))
        self.expirations.append(self._header(req, String("apns-expiration")))
        self.types.append(self._header(req, String("content-type")))
        self.bodies.append(String(unsafe_from_utf8=Span(req.body)))
        var path = String(req.path)
        if path == "/3/device/aa01":
            return _response(200, String())
        if path == "/3/device/aa02":
            return _response(
                410, String('{"reason":"Unregistered","timestamp":1790000000000}')
            )
        if path == "/3/device/aa03":
            return _response(400, _reason(String("BadDeviceToken")))
        if path == "/3/device/aa04":
            return _response(400, _reason(String("DeviceTokenNotForTopic")))
        if path == "/3/device/aa05":
            return _response(403, _reason(String("ExpiredProviderToken")))
        if path == "/3/device/aa06":
            return _response(429, _reason(String("TooManyRequests")))
        return _response(503, _reason(String("ServiceUnavailable")))


# -----------------------------------------------------------------------------
# The client leg.
# -----------------------------------------------------------------------------


comptime _Provider = ApnsProvider[KernelTcpConnector, _MovableClock]
comptime _Rt = BlockingRuntime[NoopSink]


def _blocking_runtime() raises -> _Rt:
    """The runtime a synchronous program builds; its reactor is passed to
    each send."""
    return _Rt.new(NoopSink(_placeholder=UInt8(0)))


def _http() raises -> HttpClient[KernelTcpConnector]:
    return HttpClient[KernelTcpConnector].with_request_timeout_us(
        KernelTcpConnector.new(), _REQUEST_TIMEOUT_US
    )


def _apns(token: String) -> DeviceCredential:
    return DeviceCredential(
        DeviceTransport.apns(), token.copy(), String(""), String("")
    )


def _tokens() -> List[String]:
    return [
        String("aa01"),
        String("aa02"),
        String("aa03"),
        String("aa04"),
        String("aa05"),
        String("aa06"),
        String("aa07"),
    ]


struct _ApnsLeg(ClientLeg):
    var port: UInt16
    var closed_port: UInt16
    var outcomes: List[DeliveryOutcome]
    var not_hex: List[DeliveryOutcome]
    var reuse: List[DeliveryOutcome]
    var fanned: List[Int]
    var closed: List[DeliveryOutcome]

    def __init__(out self, port: UInt16, closed_port: UInt16):
        self.port = port
        self.closed_port = closed_port
        self.outcomes = List[DeliveryOutcome]()
        self.not_hex = List[DeliveryOutcome]()
        self.reuse = List[DeliveryOutcome]()
        self.fanned = List[Int]()
        self.closed = List[DeliveryOutcome]()

    def run(mut self) raises:
        var rt = _blocking_runtime()
        ref reactor = rt.reactor()
        var clock = _MovableClock(_T)
        var hand = clock.share()
        var provider = _Provider(
            _http(),
            _key(),
            String(_TOPIC),
            ApnsEndpoint.loopback_plaintext(self.port),
            clock^,
        )
        for t in _tokens():
            self.outcomes.append(
                provider.send_one[_Rt](
                    _apns(t), String("evt-0001"), String("job.failed"), reactor
                )
            )
        self.not_hex.append(
            provider.send_one[_Rt](
                _apns(String("not-hex")),
                String("evt-0001"),
                String("job.failed"),
                reactor,
            )
        )
        self.not_hex.append(
            provider.send_one[_Rt](
                _apns(String("")), String("evt-0001"), String("job.failed"), reactor
            )
        )

        for at in [_T + 2999, _T + 3000, _T + 10]:
            hand.set(at)
            self.reuse.append(
                provider.send_one[_Rt](
                    _apns(String("aa01")),
                    String("evt-0002"),
                    String("job.failed"),
                    reactor,
                )
            )

        var registry = ProviderRegistry(provider^.on_reactor[_Rt](reactor))
        var devices = List[DeviceCredential]()
        devices.append(_apns(String("aa01")))
        devices.append(DeviceCredential.fcm(String("aa01")))
        devices.append(_apns(String("aa02")))
        var response = registry.notify(devices, String("evt-0003"), String("job.failed"))
        self.fanned.append(response.sent())
        self.fanned.append(response.accepted())
        self.fanned.append(response.dead())
        self.fanned.append(response.transient())
        for p in response.dead_positions():
            self.fanned.append(p)

        var nowhere = _Provider(
            _http(),
            _key(),
            String(_TOPIC),
            ApnsEndpoint.loopback_plaintext(self.closed_port),
            _MovableClock(_T),
        )
        self.closed.append(
            nowhere.send_one[_Rt](
                _apns(String("aa01")), String("evt-0001"), String("job.failed"), reactor
            )
        )


def _closed_port() raises -> UInt16:
    """A loopback port that was just bound and released."""
    var router = Router()
    router.add(HttpMethod.post(), "/", 0)
    var s = HttpServer(config=HttpServerConfig.default_ephemeral(), router=router^)
    var port = s.local_port()
    _ = s^
    return port


def test_send_over_loopback() raises:
    var closed_port = _closed_port()
    var router = Router()
    router.add(HttpMethod.post(), "/", 0)
    var server = HttpServer(
        config=HttpServerConfig.default_ephemeral(), router=router^
    )
    var port = server.local_port()
    var loop = DispatchServeLoop(server^, _FakeApns())
    var leg = _ApnsLeg(port, closed_port)
    serve_while(loop, leg)

    ref fake = loop.dispatcher
    # 7 sends in step 1, 3 in step 2, 2 in step 3 (the fcm credential is
    # never sent), and none for the tokens that are not hex.
    assert_equal(len(fake.paths), 12, "requests the fake received")
    var paths = _tokens()
    for t in ["aa01", "aa01", "aa01", "aa01", "aa02"]:
        paths.append(String(t))
    var times = List[Int64]()
    for _ in range(7):
        times.append(_T)
    times.append(_T + 2999)
    times.append(_T + 3000)
    times.append(_T + 10)
    times.append(_T + 10)
    times.append(_T + 10)
    # The time each request's token was issued at: T for the first eight,
    # T + 3000 for the ninth, T + 10 for the rest.
    var issued = List[Int64]()
    for _ in range(8):
        issued.append(_T)
    issued.append(_T + 3000)
    for _ in range(3):
        issued.append(_T + 10)
    for i in range(12):
        var n = String(" #") + String(i)
        assert_equal(fake.methods[i], "POST", "method" + n)
        assert_equal(fake.paths[i], String("/3/device/") + paths[i], "path" + n)
        assert_equal(_claims_of(fake.auths[i]), _claims_at(issued[i]), "claims" + n)
        assert_equal(fake.push_types[i], "alert", "apns-push-type" + n)
        assert_equal(fake.priorities[i], "10", "apns-priority" + n)
        assert_equal(fake.topics[i], _TOPIC, "apns-topic" + n)
        assert_equal(fake.expirations[i], String(times[i] + 3600), "apns-expiration" + n)
        assert_equal(fake.types[i], "application/json", "content-type" + n)
    assert_equal(
        fake.bodies[0], apns_wake_json(String("evt-0001"), String("job.failed"))
    )
    assert_equal(
        fake.bodies[7], apns_wake_json(String("evt-0002"), String("job.failed"))
    )
    assert_equal(
        fake.bodies[10], apns_wake_json(String("evt-0003"), String("job.failed"))
    )
    # One token for the first eight sends, byte for byte.
    for i in range(1, 8):
        assert_equal(fake.auths[i], fake.auths[0], "the token reused #" + String(i))
    assert_true(fake.auths[8] != fake.auths[7], "a new token at 50 minutes")
    assert_true(fake.auths[9] != fake.auths[8], "a new token after the clock went back")
    assert_equal(fake.auths[10], fake.auths[9])

    var want = ["accepted", "dead", "dead", "transient", "transient", "transient", "transient"]
    assert_equal(len(leg.outcomes), 7)
    for i in range(7):
        assert_equal(leg.outcomes[i].name(), String(want[i]), paths[i])
    assert_equal(len(leg.not_hex), 2)
    assert_true(leg.not_hex[0].is_dead(), "a token that is not hex")
    assert_true(leg.not_hex[1].is_dead(), "an empty token")
    assert_equal(len(leg.reuse), 3)
    for o in leg.reuse:
        assert_true(o.is_accepted())

    # sent, accepted, dead, transient, then the dead positions.
    assert_equal(len(leg.fanned), 6)
    assert_equal(leg.fanned[0], 3)
    assert_equal(leg.fanned[1], 1)
    assert_equal(leg.fanned[2], 2)
    assert_equal(leg.fanned[3], 0)
    assert_equal(leg.fanned[4], 1)
    assert_equal(leg.fanned[5], 2)

    assert_equal(len(leg.closed), 1)
    assert_true(leg.closed[0].is_transient(), "a closed port is transient")


def _send_refusal(var provider: _Provider) -> String:
    try:
        var rt = _blocking_runtime()
        var o = provider.send_one[_Rt](
            _apns(String("aa01")),
            String("evt-0001"),
            String("job.failed"),
            rt.reactor(),
        )
        return String("<an outcome: ") + o.name() + ">"
    except e:
        return String(e)


def test_configuration_refusals() raises:
    # An https endpoint over a plaintext connector: http_client's scheme
    # check refuses it before dialling. The port is closed, so a provider
    # that dialled anyway would find nothing and return an outcome.
    var mismatched = _Provider(
        _http(),
        _key(),
        String(_TOPIC),
        ApnsEndpoint(String("127.0.0.1"), _closed_port(), True),
        _MovableClock(_T),
    )
    assert_equal(
        _send_refusal(mismatched^),
        "apns: http_client refused the request URL (HttpError[URL_INVALID]:"
        " the endpoint's scheme and the connector disagree); nothing was sent",
    )
    # A plaintext endpoint built by hand for another host (`localhost`, so a
    # provider without the check dials loopback, finds nothing listening and
    # returns an outcome instead of raising).
    var cleartext = _Provider(
        _http(),
        _key(),
        String(_TOPIC),
        ApnsEndpoint(String("localhost"), _closed_port(), False),
        _MovableClock(_T),
    )
    assert_equal(
        _send_refusal(cleartext^),
        "apns: plain http is only for 127.0.0.1; the provider token would"
        " cross the network in clear",
    )

    var msg = String("<built>")
    try:
        _ = _Provider(
            _http(),
            _key(),
            String("com.example app"),
            ApnsEndpoint.production(),
            _MovableClock(_T),
        )
    except e:
        msg = String(e)
    assert_equal(
        msg,
        "apns: the topic (the app's bundle id) holds a byte outside [A-Za-z0-9.-]",
    )

    msg = String("<built>")
    try:
        _ = ApnsEndpoint.loopback_plaintext(0)
    except e:
        msg = String(e)
    assert_equal(msg, "apns: the APNs port is 0")

    var production = ApnsEndpoint.production()
    assert_equal(production.host, "api.push.apple.com")
    assert_equal(Int(production.port), 443)
    assert_true(production.tls)
    var development = ApnsEndpoint.development()
    assert_equal(development.host, "api.sandbox.push.apple.com")
    assert_equal(Int(development.port), 443)
    assert_true(development.tls)
    var loopback = ApnsEndpoint.loopback_plaintext(8443)
    assert_equal(loopback.host, "127.0.0.1")
    assert_equal(Int(loopback.port), 8443)
    assert_false(loopback.tls)


def test_serves_only_apns() raises:
    var provider = _Provider(
        _http(),
        _key(),
        String(_TOPIC),
        ApnsEndpoint.production(),
        _MovableClock(_T),
    )
    assert_true(provider.serves(DeviceTransport.apns()))
    assert_false(provider.serves(DeviceTransport.fcm()))
    assert_false(provider.serves(DeviceTransport.webpush()))
    assert_false(provider.serves(DeviceTransport.wns()))
    assert_false(provider.serves(DeviceTransport(String("APNS"))))
    assert_false(provider.serves(DeviceTransport(String(""))))

    var rt = _blocking_runtime()
    var nowhere = _Provider(
        _http(),
        _key(),
        String(_TOPIC),
        ApnsEndpoint.loopback_plaintext(_closed_port()),
        _MovableClock(_T),
    )
    var bound = nowhere^.on_reactor[_Rt](rt.reactor())
    assert_true(bound.serves(DeviceTransport.apns()))
    assert_false(bound.serves(DeviceTransport.fcm()))
    assert_false(bound.serves(DeviceTransport.webpush()))
    assert_false(bound.serves(DeviceTransport.wns()))
    assert_false(bound.serves(DeviceTransport(String("APNS"))))
    assert_false(bound.serves(DeviceTransport(String(""))))
    var o = bound.send_one(
        _apns(String("not-hex")), String("evt-0001"), String("job.failed")
    )
    assert_equal(o.name(), "dead", "a token that is not hex, bound")


def test_system_clock_reads_the_wall_clock() raises:
    var clock = SystemApnsClock()
    var before = now_unix_ms() // Int64(1000)
    var read = clock.now_unix_seconds()
    var after = now_unix_ms() // Int64(1000)
    assert_true(before <= read and read <= after)


# -----------------------------------------------------------------------------
# A send from a task on the work-stealing runtime.
# -----------------------------------------------------------------------------


def _task_reactor() raises -> Reactor[NoopSink]:
    """A reactor the task owns and passes to the send. The worker's own
    runtime refuses a `BlockingRuntime` on its thread; a reactor is not a
    runtime. http_client's `send_buffered` takes a per-core `Reactor`, not
    the task's share of the shared reactor, so the send blocks this worker
    on this reactor until the answer comes: the test shows the provider
    starts no runtime, not that the send parks the task."""
    comptime if CompilationTarget.is_macos():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)
    else:
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)


def _send_one_wake(port: UInt16) raises -> DeliveryOutcome:
    """Build a provider for the fake APNs on `port` and send one wake to the
    token it accepts, on a reactor of this thread's own."""
    var reactor = _task_reactor()
    var provider = _Provider(
        _http(),
        _key(),
        String(_TOPIC),
        ApnsEndpoint.loopback_plaintext(port),
        _MovableClock(_T),
    )
    return provider.send_one[WorkStealingRuntime[_WorkerSend]](
        _apns(String("aa01")), String("evt-0004"), String("job.failed"), reactor
    )


struct _WorkerSend(StealableTask):
    """A task whose one step sends one wake (`_send_one_wake`) on the worker
    that runs it, and finishes with the outcome's name. A step on a thread
    not marked as driving a runtime fails instead, so the test cannot pass
    off a worker."""

    comptime Output = String

    var port: UInt16

    def __init__(out self, port: UInt16):
        self.port = port

    def step(mut self, mut io: StepIo) -> TaskStep[String]:
        if not thread_drives_runtime():
            return TaskStep[String].error(
                String("the step ran on a thread that drives no runtime")
            )
        try:
            return TaskStep[String].done(_send_one_wake(self.port).name())
        except e:
            return TaskStep[String].error(String(e))


struct _WorkerLeg(ClientLeg):
    var port: UInt16
    var kind: UInt8
    var message: String
    var value: String

    def __init__(out self, port: UInt16):
        self.port = port
        self.kind = UInt8(255)
        self.message = String()
        self.value = String()

    def run(mut self) raises:
        var rt = WorkStealingRuntime[_WorkerSend](
            WorkStealingConfig(
                blocking_queue=1,
                blocking_threads=1,
                max_registrations=4,
                max_tasks=1,
                worker_threads=Optional[Int](1),
            )
        )
        var outcome = rt.spawn(_WorkerSend(self.port))^.join()
        self.kind = outcome.kind()
        self.message = outcome.message()
        if self.kind == OUTCOME_DONE:
            self.value = outcome.take_value()
        _ = rt^


def test_send_from_a_work_stealing_task() raises:
    var router = Router()
    router.add(HttpMethod.post(), "/", 0)
    var server = HttpServer(
        config=HttpServerConfig.default_ephemeral(), router=router^
    )
    var port = server.local_port()
    var loop = DispatchServeLoop(server^, _FakeApns())
    var leg = _WorkerLeg(port)
    serve_while(loop, leg)

    assert_equal(leg.message, "", "the task's error")
    assert_equal(Int(leg.kind), Int(OUTCOME_DONE), "the task's outcome")
    assert_equal(leg.value, "accepted")
    ref fake = loop.dispatcher
    assert_equal(len(fake.paths), 1, "requests the fake received")
    assert_equal(fake.paths[0], "/3/device/aa01")
    assert_equal(
        fake.bodies[0], apns_wake_json(String("evt-0004"), String("job.failed"))
    )


def main() raises:
    test_serves_only_apns()
    print("PASS serves only apns")
    test_system_clock_reads_the_wall_clock()
    print("PASS the system clock reads the wall clock")
    test_configuration_refusals()
    print("PASS configuration refusals")
    test_send_over_loopback()
    print("PASS send over loopback")
    test_send_from_a_work_stealing_task()
    print("PASS send from a work-stealing task")
