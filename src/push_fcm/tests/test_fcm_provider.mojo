# =============================================================================
# push_fcm/tests/test_fcm_provider.mojo
# =============================================================================
#
# `FcmProvider` over gcp_fcm's `FcmClient` and http_core's scripted
# connector, which answers from a script and records the bytes written, so
# nothing leaves the process. The bearer comes from `_Source`, which answers
# a fixed token or raises a fixed error and counts how often it was asked.
#
# What the tests hold:
#   * routing: only `fcm` is served, byte for byte;
#   * the answer: 2xx ACCEPTED; 404, and UNREGISTERED at any status, DEAD;
#     400, 401, 403, 429, 5xx, a 3xx and no answer at all TRANSIENT, never
#     DEAD;
#   * the wire: one POST to the project's `messages:send` with the bearer,
#     whose data map is exactly `wake_data(id, kind)`;
#   * what raises: no access token, an empty one, an empty `id` or `kind`,
#     and a URL http_client refuses, each with gcp_fcm's own text and
#     nothing written; an empty credential token is TRANSIENT with nothing
#     sent and no token asked for, even with an empty `id`; a credential of
#     another transport handed straight to `send_one` is sent as an FCM
#     token (routing is `serves`, in the registry);
#   * in a `ProviderRegistry`: a refused dial, an accepted send, a 404, an
#     unserved transport and an empty token in one fan-out, with counts
#     that balance and dead credentials by position, and a token failure
#     stopping the fan-out with its error.
# =============================================================================

from std.memory import ArcPointer
from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from gcp_core import GcpTokenSource
from gcp_fcm import FcmClient, FcmWake, fcm_message_json
from http_client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from json import parse_json_value
from push_fcm import FcmProvider
from push_provider import (
    DeliveryOutcome,
    DeviceCredential,
    DeviceTransport,
    ProviderRegistry,
    wake_data,
)


comptime _RT = BlockingRuntime[NoopSink]
comptime _PROJECT = "demo-project"
comptime _BEARER = "example-bearer-token"
comptime _DEVICE = "device-token-1"
comptime _ID = "notif-42"
comptime _KIND = "job_failed"
comptime _OK_BODY = '{"name":"projects/demo-project/messages/0:7"}'
comptime _NOTHING_SENT = "nothing written"


struct _Source(GcpTokenSource, Movable, Deinitable):
    """Answers `token`, or raises `fail` when it is non-empty; every ask
    adds one to `asks`."""

    var token: String
    var fail: String
    var asks: ArcPointer[Int]

    def __init__(out self, token: String, fail: String, asks: ArcPointer[Int]):
        self.token = token.copy()
        self.fail = fail.copy()
        self.asks = asks.copy()

    def access_token(mut self) raises -> String:
        self.asks[] += 1
        if self.fail.byte_length() > 0:
            raise Error(self.fail)
        return self.token.copy()


comptime _Provider = FcmProvider[ScriptedConnector, _Source]


def _bytes(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(text.as_bytes()))
    return out^


def _answer(status_line: String, body: String) -> List[UInt8]:
    return _bytes(
        "HTTP/1.1 "
        + status_line
        + "\r\nContent-Type: application/json\r\nContent-Length: "
        + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n"
        + body
    )


def _fcm_error(status: Int, name: String, code: String) -> String:
    return (
        '{"error":{"code":'
        + String(status)
        + ',"message":"Requested entity was not found.","status":"'
        + name
        + '","details":[{"@type":'
        + '"type.googleapis.com/google.firebase.fcm.v1.FcmError",'
        + '"errorCode":"'
        + code
        + '"}]}}'
    )


def _rpc_error(status: Int, name: String) -> String:
    """An error envelope with no FcmError in it."""
    return (
        '{"error":{"code":'
        + String(status)
        + ',"message":"failed","status":"'
        + name
        + '"}}'
    )


def _provider(
    var connector: ScriptedConnector, var source: _Source
) raises -> _Provider:
    return _Provider(
        FcmClient[ScriptedConnector, _Source](
            HttpClient[ScriptedConnector].with_defaults(connector^),
            source^,
            String(_PROJECT),
        )
    )


def _answering(
    var script: List[UInt8],
    written: ArcPointer[List[UInt8]],
    asks: ArcPointer[Int],
) raises -> _Provider:
    """A provider whose one connection answers `script`, with a token
    source that answers `_BEARER`."""
    var stream = ScriptedStream.from_read_script_with_capture(script^, written)
    return _provider(
        ScriptedConnector.with_stream_tls(stream^),
        _Source(String(_BEARER), String(), asks),
    )


def _outcome_for(status_line: String, body: String) raises -> DeliveryOutcome:
    var written = ArcPointer[List[UInt8]](List[UInt8]())
    var asks = ArcPointer[Int](0)
    var provider = _answering(_answer(status_line, body), written, asks)
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    return provider.send_one[_RT](
        DeviceCredential.fcm(String(_DEVICE)), _ID, _KIND, reactor
    )


def _written_text(written: ArcPointer[List[UInt8]]) -> String:
    var copy = written[].copy()
    return String(unsafe_from_utf8=Span(copy))


def _raised(mut provider: _Provider, credential: DeviceCredential, id: String, kind: String) -> String:
    try:
        var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        var outcome = provider.send_one[_RT](credential, id, kind, reactor)
        return String("<no raise: ") + outcome.name() + ">"
    except e:
        return String(e)


def test_fcm_provider_serves_only_fcm() raises:
    var asks = ArcPointer[Int](0)
    var provider = _provider(
        ScriptedConnector(), _Source(String(_BEARER), String(), asks)
    )
    assert_true(provider.serves(DeviceTransport.fcm()), "serves fcm")
    assert_false(provider.serves(DeviceTransport.apns()), "not apns")
    assert_false(provider.serves(DeviceTransport.webpush()), "not webpush")
    assert_false(provider.serves(DeviceTransport.wns()), "not wns")
    assert_false(provider.serves(DeviceTransport(String("FCM"))), "not FCM")
    assert_false(provider.serves(DeviceTransport(String("fcm "))), "not `fcm `")
    assert_false(provider.serves(DeviceTransport(String(""))), "not empty")
    assert_equal(asks[], 0, "serves asks for no token")


def test_fcm_send_ok_is_accepted() raises:
    var written = ArcPointer[List[UInt8]](List[UInt8]())
    var asks = ArcPointer[Int](0)
    var provider = _answering(
        _answer(String("200 OK"), String(_OK_BODY)), written, asks
    )
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var outcome = provider.send_one[_RT](
        DeviceCredential.fcm(String(_DEVICE)), _ID, _KIND, reactor
    )
    assert_equal(outcome, DeliveryOutcome.accepted(), "a 200 is accepted")
    assert_equal(asks[], 1, "one token ask for one send")

    var request = _written_text(written)
    assert_true(
        request.startswith("POST /v1/projects/demo-project/messages:send "),
        "the project's messages:send",
    )
    assert_true(
        ("Bearer " + String(_BEARER) + "\r\n") in request,
        "the bearer from the token source",
    )
    var at = request.find("\r\n\r\n")
    assert_true(at > 0, "a request with a body")
    var body = String(request[byte = at + 4 : request.byte_length()])
    assert_equal(
        body,
        fcm_message_json(
            String(_DEVICE), FcmWake(String(_ID), String(_KIND))
        ),
        "gcp_fcm's body for a wake of id and kind",
    )
    var message = parse_json_value(body).get(String("message"))
    assert_equal(
        message.get(String("token")).as_string(),
        String(_DEVICE),
        "sent to the credential's token",
    )
    assert_equal(
        message.get(String("data")).serialize(),
        wake_data(_ID, _KIND).serialize(),
        "the data map is exactly {id, kind}",
    )
    assert_false('"source"' in body, "no source key")

    var written_apns = ArcPointer[List[UInt8]](List[UInt8]())
    var asks_apns = ArcPointer[Int](0)
    var direct = _answering(
        _answer(String("200 OK"), String(_OK_BODY)), written_apns, asks_apns
    )
    assert_equal(
        direct.send_one[_RT](
            DeviceCredential(
                DeviceTransport.apns(), String("apns-token"), String(), String()
            ),
            _ID,
            _KIND,
            reactor,
        ),
        DeliveryOutcome.accepted(),
        "send_one does not read the transport again: routing is serves'",
    )
    assert_true(
        '"token":"apns-token"' in _written_text(written_apns),
        "the credential's token is what is sent",
    )

    assert_equal(
        _outcome_for(String("299 OK"), String()),
        DeliveryOutcome.accepted(),
        "the top of 2xx, with no body, is accepted",
    )


def test_fcm_unregistered_404_is_dead() raises:
    assert_equal(
        _outcome_for(
            String("404 Not Found"),
            _fcm_error(404, String("NOT_FOUND"), String("UNREGISTERED")),
        ),
        DeliveryOutcome.dead(),
        "404 UNREGISTERED is dead",
    )
    assert_equal(
        _outcome_for(String("404 Not Found"), String()),
        DeliveryOutcome.dead(),
        "a bare 404 is dead",
    )
    assert_equal(
        _outcome_for(
            String("400 Bad Request"),
            _fcm_error(400, String("INVALID_ARGUMENT"), String("UNREGISTERED")),
        ),
        DeliveryOutcome.dead(),
        "UNREGISTERED on a 400 is dead",
    )
    assert_equal(
        _outcome_for(
            String("503 Service Unavailable"),
            _fcm_error(503, String("UNAVAILABLE"), String("UNREGISTERED")),
        ),
        DeliveryOutcome.dead(),
        "UNREGISTERED on a 503 is dead",
    )


def test_fcm_401_is_transient_not_dead() raises:
    assert_equal(
        _outcome_for(
            String("401 Unauthorized"),
            _rpc_error(401, String("UNAUTHENTICATED")),
        ),
        DeliveryOutcome.transient(),
        "a 401 is the sender's credentials: transient, not dead",
    )
    assert_equal(
        _outcome_for(
            String("403 Forbidden"),
            _fcm_error(403, String("PERMISSION_DENIED"), String("SENDER_ID_MISMATCH")),
        ),
        DeliveryOutcome.transient(),
        "a 403 is transient, not dead",
    )
    assert_equal(
        _outcome_for(
            String("400 Bad Request"),
            _fcm_error(400, String("INVALID_ARGUMENT"), String("INVALID_ARGUMENT")),
        ),
        DeliveryOutcome.transient(),
        "a 400 is transient, not dead",
    )
    assert_equal(
        _outcome_for(String("300 Multiple Choices"), String()),
        DeliveryOutcome.transient(),
        "the first status past 2xx is transient",
    )


def test_fcm_500_is_transient_not_dead() raises:
    assert_equal(
        _outcome_for(
            String("500 Internal Server Error"),
            _rpc_error(500, String("INTERNAL")),
        ),
        DeliveryOutcome.transient(),
        "a 500 is transient, not dead",
    )
    assert_equal(
        _outcome_for(
            String("503 Service Unavailable"),
            _fcm_error(503, String("UNAVAILABLE"), String("UNAVAILABLE")),
        ),
        DeliveryOutcome.transient(),
        "a 503 is transient, not dead",
    )
    assert_equal(
        _outcome_for(
            String("429 Too Many Requests"),
            _fcm_error(429, String("RESOURCE_EXHAUSTED"), String("QUOTA_EXCEEDED")),
        ),
        DeliveryOutcome.transient(),
        "a 429 is transient, not dead",
    )


def test_fcm_no_answer_is_transient_not_dead() raises:
    # A connector that claims TLS (so the https URL passes http_client's
    # scheme check) and refuses the dial.
    var connector = ScriptedConnector.with_stream_tls(ScriptedStream.empty())
    connector.arm_connect_error(Int64(111))
    var asks = ArcPointer[Int](0)
    var provider = _provider(
        connector^, _Source(String(_BEARER), String(), asks)
    )
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var outcome = provider.send_one[_RT](
        DeviceCredential.fcm(String(_DEVICE)), _ID, _KIND, reactor
    )
    assert_equal(
        outcome,
        DeliveryOutcome.transient(),
        "a refused connection is transient: the fan-out goes on",
    )
    assert_equal(asks[], 1, "the token was asked for before the dial")


def test_fcm_token_failure_raises() raises:
    var written = ArcPointer[List[UInt8]](List[UInt8]())
    var asks = ArcPointer[Int](0)
    var stream = ScriptedStream.from_read_script_with_capture(
        _answer(String("200 OK"), String(_OK_BODY)), written
    )
    var provider = _provider(
        ScriptedConnector.with_stream_tls(stream^),
        _Source(
            String(_BEARER),
            String('metadata server answered HTTP 503: {"secret":"s3cr3t"}'),
            asks,
        ),
    )
    assert_equal(
        _raised(provider, DeviceCredential.fcm(String(_DEVICE)), _ID, _KIND),
        "gcp_fcm: no access token (HTTP 503); nothing was sent",
        "a token failure raises with the status only",
    )
    assert_equal(asks[], 1, "asked once")
    assert_equal(len(written[]), 0, _NOTHING_SENT)

    var written_empty = ArcPointer[List[UInt8]](List[UInt8]())
    var asks_empty = ArcPointer[Int](0)
    var stream_empty = ScriptedStream.from_read_script_with_capture(
        _answer(String("200 OK"), String(_OK_BODY)), written_empty
    )
    var empty = _provider(
        ScriptedConnector.with_stream_tls(stream_empty^),
        _Source(String(), String(), asks_empty),
    )
    assert_equal(
        _raised(empty, DeviceCredential.fcm(String(_DEVICE)), _ID, _KIND),
        "gcp_fcm: the token source returned an empty token; nothing was sent",
        "an empty access token raises",
    )
    assert_equal(len(written_empty[]), 0, _NOTHING_SENT)


def test_fcm_empty_credential_is_transient_and_sends_nothing() raises:
    var written = ArcPointer[List[UInt8]](List[UInt8]())
    var asks = ArcPointer[Int](0)
    var provider = _answering(
        _answer(String("200 OK"), String(_OK_BODY)), written, asks
    )
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var outcome = provider.send_one[_RT](
        DeviceCredential.fcm(String()), _ID, _KIND, reactor
    )
    assert_equal(outcome, DeliveryOutcome.transient(), "an empty token is transient")
    # The credential is read first: an empty token with an empty id is that
    # credential's outcome, not the wake's refusal.
    assert_equal(
        provider.send_one[_RT](
            DeviceCredential.fcm(String()), String(), _KIND, reactor
        ),
        DeliveryOutcome.transient(),
        "an empty token is transient before the wake is checked",
    )
    assert_equal(asks[], 0, "no token asked for")
    assert_equal(len(written[]), 0, _NOTHING_SENT)


def test_fcm_empty_wake_field_raises() raises:
    var written = ArcPointer[List[UInt8]](List[UInt8]())
    var asks = ArcPointer[Int](0)
    var provider = _answering(
        _answer(String("200 OK"), String(_OK_BODY)), written, asks
    )
    assert_equal(
        _raised(provider, DeviceCredential.fcm(String(_DEVICE)), String(), _KIND),
        "gcp_fcm: the wake id is empty",
        "an empty id raises",
    )
    assert_equal(
        _raised(provider, DeviceCredential.fcm(String(_DEVICE)), _ID, String()),
        "gcp_fcm: the wake kind is empty",
        "an empty kind raises",
    )
    assert_equal(asks[], 0, "no token asked for a wake that is refused")
    assert_equal(len(written[]), 0, _NOTHING_SENT)


def test_fcm_url_invalid_raises() raises:
    var written = ArcPointer[List[UInt8]](List[UInt8]())
    var asks = ArcPointer[Int](0)
    var stream = ScriptedStream.from_read_script_with_capture(
        _answer(String("200 OK"), String(_OK_BODY)), written
    )
    # A plaintext connector under the public https endpoint.
    var provider = _provider(
        ScriptedConnector.with_stream(stream^),
        _Source(String(_BEARER), String(), asks),
    )
    assert_equal(
        _raised(provider, DeviceCredential.fcm(String(_DEVICE)), _ID, _KIND),
        "gcp_fcm: http_client refused the request URL"
        " (HttpError[URL_INVALID]: the endpoint's scheme and the connector"
        " disagree); nothing was sent",
        "a URL the connector cannot dial raises",
    )
    assert_equal(len(written[]), 0, _NOTHING_SENT)


def test_fcm_provider_in_a_registry_counts_balance() raises:
    # Dial 1 is refused; dial 2 answers 200 and dial 3 answers 404.
    var accepted_written = ArcPointer[List[UInt8]](List[UInt8]())
    var dead_written = ArcPointer[List[UInt8]](List[UInt8]())
    var connector = ScriptedConnector.with_stream_tls(
        ScriptedStream.from_read_script_with_capture(
            _answer(String("200 OK"), String(_OK_BODY)), accepted_written
        )
    )
    connector.arm_next(
        ScriptedStream.from_read_script_with_capture(
            _answer(
                String("404 Not Found"),
                _fcm_error(404, String("NOT_FOUND"), String("UNREGISTERED")),
            ),
            dead_written,
        )
    )
    connector.arm_connect_error(Int64(111))
    var asks = ArcPointer[Int](0)
    var registry = ProviderRegistry[_Provider](
        _provider(connector^, _Source(String(_BEARER), String(), asks))
    )
    var creds = List[DeviceCredential]()
    creds.append(DeviceCredential.fcm(String("device-token-refused")))
    creds.append(DeviceCredential.fcm(String("device-token-ok")))
    creds.append(DeviceCredential.fcm(String("device-token-gone")))
    creds.append(
        DeviceCredential(
            DeviceTransport.apns(), String("apns-token"), String(), String()
        )
    )
    creds.append(DeviceCredential.fcm(String()))
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var response = registry.notify[_RT](creds, _ID, _KIND, reactor)
    assert_equal(response.sent(), 5, "one outcome per credential")
    assert_equal(response.accepted(), 1, "the answered fcm token accepted")
    assert_equal(response.dead(), 2, "the 404 token and the unserved apns one")
    assert_equal(
        response.transient(), 2, "the refused dial and the empty token"
    )
    assert_equal(
        response.accepted() + response.dead() + response.transient(),
        response.sent(),
        "the counts balance",
    )
    var dead_at = response.dead_positions()
    assert_equal(len(dead_at), 2)
    assert_equal(dead_at[0], 2, "the 404 token, by position")
    assert_equal(dead_at[1], 3, "the apns credential, by position")
    assert_equal(asks[], 3, "one token ask per fcm send, none for the empty one")
    assert_true(
        '"token":"device-token-ok"' in _written_text(accepted_written),
        "the second credential went over the second dial",
    )
    assert_true(
        '"token":"device-token-gone"' in _written_text(dead_written),
        "the third credential went over the third dial",
    )

    var asks_failing = ArcPointer[Int](0)
    var failing = ProviderRegistry[_Provider](
        _provider(
            ScriptedConnector(),
            _Source(
                String(_BEARER),
                String("token endpoint answered HTTP 401: denied"),
                asks_failing,
            ),
        )
    )
    var two = List[DeviceCredential]()
    two.append(DeviceCredential.fcm(String("device-token-a")))
    two.append(DeviceCredential.fcm(String("device-token-b")))
    var message = String()
    var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    try:
        _ = failing.notify[_RT](two, _ID, _KIND, reactor)
    except e:
        message = String(e)
    assert_equal(
        message,
        "gcp_fcm: no access token (HTTP 401); nothing was sent",
        "a token failure stops the fan-out with its error",
    )
    assert_equal(asks_failing[], 1, "no later credential tried")


def main() raises:
    test_fcm_provider_serves_only_fcm()
    print("PASS only fcm is served")
    test_fcm_send_ok_is_accepted()
    print("PASS a 2xx is accepted, and the data map is exactly {id, kind}")
    test_fcm_unregistered_404_is_dead()
    print("PASS 404 and UNREGISTERED are dead")
    test_fcm_401_is_transient_not_dead()
    print("PASS 400, 401, 403 and 3xx are transient, not dead")
    test_fcm_500_is_transient_not_dead()
    print("PASS 429 and 5xx are transient, not dead")
    test_fcm_no_answer_is_transient_not_dead()
    print("PASS no answer is transient, not dead")
    test_fcm_token_failure_raises()
    print("PASS a token failure raises and sends nothing")
    test_fcm_empty_credential_is_transient_and_sends_nothing()
    print("PASS an empty credential token is transient and sends nothing")
    test_fcm_empty_wake_field_raises()
    print("PASS an empty id or kind raises and sends nothing")
    test_fcm_url_invalid_raises()
    print("PASS a URL the connector cannot dial raises")
    test_fcm_provider_in_a_registry_counts_balance()
    print("PASS in a registry the counts balance and a token failure stops it")
