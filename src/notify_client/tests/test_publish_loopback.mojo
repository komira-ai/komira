# =============================================================================
# notify_client/tests/test_publish_loopback.mojo -- `NotifyClient` over a
#   real socket, against a fake notification service on 127.0.0.1.
# =============================================================================
#
# `_FakeService` is an http_server `RequestDispatcher` on an ephemeral
# loopback port that keeps the service's one rule: one notification per
# dedupe key, ever (an insert-if-absent on the key). It records every request
# as it arrived (method, path, Authorization, Content-Type, body) and answers:
#
#   a bearer other than `_BEARER`         401 {code: invalid_token}
#   kind `down`                           503 {code: store_unavailable}
#   kind `garbled`                        200 with a body that is not JSON
#   a resolve with no key                 400 {code: resolve_needs_dedupe_key}
#   a resolve of a key it holds           200 {notification}
#   a resolve of a key it does not hold   200 {notification: null}
#   an explicit empty recipient list      200 {notification: null, created: false}
#   a publish of a key it holds           200 {notification, created: false}
#   any other publish                     201 {notification, created: true}
#
# The app's token comes from oauth's `ClientCredentialSource` over a
# scripted token endpoint (`_TokenEndpoint`), which answers `_BEARER`, or
# raises once armed `down`. Each leg is a synchronous caller: it builds a
# `BlockingRuntime` on its own thread and passes that runtime's reactor to
# every call.
#
# What each test proves:
#   * test_crossing_a_bucket_boundary_writes_a_second_notification: three
#     publishes keyed with `bucketed_dedupe_key` 1000, 900 and 800 ms before a
#     grid line make one notification and two repeats of it; a fourth 100 ms
#     past the line, 1100 ms after the first, makes a second notification under a
#     second key. The bound is one per bucket, not one per 300 s of wall
#     time. Catches a key without the bucket (one notification ever) and a
#     bucket that does not roll.
#   * test_twelve_restarts_in_one_bucket_still_write_one_notification: twelve
#     publishes a second apart inside one bucket make one notification, and
#     the service is asked all twelve times (the client keeps no local memo
#     that would break the bound across a producer's replicas).
#   * test_the_request_as_it_arrived: POST /v1/notifications, `Bearer` and
#     the app's token, the JSON content type, and each body byte for byte as
#     `notice_json` writes it; one token request for every call while the
#     token is fresh.
#   * test_a_failing_service_never_raises_into_the_caller_and_is_named_once:
#     a 503 with the service's error, a 2xx that is not the service's reply,
#     a refused bearer, a closed port, a token endpoint that is down and a
#     resolve with no key: each call returns (a raise fails the test), comes
#     back FAILED with its status and code, adds exactly one to
#     `failures_named()`, and leaves exactly its own line as
#     `last_failure()` (compared whole, except the closed port, whose
#     connect error text, kept verbatim after `no answer: `, is the
#     transport's own). A successful call between them adds
#     no line. No line holds the notice's title or body.
#   * test_resolve_and_the_null_replies: a resolve of a held key is RESOLVED
#     with its id, of a key nothing holds NOTHING_LIVE; an explicit empty
#     recipient list is NO_RECIPIENTS, sent as `"recipients":[]`.
# =============================================================================

from std.collections.dict import Dict
from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from encoding import base64_url_decode_nopad
from http_client.client import HttpClient
from http_core.codec import HttpMethod, HttpRequest, HttpResponse
from http_core.transport.kernel_tcp import KernelTcpConnector
from http_server.dispatch import RequestDispatcher
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig
from jose import JwsSigner
from json import parse_json_bytes
from oauth import (
    ClientCredentialSource,
    TokenEndpointReply,
    TokenEndpointTransport,
    render_token_response,
)
from secret_store import SecretValue

from komira_http_tls_e2e import ClientLeg, DispatchServeLoop, serve_while

from notify_client import (
    NOTIFY_CREATED,
    NOTIFY_FAILED,
    NOTIFY_NOTHING_LIVE,
    NOTIFY_NO_RECIPIENTS,
    NOTIFY_REPEATED,
    NOTIFY_RESOLVED,
    SERVICE_EVENT_WINDOW_US,
    Notice,
    NotifyClient,
    NotifyEndpoint,
    NotifyOutcome,
    NotifyPerson,
    bucketed_dedupe_key,
    notice_json,
    notify_outcome_name,
)


comptime _BEARER = "tok-app-7f3a"
comptime _A3_D = "jpsQnnGQmL-YBIffH1136cspYG6-0iY7X1fCE9-E9LI"
comptime _REQUEST_TIMEOUT_US = 10_000_000
# 2026-11-01T00:00:00Z, a time on the 300 s grid.
comptime _T0_US: Int64 = 1_793_491_200_000_000
comptime _TITLE = "Service is crash looping"
comptime _BODY = "job_id=j-1 restarts=3 window_seconds=300"

comptime _Client = NotifyClient[KernelTcpConnector, _TokenEndpoint]
comptime _RT = BlockingRuntime[NoopSink]


# -----------------------------------------------------------------------------
# The scripted token endpoint.
# -----------------------------------------------------------------------------


struct _TokenEndpoint(TokenEndpointTransport, Movable):
    """Answers `token` for an hour, or raises when `down`."""

    var token: String
    var down: Bool
    var asked: Int

    def __init__(out self, var token: String, down: Bool):
        self.token = token^
        self.down = down
        self.asked = 0

    def post_form(mut self, url: String, form: String) raises -> TokenEndpointReply:
        self.asked += 1
        if self.down:
            raise Error("scripted: the token endpoint is down")
        return TokenEndpointReply(200, render_token_response(self.token, 3600, ""))


def _tokens(token: String, down: Bool) raises -> ClientCredentialSource[_TokenEndpoint]:
    var d = base64_url_decode_nopad(_A3_D)
    return ClientCredentialSource[_TokenEndpoint](
        _TokenEndpoint(token.copy(), down),
        JwsSigner.es256(SecretValue(Span(d))),
        client_id="app-jobs",
        token_endpoint="https://issuer.example/token",
        assertion_audience="https://issuer.example",
        resource="https://notify.example",
        scope="",
    )


def _runtime() raises -> _RT:
    """The leg's own runtime, as a synchronous program builds one."""
    return _RT.new(NoopSink(_placeholder=UInt8(0)))


def _http() raises -> HttpClient[KernelTcpConnector]:
    return HttpClient[KernelTcpConnector].with_request_timeout_us(
        KernelTcpConnector.new(), _REQUEST_TIMEOUT_US
    )


def _client(
    port: UInt16, token: String = String(_BEARER), down: Bool = False
) raises -> _Client:
    return _Client(_http(), _tokens(token, down), NotifyEndpoint.loopback_plaintext(port))


# -----------------------------------------------------------------------------
# The fake service, stepped on the server's thread.
# -----------------------------------------------------------------------------


def _json_response(status: Int, body: String) -> HttpResponse:
    var resp = HttpResponse(Int32(status))
    resp.headers[String("content-type")] = String("application/json")
    resp.headers[String("content-length")] = String(body.byte_length())
    var bytes = List[UInt8]()
    bytes.extend(Span(body.as_bytes()))
    resp.body = bytes^
    return resp^


def _error(status: Int, code: String, message: String) -> HttpResponse:
    return _json_response(
        status, String('{"code":"') + code + '","message":"' + message + '"}'
    )


def _notification(id: String) -> String:
    return String('{"id":"') + id + '","state":"open"}'


struct _FakeService(RequestDispatcher):
    var methods: List[String]
    var paths: List[String]
    var auths: List[String]
    var types: List[String]
    var bodies: List[String]
    var held: Dict[String, String]
    var made: Int

    def __init__(out self):
        self.methods = List[String]()
        self.paths = List[String]()
        self.auths = List[String]()
        self.types = List[String]()
        self.bodies = List[String]()
        self.held = Dict[String, String]()
        self.made = 0

    def dispatch[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        var auth = req.headers.get(String("authorization")).or_else(String("<absent>"))
        self.methods.append(
            String("POST") if req.method.code == HttpMethod.post().code else String("other")
        )
        self.paths.append(String(req.path))
        self.auths.append(auth.copy())
        self.types.append(req.headers.get(String("content-type")).or_else(String("<absent>")))
        self.bodies.append(String(from_utf8=Span(req.body)))
        if auth != String("Bearer ") + _BEARER:
            return _error(401, "invalid_token", "the token is not valid")
        var doc = parse_json_bytes(req.body, 16)
        var kind = doc.get("kind").as_string()
        if kind == "down":
            return _error(503, "store_unavailable", "the store did not answer")
        if kind == "garbled":
            return _json_response(200, String("<html>a proxy page</html>"))
        var key = String()
        if doc.has("dedupeKey"):
            key = doc.get("dedupeKey").as_string()
        if doc.has("resolve") and doc.get("resolve").as_bool():
            if key.byte_length() == 0:
                return _error(400, "resolve_needs_dedupe_key", "a resolve names its key")
            if key in self.held:
                return _json_response(
                    200, String('{"notification":') + _notification(self.held[key]) + "}"
                )
            return _json_response(200, String('{"notification":null}'))
        if doc.has("recipients") and doc.get("recipients").array_len() == 0:
            return _json_response(200, String('{"notification":null,"created":false}'))
        if key.byte_length() > 0 and key in self.held:
            return _json_response(
                200,
                String('{"notification":') + _notification(self.held[key]) + ',"created":false}',
            )
        self.made += 1
        var id = String("env-1.n.") + String(self.made)
        if key.byte_length() > 0:
            self.held[key] = id
        return _json_response(
            201, String('{"notification":') + _notification(id) + ',"created":true}'
        )


def _closed_port() raises -> UInt16:
    """A loopback port that was just bound and released."""
    var router = Router()
    router.add(HttpMethod.post(), "/", 0)
    var s = HttpServer(config=HttpServerConfig.default_ephemeral(), router=router^)
    var port = s.local_port()
    _ = s^
    return port


def _crashloop(job: String, now_us: Int64) raises -> Notice:
    var parts = List[String]()
    parts.append(job)
    return Notice(
        String("service_crashloop"),
        String(_TITLE),
        body=String(_BODY),
        dedupe_key=bucketed_dedupe_key(String("service_crashloop"), parts, now_us),
    )


def _kind(o: NotifyOutcome) -> String:
    return notify_outcome_name(o.kind)


def _keys(job: String, times: List[Int64]) raises -> List[String]:
    var out = List[String]()
    for t in times:
        out.append(_crashloop(job, t).dedupe_key.value().copy())
    return out^


# -----------------------------------------------------------------------------
# The client legs, each run on its own thread against the fake.
# -----------------------------------------------------------------------------


struct _PublishTimes(ClientLeg):
    """Publishes the crash-loop notice of `job` once at each of `times`."""

    var port: UInt16
    var job: String
    var times: List[Int64]
    var outcomes: List[NotifyOutcome]
    var named: Int

    def __init__(out self, port: UInt16, var job: String, var times: List[Int64]):
        self.port = port
        self.job = job^
        self.times = times^
        self.outcomes = List[NotifyOutcome]()
        self.named = -1

    def run(mut self) raises:
        var rt = _runtime()
        ref reactor = rt.reactor()
        var client = _client(self.port)
        for t in self.times:
            self.outcomes.append(client.publish[_RT](_crashloop(self.job, t), t, reactor))
        self.named = client.failures_named()


def test_crossing_a_bucket_boundary_writes_a_second_notification() raises:
    # Three publishes 1000, 900 and 800 ms before the grid line at 5 * W past
    # _T0_US, then one 100 ms after it.
    var line = _T0_US + SERVICE_EVENT_WINDOW_US * Int64(5)
    var times: List[Int64] = [
        line - Int64(1_000_000),
        line - Int64(900_000),
        line - Int64(800_000),
        line + Int64(100_000),
    ]
    var router = Router()
    router.add(HttpMethod.post(), "/", 0)
    var server = HttpServer(config=HttpServerConfig.default_ephemeral(), router=router^)
    var port = server.local_port()
    var loop = DispatchServeLoop(server^, _FakeService())
    var leg = _PublishTimes(port, String("j-1"), times.copy())
    serve_while(loop, leg)

    var keys = _keys(String("j-1"), times)
    var before = String(line // SERVICE_EVENT_WINDOW_US - Int64(1))
    var after = String(line // SERVICE_EVENT_WINDOW_US)
    assert_equal(keys[0], String("service_crashloop:j-1:") + before)
    assert_equal(keys[2], keys[0], "the first three share the bucket before the line")
    assert_equal(keys[3], String("service_crashloop:j-1:") + after)

    assert_equal(len(leg.outcomes), 4)
    assert_equal(_kind(leg.outcomes[0]), notify_outcome_name(NOTIFY_CREATED))
    assert_equal(leg.outcomes[0].http_status, 201)
    assert_equal(leg.outcomes[0].notification_id, "env-1.n.1")
    for i in range(1, 3):
        assert_equal(_kind(leg.outcomes[i]), notify_outcome_name(NOTIFY_REPEATED), "#" + String(i))
        assert_equal(leg.outcomes[i].http_status, 200)
        assert_equal(leg.outcomes[i].notification_id, "env-1.n.1", "the same notification")
    assert_equal(
        _kind(leg.outcomes[3]),
        notify_outcome_name(NOTIFY_CREATED),
        "the bucket rolled 1100 ms after the first publish: a second notification",
    )
    assert_equal(leg.outcomes[3].notification_id, "env-1.n.2")
    ref fake = loop.dispatcher
    assert_equal(len(fake.bodies), 4, "the service was asked every time")
    assert_equal(fake.made, 2, "two notifications, one per bucket")
    assert_equal(leg.named, 0, "no failure named")
    print("  test_crossing_a_bucket_boundary_writes_a_second_notification PASS")


def test_twelve_restarts_in_one_bucket_still_write_one_notification() raises:
    var base = _T0_US + SERVICE_EVENT_WINDOW_US * Int64(9)
    var times = List[Int64]()
    for i in range(12):
        times.append(base + Int64(i) * Int64(1_000_000))
    var router = Router()
    router.add(HttpMethod.post(), "/", 0)
    var server = HttpServer(config=HttpServerConfig.default_ephemeral(), router=router^)
    var port = server.local_port()
    var loop = DispatchServeLoop(server^, _FakeService())
    var leg = _PublishTimes(port, String("j-2"), times.copy())
    serve_while(loop, leg)

    assert_equal(len(leg.outcomes), 12)
    assert_equal(_kind(leg.outcomes[0]), notify_outcome_name(NOTIFY_CREATED))
    for i in range(1, 12):
        assert_equal(_kind(leg.outcomes[i]), notify_outcome_name(NOTIFY_REPEATED), "#" + String(i))
        assert_equal(leg.outcomes[i].notification_id, leg.outcomes[0].notification_id)
    ref fake = loop.dispatcher
    assert_equal(len(fake.bodies), 12, "the client kept no memo: the service was asked 12 times")
    assert_equal(fake.made, 1, "twelve publishes in one bucket are one notification")
    var keys = _keys(String("j-2"), times)
    for i in range(12):
        assert_equal(keys[i], keys[0], "one key for the whole bucket")
    print("  test_twelve_restarts_in_one_bucket_still_write_one_notification PASS")


def _full_notice() -> Notice:
    var people: List[NotifyPerson] = [
        NotifyPerson(String("https://issuer.example"), String("person-1")),
        NotifyPerson(String("https://issuer.example"), String("person-2")),
    ]
    return Notice(
        String("review_pending"),
        String("A review is waiting for you"),
        severity=String("info"),
        body=String("review=r-7"),
        source_ref=String("review:r-7"),
        link=String("https://reviews.example/r-7"),
        dedupe_key=String("review_pending:r-7"),
        recipients=people^,
    )


struct _WireLeg(ClientLeg):
    var port: UInt16
    var outcomes: List[NotifyOutcome]
    var token_asks: Int

    def __init__(out self, port: UInt16):
        self.port = port
        self.outcomes = List[NotifyOutcome]()
        self.token_asks = -1

    def run(mut self) raises:
        var rt = _runtime()
        ref reactor = rt.reactor()
        var client = _client(self.port)
        self.outcomes.append(client.publish[_RT](_full_notice(), _T0_US, reactor))
        self.outcomes.append(
            client.publish[_RT](
                Notice(String("job_failed"), String("A job failed")), _T0_US + Int64(1_000_000), reactor
            )
        )
        self.outcomes.append(client.resolve[_RT](_full_notice(), _T0_US + Int64(2_000_000), reactor))
        self.token_asks = client.tokens().transport().asked


def test_the_request_as_it_arrived() raises:
    var router = Router()
    router.add(HttpMethod.post(), "/", 0)
    var server = HttpServer(config=HttpServerConfig.default_ephemeral(), router=router^)
    var port = server.local_port()
    var loop = DispatchServeLoop(server^, _FakeService())
    var leg = _WireLeg(port)
    serve_while(loop, leg)

    ref fake = loop.dispatcher
    assert_equal(len(fake.bodies), 3)
    for i in range(3):
        assert_equal(fake.methods[i], "POST", "method #" + String(i))
        assert_equal(fake.paths[i], "/v1/notifications", "path #" + String(i))
        assert_equal(fake.auths[i], String("Bearer ") + _BEARER, "Authorization #" + String(i))
        assert_equal(fake.types[i], "application/json; charset=utf-8", "Content-Type #" + String(i))
    assert_equal(fake.bodies[0], notice_json(_full_notice(), False))
    assert_equal(
        fake.bodies[1], String('{"kind":"job_failed","title":"A job failed"}'), "nothing left out is sent"
    )
    assert_equal(fake.bodies[2], notice_json(_full_notice(), True))
    assert_true(fake.bodies[2].endswith(',"resolve":true}'), "a resolve says so")
    assert_equal(_kind(leg.outcomes[0]), notify_outcome_name(NOTIFY_CREATED))
    assert_equal(_kind(leg.outcomes[1]), notify_outcome_name(NOTIFY_CREATED), "no key: a new one")
    assert_equal(_kind(leg.outcomes[2]), notify_outcome_name(NOTIFY_RESOLVED))
    assert_equal(leg.outcomes[2].notification_id, leg.outcomes[0].notification_id)
    assert_equal(leg.token_asks, 1, "one token request while the token is fresh")
    print("  test_the_request_as_it_arrived PASS")


struct _FailLeg(ClientLeg):
    """Each call, then the failure count and the last line after it."""

    var port: UInt16
    var closed_port: UInt16
    var outcomes: List[NotifyOutcome]
    var named: List[Int]
    var lines: List[String]

    def __init__(out self, port: UInt16, closed_port: UInt16):
        self.port = port
        self.closed_port = closed_port
        self.outcomes = List[NotifyOutcome]()
        self.named = List[Int]()
        self.lines = List[String]()

    def _note(mut self, var o: NotifyOutcome, client: _Client):
        self.outcomes.append(o^)
        self.named.append(client.failures_named())
        self.lines.append(client.last_failure())

    def run(mut self) raises:
        var rt = _runtime()
        ref reactor = rt.reactor()
        var client = _client(self.port)
        var t = _T0_US
        # 0: the service answers 503.
        var down = Notice(
            String("down"), String(_TITLE), body=String(_BODY), dedupe_key=String("down:x")
        )
        self._note(client.publish[_RT](down, t, reactor), client)
        # 1: a success between failures names nothing.
        self._note(client.publish[_RT](_crashloop(String("j-3"), t), t, reactor), client)
        # 2: a 2xx that is not the service's reply.
        self._note(
            client.publish[_RT](Notice(String("garbled"), String(_TITLE), body=String(_BODY)), t, reactor),
            client,
        )
        # 3: a resolve with no key.
        self._note(
            client.resolve[_RT](Notice(String("service_crashloop"), String(_TITLE)), t, reactor), client
        )

        # 4: a bearer the service refuses.
        var stranger = _client(self.port, token=String("tok-someone-else"))
        self._note(stranger.publish[_RT](_crashloop(String("j-4"), t), t, reactor), stranger)
        # 5: the token endpoint is down: nothing is sent.
        var tokenless = _client(self.port, down=True)
        self._note(tokenless.publish[_RT](_crashloop(String("j-5"), t), t, reactor), tokenless)
        # 6: nothing listens.
        var nowhere = _client(self.closed_port)
        self._note(nowhere.publish[_RT](_crashloop(String("j-6"), t), t, reactor), nowhere)


def test_a_failing_service_never_raises_into_the_caller_and_is_named_once() raises:
    var closed_port = _closed_port()
    var router = Router()
    router.add(HttpMethod.post(), "/", 0)
    var server = HttpServer(config=HttpServerConfig.default_ephemeral(), router=router^)
    var port = server.local_port()
    var loop = DispatchServeLoop(server^, _FakeService())
    var leg = _FailLeg(port, closed_port)
    serve_while(loop, leg)

    var b = String(_T0_US // SERVICE_EVENT_WINDOW_US)
    assert_equal(len(leg.outcomes), 7)

    ref o0 = leg.outcomes[0]
    assert_equal(_kind(o0), notify_outcome_name(NOTIFY_FAILED))
    assert_equal(o0.http_status, 503)
    assert_equal(o0.code, "store_unavailable")
    assert_equal(leg.named[0], 1, "one line for one failure")
    assert_equal(
        leg.lines[0],
        "notify_client: publish of kind down, key down:x, failed:"
        " HTTP 503 store_unavailable: the store did not answer",
    )

    assert_equal(_kind(leg.outcomes[1]), notify_outcome_name(NOTIFY_CREATED))
    assert_equal(leg.named[1], 1, "a success names nothing")
    assert_equal(leg.lines[1], leg.lines[0], "and leaves the last line as it was")

    ref o2 = leg.outcomes[2]
    assert_equal(_kind(o2), notify_outcome_name(NOTIFY_FAILED))
    assert_equal(o2.http_status, 200)
    assert_equal(o2.code, "")
    assert_equal(leg.named[2], 2)
    assert_equal(
        leg.lines[2],
        "notify_client: publish of kind garbled, key none, failed:"
        " HTTP 200, a reply that is not the service's",
    )

    ref o3 = leg.outcomes[3]
    assert_equal(o3.http_status, 400)
    assert_equal(o3.code, "resolve_needs_dedupe_key")
    assert_equal(leg.named[3], 3)
    assert_equal(
        leg.lines[3],
        "notify_client: resolve of kind service_crashloop, key none, failed:"
        " HTTP 400 resolve_needs_dedupe_key: a resolve names its key",
    )

    ref o4 = leg.outcomes[4]
    assert_equal(o4.http_status, 401)
    assert_equal(o4.code, "invalid_token")
    assert_equal(leg.named[4], 1, "the stranger's client named its one failure")
    assert_equal(
        leg.lines[4],
        String("notify_client: publish of kind service_crashloop, key service_crashloop:j-4:")
        + b + ", failed: HTTP 401 invalid_token: the token is not valid",
    )

    ref o5 = leg.outcomes[5]
    assert_equal(_kind(o5), notify_outcome_name(NOTIFY_FAILED))
    assert_equal(o5.http_status, 0)
    assert_equal(leg.named[5], 1)
    assert_equal(
        leg.lines[5],
        String("notify_client: publish of kind service_crashloop, key service_crashloop:j-5:")
        + b + ", failed: no access token: OAuthError: the token request failed",
    )

    ref o6 = leg.outcomes[6]
    assert_equal(_kind(o6), notify_outcome_name(NOTIFY_FAILED))
    assert_equal(o6.http_status, 0)
    assert_equal(leg.named[6], 1)
    var nowhere = (
        String("notify_client: publish of kind service_crashloop, key service_crashloop:j-6:")
        + b + ", failed: no answer: "
    )
    assert_true(leg.lines[6].startswith(nowhere), leg.lines[6])
    assert_true(
        leg.lines[6].byte_length() > nowhere.byte_length(),
        "the connect failure's own text follows, verbatim: " + leg.lines[6],
    )

    for i in range(7):
        assert_false(String(_TITLE) in leg.lines[i], "a line quoted the title: " + leg.lines[i])
        assert_false(String(_BODY) in leg.lines[i], "a line quoted the body: " + leg.lines[i])
        if i != 1:
            assert_equal(leg.outcomes[i].notification_id, "", "a failure names no notification")
            ref line = leg.lines[i]
            var at = line.find("failed: ").or_else(-1) + 8
            assert_equal(
                leg.outcomes[i].detail,
                String(line[byte = at : line.byte_length()]),
                "the line ends with the outcome's detail",
            )

    ref fake = loop.dispatcher
    # Calls 0 to 4 reached the service; 5 had no token and 6 no listener.
    assert_equal(len(fake.bodies), 5, "requests the service received")
    print("  test_a_failing_service_never_raises_into_the_caller_and_is_named_once PASS")


struct _NullLeg(ClientLeg):
    var port: UInt16
    var outcomes: List[NotifyOutcome]

    def __init__(out self, port: UInt16):
        self.port = port
        self.outcomes = List[NotifyOutcome]()

    def run(mut self) raises:
        var rt = _runtime()
        ref reactor = rt.reactor()
        var client = _client(self.port)
        var t = _T0_US
        var held = _crashloop(String("j-7"), t)
        self.outcomes.append(client.publish[_RT](held, t, reactor))
        self.outcomes.append(client.resolve[_RT](held, t, reactor))
        self.outcomes.append(client.resolve[_RT](_crashloop(String("j-8"), t), t, reactor))
        var nobody = Notice(
            String("chat_message"),
            String("A new message"),
            dedupe_key=String("chat_message:room-1:e-1"),
            recipients=List[NotifyPerson](),
        )
        self.outcomes.append(client.publish[_RT](nobody, t, reactor))


def test_resolve_and_the_null_replies() raises:
    var router = Router()
    router.add(HttpMethod.post(), "/", 0)
    var server = HttpServer(config=HttpServerConfig.default_ephemeral(), router=router^)
    var port = server.local_port()
    var loop = DispatchServeLoop(server^, _FakeService())
    var leg = _NullLeg(port)
    serve_while(loop, leg)

    assert_equal(_kind(leg.outcomes[0]), notify_outcome_name(NOTIFY_CREATED))
    assert_equal(_kind(leg.outcomes[1]), notify_outcome_name(NOTIFY_RESOLVED))
    assert_equal(leg.outcomes[1].notification_id, leg.outcomes[0].notification_id)
    assert_equal(_kind(leg.outcomes[2]), notify_outcome_name(NOTIFY_NOTHING_LIVE))
    assert_equal(leg.outcomes[2].notification_id, "")
    assert_equal(_kind(leg.outcomes[3]), notify_outcome_name(NOTIFY_NO_RECIPIENTS))
    assert_equal(leg.outcomes[3].notification_id, "")
    for o in leg.outcomes:
        assert_true(o.ok())
    ref fake = loop.dispatcher
    assert_equal(
        fake.bodies[3],
        String(
            '{"kind":"chat_message","title":"A new message",'
            '"dedupeKey":"chat_message:room-1:e-1","recipients":[]}'
        ),
        "an explicit empty list is sent",
    )
    print("  test_resolve_and_the_null_replies PASS")


def main() raises:
    test_crossing_a_bucket_boundary_writes_a_second_notification()
    test_twelve_restarts_in_one_bucket_still_write_one_notification()
    test_the_request_as_it_arrived()
    test_a_failing_service_never_raises_into_the_caller_and_is_named_once()
    test_resolve_and_the_null_replies()
    print("PASS notify_client loopback")
