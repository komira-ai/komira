# The behaviour of the two runs_on_cost programs' own code, with no socket:
#
#   * the router (app_router.mojo) answers its two routes, 404 and 405;
#   * the flag reader, and each program's command line: one_place's port, and
#     every_place's `run_every_place` (place.mojo) over a server that records
#     which place it was asked to serve and on what port or address;
#   * the Runtime API client (lambda_client.mojo) over a ScriptedConnector:
#     the request each call puts on the wire, what it returns, and that it
#     raises on an answer the API does not give;
#   * every_place's Lambda arm (lambda_entry.mojo) end to end: a scripted
#     Runtime API hands one API Gateway event to the pump, the router answers
#     it, and the answer is POSTed back.

from std.memory import ArcPointer
from std.testing import assert_equal, assert_raises, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime

from http_core.codec.types import HttpMethod, HttpRequest, HttpResponse
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from http_server.serving.serverless_entry import parse_serve_port

from app_router import build_app_router, cli_port, flag_in
from lambda_client import RUNTIME_API_VERSION, RuntimeApiTransport, error_json
from lambda_entry import serve_router_on_lambda
from place import (
    PLACE_CLOUD_RUN,
    PLACE_LAMBDA,
    PLACE_OWNED_HOST,
    PLACE_SHARED_HOST,
    PlaceServer,
    place_of,
    run_every_place,
)


comptime _Rt = BlockingRuntime[NoopSink]
comptime _API = "127.0.0.1:9001"


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    for b in s.as_bytes():
        out.append(b)
    return out^


def _text(body: List[UInt8]) -> String:
    return String(unsafe_from_utf8=Span(body))


def _get(var path: String) raises -> HttpResponse:
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var router = build_app_router()
    return router.dispatch[_Rt](reactor, HttpRequest(HttpMethod.get(), path^))


def _answer(status_line: String, extra: String, body: String) -> List[UInt8]:
    """One Runtime API answer: `status_line`, the `extra` header lines, and
    `body`; the connection closes after it, so the next call dials again."""
    return _bytes(
        String("HTTP/1.1 ")
        + status_line
        + "\r\n"
        + extra
        + "Content-Length: "
        + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n"
        + body
    )


def _next_answer(request_id: String, event: String) -> List[UInt8]:
    return _answer(
        String("200 OK"),
        String("Lambda-Runtime-Aws-Request-Id: ") + request_id + "\r\n",
        event,
    )


def _accepted() -> List[UInt8]:
    return _answer(String("202 Accepted"), String(""), String('{"status":"OK"}'))


def _transport(
    var answers: List[List[UInt8]], capture: ArcPointer[List[UInt8]]
) raises -> RuntimeApiTransport[ScriptedConnector]:
    """A transport whose n-th dial is answered by `answers[n]`; every byte it
    writes lands in `capture`."""
    var conn = ScriptedConnector.with_stream(
        ScriptedStream.from_read_script_with_capture(answers[0].copy(), capture)
    )
    for i in range(1, len(answers)):
        conn.arm_next(
            ScriptedStream.from_read_script_with_capture(
                answers[i].copy(), capture
            )
        )
    return RuntimeApiTransport[ScriptedConnector](String(_API), conn^)


def _path(rest: String) -> String:
    return String("/") + RUNTIME_API_VERSION + "/runtime" + rest


# ----------------------------------------------------------------------------
# The router.
# ----------------------------------------------------------------------------


def test_healthz_answers_ok() raises:
    var resp = _get(String("/healthz"))
    assert_equal(Int(resp.status), 200)
    assert_equal(_text(resp.body), String("ok"))


def test_hello_greets_the_name_in_the_path() raises:
    var resp = _get(String("/hello/Ada"))
    assert_equal(Int(resp.status), 200)
    assert_equal(_text(resp.body), String("hello, Ada"))


def test_unknown_path_is_404() raises:
    assert_equal(Int(_get(String("/nope")).status), 404)


def test_wrong_verb_on_a_route_is_405() raises:
    var rt = _Rt.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var router = build_app_router()
    var resp = router.dispatch[_Rt](
        reactor, HttpRequest(HttpMethod.post(), String("/healthz"))
    )
    assert_equal(Int(resp.status), 405)


# ----------------------------------------------------------------------------
# The flags and the choice of place.
# ----------------------------------------------------------------------------


def test_flag_in_reads_the_value_after_the_name() raises:
    var args: List[String] = ["prog", "--host", "owned", "--port", "9000"]
    assert_equal(flag_in(args, String("--port")), String("9000"))
    assert_equal(flag_in(args, String("--host")), String("owned"))
    assert_equal(Int(parse_serve_port(flag_in(args, String("--port")))), 9000)


def test_flag_in_is_empty_when_absent_or_last() raises:
    var args: List[String] = ["prog", "--port"]
    assert_equal(flag_in(args, String("--port")), String(""))
    assert_equal(flag_in(args, String("--host")), String(""))
    # The program's own name is never read as a flag.
    var named: List[String] = ["--port", "9000"]
    assert_equal(flag_in(named, String("--port")), String(""))
    # No --port: Cloud Run's default port.
    assert_equal(Int(parse_serve_port(flag_in(args, String("--port")))), 8080)


def test_place_of_each_place() raises:
    var none = String("")
    assert_equal(
        place_of(String(_API), none, String("shared")), PLACE_LAMBDA
    )
    assert_equal(place_of(none, String("svc"), none), PLACE_CLOUD_RUN)
    assert_equal(place_of(none, none, String("owned")), PLACE_OWNED_HOST)
    assert_equal(place_of(none, none, String("shared")), PLACE_SHARED_HOST)
    assert_equal(place_of(none, none, none), PLACE_SHARED_HOST)


def test_place_of_markers_win_over_the_flag() raises:
    # Lambda wins over Cloud Run, and a marker wins over --host owned.
    assert_equal(
        place_of(String(_API), String("svc"), String("owned")), PLACE_LAMBDA
    )
    assert_equal(
        place_of(String(""), String("svc"), String("owned")), PLACE_CLOUD_RUN
    )


struct _Recorder(PlaceServer):
    """A PlaceServer that records the one call it gets instead of serving."""

    var served: String

    def __init__(out self):
        self.served = String("")

    def serve_on_lambda(mut self, api_address: String) raises:
        self.served = String("lambda ") + api_address

    def serve_on_cloud_run(mut self, port: UInt16) raises:
        self.served = String("cloud_run ") + String(Int(port))

    def serve_on_owned_host(mut self, port: UInt16) raises:
        self.served = String("owned_host ") + String(Int(port))

    def serve_on_shared_host(mut self, port: UInt16) raises:
        self.served = String("shared_host ") + String(Int(port))


def _every_place(
    args: List[String], lambda_api: String, k_service: String
) raises -> String:
    var rec = _Recorder()
    run_every_place(args, lambda_api, k_service, rec)
    return rec.served.copy()


def test_every_place_serves_lambda_at_the_marker_address() raises:
    # The flags do not matter on Lambda: the address is the marker's value.
    var args: List[String] = ["every_place", "--port", "9000", "--host", "owned"]
    assert_equal(
        _every_place(args, String(_API), String("svc")),
        String("lambda ") + _API,
    )


def test_every_place_serves_cloud_run_on_the_port_flag() raises:
    var args: List[String] = ["every_place", "--port", "9000", "--host", "owned"]
    assert_equal(
        _every_place(args, String(""), String("svc")), String("cloud_run 9000")
    )
    var bare: List[String] = ["every_place"]
    assert_equal(
        _every_place(bare, String(""), String("svc")), String("cloud_run 8080")
    )


def test_every_place_serves_an_owned_host_with_host_owned() raises:
    var args: List[String] = ["every_place", "--host", "owned", "--port", "0"]
    assert_equal(
        _every_place(args, String(""), String("")), String("owned_host 0")
    )


def test_every_place_serves_a_shared_host_otherwise() raises:
    var shared: List[String] = ["every_place", "--host", "shared", "--port", "7000"]
    assert_equal(
        _every_place(shared, String(""), String("")),
        String("shared_host 7000"),
    )
    # No flags at all: a shared host on Cloud Run's default port.
    var bare: List[String] = ["every_place"]
    assert_equal(
        _every_place(bare, String(""), String("")), String("shared_host 8080")
    )
    # An unreadable port is the default port, as GcpServerlessEntry reads it.
    var bad_port: List[String] = ["every_place", "--port", "http"]
    assert_equal(
        _every_place(bad_port, String(""), String("")),
        String("shared_host 8080"),
    )


def test_one_place_port_from_the_command_line() raises:
    var with_port: List[String] = ["one_place", "--port", "9000"]
    assert_equal(Int(cli_port(with_port)), 9000)
    var without: List[String] = ["one_place"]
    assert_equal(Int(cli_port(without)), 8080)
    var too_big: List[String] = ["one_place", "--port", "70000"]
    assert_equal(Int(cli_port(too_big)), 8080)


# ----------------------------------------------------------------------------
# The Runtime API client.
# ----------------------------------------------------------------------------


def test_next_invocation_returns_the_id_and_the_event() raises:
    var capture = ArcPointer[List[UInt8]](List[UInt8]())
    var answers: List[List[UInt8]] = [
        _next_answer(String("req-1"), String('{"rawPath":"/healthz"}'))
    ]
    var t = _transport(answers^, capture)
    var inv = t.next_invocation()
    assert_equal(inv.request_id, String("req-1"))
    assert_equal(inv.event, String('{"rawPath":"/healthz"}'))
    var wire = _text(capture[])
    assert_true(
        wire.startswith(
            String("GET ") + _path("/invocation/next") + " HTTP/1.1\r\n"
        ),
        wire,
    )
    assert_true(wire.lower().find("host: " + String(_API) + "\r\n").or_else(-1) >= 0, wire)


def test_next_invocation_without_a_request_id_raises() raises:
    var capture = ArcPointer[List[UInt8]](List[UInt8]())
    var answers: List[List[UInt8]] = [
        _answer(String("200 OK"), String(""), String("{}"))
    ]
    var t = _transport(answers^, capture)
    with assert_raises(
        contains="runtime api: next invocation has no Lambda-Runtime-Aws-Request-Id"
    ):
        _ = t.next_invocation()


def test_next_invocation_not_200_raises() raises:
    var capture = ArcPointer[List[UInt8]](List[UInt8]())
    var answers: List[List[UInt8]] = [
        _answer(String("500 Internal Server Error"), String(""), String(""))
    ]
    var t = _transport(answers^, capture)
    with assert_raises(contains="runtime api: next invocation answered 500"):
        _ = t.next_invocation()


def test_respond_ok_posts_the_payload() raises:
    var capture = ArcPointer[List[UInt8]](List[UInt8]())
    var answers: List[List[UInt8]] = [_accepted()]
    var t = _transport(answers^, capture)
    t.respond_ok(String("req-1"), String('{"statusCode":200}'))
    var wire = _text(capture[])
    assert_true(
        wire.startswith(
            String("POST ") + _path("/invocation/req-1/response") + " HTTP/1.1\r\n"
        ),
        wire,
    )
    assert_true(
        wire.lower().find("content-type: application/json\r\n").or_else(-1) >= 0, wire
    )
    assert_true(wire.endswith('\r\n\r\n{"statusCode":200}'), wire)


def test_respond_ok_not_202_raises() raises:
    var capture = ArcPointer[List[UInt8]](List[UInt8]())
    var answers: List[List[UInt8]] = [
        _answer(String("413 Payload Too Large"), String(""), String(""))
    ]
    var t = _transport(answers^, capture)
    with assert_raises(
        contains="runtime api: POST /invocation/req-1/response answered 413"
    ):
        t.respond_ok(String("req-1"), String("{}"))


def test_report_error_posts_the_error_document() raises:
    var capture = ArcPointer[List[UInt8]](List[UInt8]())
    var answers: List[List[UInt8]] = [_accepted()]
    var t = _transport(answers^, capture)
    t.report_error(String("req-2"), String('bad "event"'))
    var wire = _text(capture[])
    assert_true(
        wire.startswith(
            String("POST ") + _path("/invocation/req-2/error") + " HTTP/1.1\r\n"
        ),
        wire,
    )
    assert_true(
        wire.endswith(
            '\r\n\r\n{"errorType":"Runtime.Error","errorMessage":"bad \\"event\\""}'
        ),
        wire,
    )


def test_report_init_error_posts_to_init_error() raises:
    var capture = ArcPointer[List[UInt8]](List[UInt8]())
    var answers: List[List[UInt8]] = [_accepted()]
    var t = _transport(answers^, capture)
    t.report_init_error(String("no config"))
    var wire = _text(capture[])
    assert_true(
        wire.startswith(
            String("POST ") + _path("/init/error") + " HTTP/1.1\r\n"
        ),
        wire,
    )
    assert_true(
        wire.endswith(
            '\r\n\r\n{"errorType":"Runtime.Error","errorMessage":"no config"}'
        ),
        wire,
    )


def test_error_json_escapes_the_message() raises:
    assert_equal(
        error_json(String('a "b"\nc')),
        String('{"errorType":"Runtime.Error","errorMessage":"a \\"b\\"\\nc"}'),
    )


# ----------------------------------------------------------------------------
# every_place's Lambda arm, end to end.
# ----------------------------------------------------------------------------


def _apigw_get(path: String) -> String:
    return (
        String('{"version":"2.0","routeKey":"$default","rawPath":"')
        + path
        + '","rawQueryString":"","headers":{},'
        + '"requestContext":{"requestId":"gw-1","http":{"method":"GET"}},'
        + '"isBase64Encoded":false}'
    )


def test_lambda_arm_answers_an_event_through_the_router() raises:
    var capture = ArcPointer[List[UInt8]](List[UInt8]())
    var answers: List[List[UInt8]] = [
        _next_answer(String("req-7"), _apigw_get(String("/hello/Ada"))),
        _accepted(),
    ]
    var t = _transport(answers^, capture)
    assert_equal(serve_router_on_lambda(t, 1), 1)
    var wire = _text(capture[])
    var post = wire.find(
        String("POST ") + _path("/invocation/req-7/response") + " HTTP/1.1\r\n"
    ).or_else(-1)
    assert_true(post > 0, wire)
    var answer = String(wire[byte = post:])
    assert_true(answer.find('"statusCode":200').or_else(-1) >= 0, answer)
    assert_true(answer.find('"body":"hello, Ada"').or_else(-1) >= 0, answer)


def test_lambda_arm_reports_an_event_it_cannot_read() raises:
    var capture = ArcPointer[List[UInt8]](List[UInt8]())
    var answers: List[List[UInt8]] = [
        _next_answer(String("req-8"), String("not json")),
        _accepted(),
    ]
    var t = _transport(answers^, capture)
    assert_equal(serve_router_on_lambda(t, 1), 1)
    var wire = _text(capture[])
    assert_true(
        wire.find(
            String("POST ") + _path("/invocation/req-8/error") + " HTTP/1.1\r\n"
        ).or_else(-1)
        > 0,
        wire,
    )


def main() raises:
    test_healthz_answers_ok()
    test_hello_greets_the_name_in_the_path()
    test_unknown_path_is_404()
    test_wrong_verb_on_a_route_is_405()
    test_flag_in_reads_the_value_after_the_name()
    test_flag_in_is_empty_when_absent_or_last()
    test_place_of_each_place()
    test_place_of_markers_win_over_the_flag()
    test_every_place_serves_lambda_at_the_marker_address()
    test_every_place_serves_cloud_run_on_the_port_flag()
    test_every_place_serves_an_owned_host_with_host_owned()
    test_every_place_serves_a_shared_host_otherwise()
    test_one_place_port_from_the_command_line()
    test_next_invocation_returns_the_id_and_the_event()
    test_next_invocation_without_a_request_id_raises()
    test_next_invocation_not_200_raises()
    test_respond_ok_posts_the_payload()
    test_respond_ok_not_202_raises()
    test_report_error_posts_the_error_document()
    test_report_init_error_posts_to_init_error()
    test_error_json_escapes_the_message()
    test_lambda_arm_answers_an_event_through_the_router()
    test_lambda_arm_reports_an_event_it_cannot_read()
    print("PASS test_runs_on_cost")
