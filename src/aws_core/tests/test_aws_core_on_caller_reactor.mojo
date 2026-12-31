# =============================================================================
# test_aws_core_on_caller_reactor.mojo — aws_core's forms that take the
# caller's runtime and reactor, from a synchronous caller
# =============================================================================
#
# docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime": a synchronous caller builds its own `BlockingRuntime` and passes
# its reactor. Each test here is such a caller (`_RT`, `_runtime()`), and
# holds what each form does on that reactor against what the form without a
# reactor does:
#
#   * the default chain's cache and its refresh windows (advisory: a failed
#     refresh keeps the cached credential; mandatory: it raises), through a
#     scripted container endpoint that implements only the send without a
#     reactor, which the trait's reactor form forwards to;
#   * a static source, and the shared source's named refresh failure, which
#     is the message the form without a reactor raises;
#   * the scheme-split credential transport's routing by scheme;
#   * the signed and unsigned sends with injected seams, retried after a
#     503 exactly as their forms without a reactor are;
#   * one buffered transport used by both forms, and a streamed body whose
#     send ran on the caller's reactor read by the form without one, which
#     is refused by name, also once a send without a reactor has run on the
#     same transport.
#
# Every connector is a http_core `ScriptedConnector` (no socket); the retry
# loop's clock and sleeper are injected, so nothing sleeps.
# =============================================================================

from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from aws_core import (
    AWS_CREDENTIAL_ADVISORY_REFRESH_SECONDS,
    AWS_CREDENTIAL_MANDATORY_REFRESH_SECONDS,
    AWS_STREAM_READ_ON_ITS_REACTOR,
    AwsConnectorTransport,
    AwsCredential,
    AwsCredentialParams,
    AwsEndpoint,
    AwsHttpTransport,
    AwsPayloadSigning,
    AwsStreamingTransport,
    CredentialHttpRequest,
    CredentialHttpResponse,
    CredentialTransport,
    DefaultChainCredsSource,
    FixedClock,
    Header,
    HttpResult,
    MapEnv,
    MapFiles,
    SHARED_CREDS_REFRESH_FAILED,
    SchemeSplitCredentialTransport,
    SharedCredsSource,
    StaticCredsSource,
    aws_standard_retry_policy,
    send_sigv4_signed_request_with,
    send_sigv4_signed_streaming_request,
    send_unsigned_request_with,
)
from http_client.body import EmptyBody
from http_client.body_pieces import BodyPieceWindow
from http_client.client import HttpClientConfig
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from retry import (
    ManualClock,
    NoBudget,
    RecordingSleeper,
    RetryLoop,
    SplitMix64Rng,
)


comptime _RT = BlockingRuntime[NoopSink]
"""The runtime of each test: a synchronous caller's."""

# 2026-09-19T12:00:00Z
comptime _NOW = 1789819200


def _runtime() raises -> _RT:
    return _RT.new(NoopSink(_placeholder=UInt8(0)))


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _answer(status: Int, reason: String, body: String) -> ScriptedStream:
    """A scripted server answer, closing the connection after it."""
    return ScriptedStream.from_read_script(
        _bytes(
            String("HTTP/1.1 ")
            + String(status)
            + " "
            + reason
            + "\r\nContent-Length: "
            + String(body.byte_length())
            + "\r\nConnection: close\r\n\r\n"
            + body
        )
    )


def _cred() -> AwsCredential:
    return AwsCredential(
        String("AKIDEXAMPLE"),
        String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"),
        String(""),
    )


def _endpoint() raises -> AwsEndpoint:
    return AwsEndpoint.parse(String("http://127.0.0.1:9000"), String("s3"))


def _loop() raises -> RetryLoop[ManualClock, RecordingSleeper, SplitMix64Rng]:
    return RetryLoop[ManualClock, RecordingSleeper, SplitMix64Rng](
        aws_standard_retry_policy(), ManualClock(), RecordingSleeper(), SplitMix64Rng(7)
    )


def _request() -> CredentialHttpRequest:
    return CredentialHttpRequest(
        String("GET"), String("http"), String("127.0.0.1"), 9000, String("/k")
    )


# ---- credential sources -----------------------------------------------------


struct _Container(CredentialTransport, Movable, Deinitable):
    """The container credentials endpoint, answering a temporary credential
    that expires an hour after `_NOW`, numbered by call; `down` refuses. It
    implements only the send without a reactor."""

    var calls: Int
    var down: Bool

    def __init__(out self):
        self.calls = 0
        self.down = False

    def send(
        mut self, req: CredentialHttpRequest
    ) raises -> CredentialHttpResponse:
        self.calls += 1
        if self.down:
            raise Error("connection refused")
        var body = String('{"AccessKeyId":"ASIACONTAINER') + String(self.calls)
        body += '","SecretAccessKey":"FAKEsecret","Token":"FAKE-TOKEN",'
        body += '"Expiration":"2026-09-19T13:00:00Z"}'
        return CredentialHttpResponse(200, body)


comptime _Chain = DefaultChainCredsSource[MapEnv, MapFiles, _Container, FixedClock]


def _chain() -> _Chain:
    var env = MapEnv()
    env.set("HOME", "/home/u")
    env.set("AWS_CONTAINER_CREDENTIALS_RELATIVE_URI", "/v2/credentials/example")
    return _Chain(
        AwsCredentialParams(), env^, MapFiles(), _Container(), FixedClock(_NOW)
    )


def test_default_chain_on_the_callers_reactor_keeps_its_refresh_windows() raises:
    """The reactor form resolves once, serves the cache until the advisory
    window, keeps the cached credential when a refresh in that window fails,
    and raises when a refresh in the mandatory window fails."""
    var rt = _runtime()
    var src = _chain()
    assert_equal(src.credentials[_RT](rt.reactor()).access_key_id, "ASIACONTAINER1")
    # Exactly ADVISORY seconds left: cached, the endpoint not asked.
    src.clock.unix_seconds = _NOW + 3600 - AWS_CREDENTIAL_ADVISORY_REFRESH_SECONDS
    assert_equal(src.credentials[_RT](rt.reactor()).access_key_id, "ASIACONTAINER1")
    assert_equal(src.transport.calls, 1)
    # In the advisory window with the endpoint down: tried, the cache kept.
    src.transport.down = True
    src.clock.unix_seconds = (
        _NOW + 3600 - AWS_CREDENTIAL_ADVISORY_REFRESH_SECONDS + 1
    )
    assert_equal(src.credentials[_RT](rt.reactor()).access_key_id, "ASIACONTAINER1")
    assert_equal(src.transport.calls, 2)
    assert_equal(src.resolutions, 1)
    # In the mandatory window: the failed refresh raises.
    src.clock.unix_seconds = (
        _NOW + 3600 - AWS_CREDENTIAL_MANDATORY_REFRESH_SECONDS + 1
    )
    var raised = False
    try:
        _ = src.credentials[_RT](rt.reactor())
    except e:
        raised = True
        var m = String(e)
        assert_true(m.find("did not answer").or_else(-1) >= 0, m)
    assert_true(raised, "a credential in the mandatory window was handed out")
    assert_equal(src.transport.calls, 3)
    # The endpoint back: a fresh credential, counted as a resolution.
    src.transport.down = False
    assert_equal(src.credentials[_RT](rt.reactor()).access_key_id, "ASIACONTAINER4")
    assert_equal(src.resolutions, 2)


def test_static_source_on_the_callers_reactor_hands_out_its_credential() raises:
    var rt = _runtime()
    var src = StaticCredsSource(_cred())
    assert_equal(src.credentials[_RT](rt.reactor()).access_key_id, "AKIDEXAMPLE")


def test_shared_source_on_the_callers_reactor_names_a_failed_refresh() raises:
    """With nothing cached and the endpoint down, the reactor form raises the
    shared source's named refresh failure, word for word what the form
    without a reactor raises."""
    var rt = _runtime()
    var plain = _chain()
    plain.transport.down = True
    var by_reactor = _chain()
    by_reactor.transport.down = True
    var without_reactor = SharedCredsSource[_Chain](plain^)
    var with_reactor = SharedCredsSource[_Chain](by_reactor^)
    var want = String("")
    try:
        _ = without_reactor.credentials()
    except e:
        want = String(e)
    assert_true(want.startswith(String(SHARED_CREDS_REFRESH_FAILED)), want)
    var got = String("")
    try:
        _ = with_reactor.credentials[_RT](rt.reactor())
    except e:
        got = String(e)
    assert_equal(got, want)


struct _Answers(AwsHttpTransport, Movable, Deinitable):
    """Answers every request with `status` and no body. It implements only
    the send without a reactor."""

    var status: Int
    var sent: Int

    def __init__(out self, status: Int):
        self.status = status
        self.sent = 0

    def send(mut self, req: CredentialHttpRequest) raises -> HttpResult:
        self.sent += 1
        return HttpResult(self.status, List[UInt8]())


def test_scheme_split_on_the_callers_reactor_routes_by_scheme() raises:
    """An http request goes to the plain transport, an https one to the TLS
    transport, and any other scheme is refused by name."""
    var rt = _runtime()
    var split = SchemeSplitCredentialTransport[_Answers, _Answers](
        _Answers(201), _Answers(202)
    )
    var req = _request()
    assert_equal(split.send[_RT](req, rt.reactor()).status, 201)
    req.scheme = String("https")
    assert_equal(split.send[_RT](req, rt.reactor()).status, 202)
    req.scheme = String("ftp")
    var got = String("")
    try:
        _ = split.send[_RT](req, rt.reactor())
    except e:
        got = String(e)
    assert_equal(
        got,
        "a credential request names a scheme that is neither http nor https",
    )


# ---- sends -----------------------------------------------------------------


def _unavailable_then_ok() raises -> AwsConnectorTransport[ScriptedConnector]:
    var c = ScriptedConnector.with_stream(
        _answer(
            503,
            "Service Unavailable",
            "<Error><Code>ServiceUnavailable</Code></Error>",
        )
    )
    c.arm_next(_answer(200, "OK", "done"))
    return AwsConnectorTransport[ScriptedConnector](HttpClientConfig.defaults(), c^)


def test_a_signed_send_on_the_callers_reactor_retries_a_503() raises:
    """A 503 is retried once, after one sleep of the injected sleeper, and
    the 200 that follows is returned."""
    var rt = _runtime()
    var transport = _unavailable_then_ok()
    var clock = FixedClock(_NOW)
    var loop = _loop()
    var budget = NoBudget()
    var res = send_sigv4_signed_request_with[_RT](
        transport,
        clock,
        loop,
        budget,
        String("GET"),
        _cred(),
        String("us-east-1"),
        String("s3"),
        _endpoint(),
        String("/bucket/object"),
        String(""),
        List[UInt8](),
        List[Header](),
        rt.reactor(),
    )
    assert_equal(res.status, 200)
    assert_equal(String(unsafe_from_utf8=Span(res.body)), "done")
    assert_equal(loop.attempts(), 2)
    assert_equal(len(loop.sleeper().slept), 1)


def test_an_unsigned_send_on_the_callers_reactor_retries_a_503() raises:
    var rt = _runtime()
    var transport = _unavailable_then_ok()
    var loop = _loop()
    var budget = NoBudget()
    var res = send_unsigned_request_with[_RT](
        transport,
        loop,
        budget,
        String("GET"),
        String("s3"),
        _endpoint(),
        String("/bucket/object"),
        String(""),
        List[UInt8](),
        List[Header](),
        rt.reactor(),
    )
    assert_equal(res.status, 200)
    assert_equal(loop.attempts(), 2)
    assert_equal(len(loop.sleeper().slept), 1)


def test_a_fake_transport_on_the_callers_reactor_answers_through_its_send() raises:
    """A transport that implements only the send without a reactor is sent
    through by the reactor form, once per attempt."""
    var rt = _runtime()
    var transport = _Answers(204)
    var loop = _loop()
    var budget = NoBudget()
    var res = send_unsigned_request_with[_RT](
        transport,
        loop,
        budget,
        String("DELETE"),
        String("s3"),
        _endpoint(),
        String("/bucket/object"),
        String(""),
        List[UInt8](),
        List[Header](),
        rt.reactor(),
    )
    assert_equal(res.status, 204)
    assert_equal(transport.sent, 1)


def test_one_transport_sends_on_the_callers_reactor_and_on_its_own() raises:
    """A send on the caller's reactor, then a send without one on the same
    transport, which runs on a runtime the transport builds then: both get
    their answers."""
    var rt = _runtime()
    var c = ScriptedConnector.with_stream(_answer(200, "OK", "first"))
    c.arm_next(_answer(200, "OK", "second"))
    var transport = AwsConnectorTransport[ScriptedConnector](
        HttpClientConfig.defaults(), c^
    )
    var first = transport.send[_RT](_request(), rt.reactor())
    assert_equal(String(unsafe_from_utf8=Span(first.body)), "first")
    var second = transport.send(_request())
    assert_equal(String(unsafe_from_utf8=Span(second.body)), "second")


def test_a_body_sent_on_the_callers_reactor_is_not_read_without_it() raises:
    """A streamed GET sent on the caller's reactor is answered; reading its
    body with the form that takes no reactor is refused by name, since the
    connection waits on the caller's reactor. After a send without a reactor
    on the same transport it is still refused, and that second body is read
    by the form without one."""
    var rt = _runtime()
    var c = ScriptedConnector.with_stream(_answer(200, "OK", "body"))
    c.arm_next(_answer(200, "OK", "second"))
    var transport = AwsStreamingTransport[ScriptedConnector](
        HttpClientConfig.defaults(), c^
    )
    var clock = FixedClock(_NOW)
    var resp = send_sigv4_signed_streaming_request[_RT](
        transport,
        clock,
        String("GET"),
        _cred(),
        String("us-east-1"),
        String("s3"),
        _endpoint(),
        String("/bucket/object"),
        String(""),
        EmptyBody.new(),
        List[Header](),
        AwsPayloadSigning.hashed(),
        rt.reactor(),
    )
    assert_equal(resp.status, 200)
    var window = BodyPieceWindow(pieces=1, piece_bytes=64)
    var got = String("")
    try:
        _ = transport.next_piece(resp, window)
    except e:
        got = String(e)
    assert_equal(got, String(AWS_STREAM_READ_ON_ITS_REACTOR))
    # A send without a reactor: the transport now has a runtime of its own.
    var own = transport.send(_request(), EmptyBody.new())
    got = String("")
    try:
        _ = transport.next_piece(resp, window)
    except e:
        got = String(e)
    assert_equal(got, String(AWS_STREAM_READ_ON_ITS_REACTOR))
    var piece = transport.next_piece(own, window)
    assert_true(Bool(piece), "the second body has a piece")
    var bytes = piece.take()
    assert_equal(len(bytes), 6)
    window.give_back(bytes^)


def main() raises:
    test_default_chain_on_the_callers_reactor_keeps_its_refresh_windows()
    test_static_source_on_the_callers_reactor_hands_out_its_credential()
    test_shared_source_on_the_callers_reactor_names_a_failed_refresh()
    test_scheme_split_on_the_callers_reactor_routes_by_scheme()
    test_a_signed_send_on_the_callers_reactor_retries_a_503()
    test_an_unsigned_send_on_the_callers_reactor_retries_a_503()
    test_a_fake_transport_on_the_callers_reactor_answers_through_its_send()
    test_one_transport_sends_on_the_callers_reactor_and_on_its_own()
    test_a_body_sent_on_the_callers_reactor_is_not_read_without_it()
    print("PASS aws_core forms on the caller's reactor")
