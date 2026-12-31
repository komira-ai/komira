# =============================================================================
# tests/test_aws_serverless_entry.mojo — AwsServerlessEntry and the Lambda
#   Runtime API client against a fake Runtime API on loopback.
# =============================================================================
# The fake is a listener on 127.0.0.1, port 0 (the kernel picks it), served on
# thread 0 of a two-thread `fork_join`; the entry or the client runs on thread
# 1. The fake answers each connection with the next scripted answer, verbatim,
# and records the request it read; an empty answer closes the connection
# without answering. When thread 1 is done it sends `BYE`, the fake closes that
# connection and returns, and `fork_join` joins both: a client that stops early
# cannot leave the fake waiting.
#
# Nothing here reads the environment or a clock, and no port is fixed.
# =============================================================================

from std.memory import Pointer
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.runtime.tcp_stream import TcpListener, TcpStream
from fork_join import ForkJoinBody, fork_join
from http_core.codec.types import HttpRequest, HttpResponse
from http_server.dispatch import RequestDispatcher
from json import parse_json_value

from aws_lambda_http import (
    AuthorizerHeaderPrefix,
    AwsServerlessEntry,
    LambdaRuntimeApiAddress,
    LambdaRuntimeApiClient,
)


comptime _API = "/2018-06-01/runtime"

# What thread 1 does against the fake.
comptime _MODE_SERVE = 0
comptime _MODE_NEXT = 1
comptime _MODE_RESPOND = 2
comptime _MODE_REPORT_ERROR = 3
comptime _MODE_REPORT_INIT_ERROR = 4


# =============================================================================
# §1 — the fake Runtime API.
# =============================================================================


struct _Log(Movable):
    """What one run saw. Thread 0 appends to `requests`; thread 1 writes
    `outcome`. Read only after `fork_join` has joined both."""

    var requests: List[String]
    var outcome: String

    def __init__(out self):
        self.requests = List[String]()
        self.outcome = String("")


def _new_reactor_runtime() raises -> BlockingRuntime[NoopSink]:
    return BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))


def _request_complete(raw: List[UInt8]) raises -> Bool:
    """True once `raw` holds a whole request head and the body its
    Content-Length names."""
    var text = String(from_utf8=Span(raw))
    if text == "BYE":
        return True
    var end = text.find("\r\n\r\n").or_else(-1)
    if end < 0:
        return False
    var at = text.find("Content-Length: ").or_else(-1)
    if at < 0 or at > end:
        return True
    var line_end = text.find("\r\n", at).or_else(-1)
    var length = atol(String(text[byte = at + 16 : line_end]))
    return text.byte_length() >= end + 4 + length


def _read_request(
    mut conn: TcpStream, mut reactor: Reactor[NoopSink]
) raises -> String:
    var raw = List[UInt8]()
    var chunk = List[UInt8](length=65536, fill=UInt8(0))
    while not _request_complete(raw):
        var n = Int(conn.read[NoopSink](reactor, Span(chunk)))
        if n == 0:
            break
        raw.extend(Span(chunk)[0:n])
    return String(from_utf8=Span(raw))


def _write_all(
    mut conn: TcpStream, mut reactor: Reactor[NoopSink], text: String
) raises:
    var bytes = List[UInt8]()
    bytes.extend(Span(text.as_bytes()))
    var off = 0
    while off < len(bytes):
        off += Int(
            conn.write[NoopSink](reactor, Span(bytes)[off : len(bytes)])
        )


struct _Scenario[o: MutOrigin](ForkJoinBody):
    """Thread 0 serves the fake; thread 1 runs `mode` against it."""

    var mode: Int
    var port: UInt16
    var listen_fd: Int32
    var answers: List[String]
    var payload: String
    var log: Pointer[_Log, Self.o]

    def __init__(
        out self,
        mode: Int,
        port: UInt16,
        listen_fd: Int32,
        var answers: List[String],
        var payload: String,
        log: Pointer[_Log, Self.o],
    ):
        self.mode = mode
        self.port = port
        self.listen_fd = listen_fd
        self.answers = answers^
        self.payload = payload^
        self.log = log

    def run(self, tid: Int) raises:
        if tid == 0:
            self._serve_fake()
        else:
            self._run_client_side()

    def _serve_fake(self) raises:
        var rt = _new_reactor_runtime()
        ref reactor = rt.reactor()
        var listener = TcpListener.from_listening_fd(
            self.listen_fd, owns_fd=False
        )
        var served = 0
        while True:
            var conn = listener.accept[NoopSink](reactor)
            var request = _read_request(conn, reactor)
            if request == "BYE":
                return
            self.log[].requests.append(request^)
            if served < len(self.answers):
                _write_all(conn, reactor, self.answers[served])
            served += 1

    def _run_client_side(self) raises:
        var address = String("127.0.0.1:") + String(Int(self.port))
        try:
            self.log[].outcome = self._act(address)
        except e:
            self.log[].outcome = String(e)
        # Wake the fake: it reads `BYE`, closes, and returns.
        var rt = _new_reactor_runtime()
        ref reactor = rt.reactor()
        var bye = TcpStream.connect_loopback[NoopSink](reactor, self.port)
        _write_all(bye, reactor, String("BYE"))
        var sink = List[UInt8](length=16, fill=UInt8(0))
        while Int(bye.read[NoopSink](reactor, Span(sink))) > 0:
            pass

    def _act(self, address: String) raises -> String:
        if self.mode == _MODE_SERVE:
            AwsServerlessEntry(
                LambdaRuntimeApiAddress(address), _prefix()
            ).serve(_EchoDispatcher())
            return String("serve returned")
        var client = LambdaRuntimeApiClient(LambdaRuntimeApiAddress(address))
        if self.mode == _MODE_NEXT:
            var inv = client.next_invocation()
            return String("id=") + inv.request_id + String(" event=") + inv.event
        if self.mode == _MODE_RESPOND:
            client.respond_ok(String("rid-7"), self.payload)
        elif self.mode == _MODE_REPORT_ERROR:
            client.report_error(String("rid-7"), self.payload)
        else:
            client.report_init_error(self.payload)
        return String("posted")


def _run(
    mode: Int, var answers: List[String], payload: String = String("")
) raises -> _Log:
    """Serve `answers` on a fresh loopback listener while thread 1 runs
    `mode`; return what both sides saw. `_Log.requests` ends with the port
    the run used, so a test can build the exact text it expects."""
    var listener = TcpListener.bind_loopback(port=UInt16(0), backlog=Int32(8))
    var port = listener.local_port()
    var log = _Log()
    var body = _Scenario(
        mode, port, listener.fd(), answers^, payload.copy(), Pointer(to=log)
    )
    fork_join(body, 2)
    _ = body^
    _ = listener^
    log.requests.append(String(Int(port)))
    return log^


def _port_of(log: _Log) -> String:
    return log.requests[len(log.requests) - 1].copy()


def _closed_port() raises -> UInt16:
    """A loopback port nothing listens on: the kernel picks it for a listener
    that is then closed."""
    var listener = TcpListener.bind_loopback(port=UInt16(0), backlog=Int32(1))
    var port = listener.local_port()
    _ = listener^
    return port


# =============================================================================
# §2 — answers, events, and the dispatcher the entry serves.
# =============================================================================


def _answer(status: String, headers: String, body: String) -> String:
    return (
        String("HTTP/1.1 ")
        + status
        + String("\r\n")
        + headers
        + String("Content-Length: ")
        + String(body.byte_length())
        + String("\r\n\r\n")
        + body
    )


def _next_answer(request_id: String, event: String) -> String:
    return _answer(
        String("200 OK"),
        String("Lambda-Runtime-Aws-Request-Id: ")
        + request_id
        + String("\r\nContent-Type: application/json\r\n"),
        event,
    )


def _accepted() -> String:
    return _answer(
        String("202 Accepted"),
        String("Content-Type: application/json\r\n"),
        String('{"status":"OK"}'),
    )


def _one(a: String) -> List[String]:
    var out = List[String]()
    out.append(a.copy())
    return out^


def _event() -> String:
    return String(
        '{"version": "2.0", "rawPath": "/api/v1/items",'
        '"rawQueryString": "tag=a",'
        '"headers": {"x-example-authz-subjectid": "subject-forged"},'
        '"requestContext": {"http": {"method": "GET"},'
        '"authorizer": {"lambda": {"subjectId": "subject-real"}}},'
        '"isBase64Encoded": false}'
    )


def _prefix() raises -> AuthorizerHeaderPrefix:
    return AuthorizerHeaderPrefix(String("x-example-authz-"))


struct _EchoDispatcher(RequestDispatcher, Movable, Deinitable):
    """Answers 200 with the path, the query and the authorizer's subject, so
    the posted response shows what reached the dispatcher."""

    var _unused: UInt8

    def __init__(out self):
        self._unused = UInt8(0)

    def dispatch[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        var r = HttpResponse(status=Int32(200))
        r.headers[String("content-type")] = String("text/plain")
        var text = (
            String("served ")
            + req.path
            + String("?")
            + req.query_string
            + String(" as ")
            + req.headers[String("x-example-authz-subjectid")]
        )
        r.body.extend(Span(text.as_bytes()))
        return r^


def _body_of(request: String) -> String:
    var at = request.find("\r\n\r\n").or_else(-1)
    return String(request[byte = at + 4 : request.byte_length()])


def _next_request(port: String) -> String:
    return (
        String("GET ")
        + _API
        + String("/invocation/next HTTP/1.1\r\nHost: 127.0.0.1:")
        + port
        + String("\r\nConnection: close\r\n\r\n")
    )


def _where(method: String, port: String, path: String) -> String:
    return (
        String("lambda runtime api ")
        + method
        + String(" http://127.0.0.1:")
        + port
        + _API
        + path
    )


# =============================================================================
# §3 — the entry.
# =============================================================================


def test_the_entry_serves_one_event_and_posts_its_response() raises:
    """One event in, one response out: the entry polls, converts the event
    under its authorizer prefix, dispatches it, posts the dispatcher's answer
    for that invocation, and polls again. The fake fails the second poll, which
    ends `serve` with that error."""
    var answers = List[String]()
    answers.append(_next_answer(String("rid-1"), _event()))
    answers.append(_accepted())
    answers.append(_answer(String("500 Internal Server Error"), String(""), String("down")))
    var log = _run(_MODE_SERVE, answers^)
    var port = _port_of(log)

    assert_equal(len(log.requests), 4)  # three requests, then the port
    assert_equal(log.requests[0], _next_request(port))
    assert_true(
        log.requests[1].startswith(
            String("POST ") + _API + String("/invocation/rid-1/response HTTP/1.1\r\n")
        )
    )
    var posted = parse_json_value(_body_of(log.requests[1]))
    assert_equal(posted.get(String("statusCode")).text, "200")
    assert_equal(
        posted.get(String("body")).as_string(),
        "served /api/v1/items?tag=a as subject-real",
    )
    assert_equal(log.requests[2], _next_request(port))
    assert_equal(
        log.outcome,
        _where(String("GET"), port, String("/invocation/next"))
        + String(" answered 500: down"),
    )


def test_a_failed_poll_ends_the_loop_with_an_error() raises:
    """The first poll is answered 500: `serve` raises naming the request and
    the answer, and polls nothing more and posts nothing."""
    var log = _run(
        _MODE_SERVE,
        _one(_answer(String("500 Internal Server Error"), String(""), String('{"errorType":"x"}'))),
    )
    var port = _port_of(log)
    assert_equal(len(log.requests), 2)
    assert_equal(log.requests[0], _next_request(port))
    assert_equal(
        log.outcome,
        _where(String("GET"), port, String("/invocation/next"))
        + String(' answered 500: {"errorType":"x"}'),
    )


def test_a_poll_the_api_closes_unanswered_ends_the_loop_with_an_error() raises:
    """The fake reads the poll and closes the connection without a byte."""
    var log = _run(_MODE_SERVE, _one(String("")))
    var port = _port_of(log)
    assert_equal(len(log.requests), 2)
    assert_equal(
        log.outcome,
        _where(String("GET"), port, String("/invocation/next"))
        + String(": no complete HTTP response before the connection closed (0 bytes)"),
    )


def test_a_runtime_api_nobody_listens_on_ends_the_loop_with_an_error() raises:
    var port = String(Int(_closed_port()))
    var message = String("")
    try:
        AwsServerlessEntry(
            LambdaRuntimeApiAddress(String("127.0.0.1:") + port), _prefix()
        ).serve(_EchoDispatcher())
    except e:
        message = String(e)
    assert_true(
        message.startswith(
            _where(String("GET"), port, String("/invocation/next")) + String(": ")
        ),
        message,
    )


# =============================================================================
# §4 — the client: the poll's framing.
# =============================================================================


def test_next_returns_the_request_id_and_the_event() raises:
    var log = _run(_MODE_NEXT, _one(_next_answer(String("rid-1"), _event())))
    assert_equal(log.outcome, String("id=rid-1 event=") + _event())


def test_next_reads_an_event_larger_than_one_read() raises:
    var big = String('{"pad": "')
    for _ in range(200_000):
        big += "x"
    big += '"}'
    var log = _run(_MODE_NEXT, _one(_next_answer(String("rid-2"), big)))
    assert_equal(log.outcome, String("id=rid-2 event=") + big)


def test_next_reads_a_chunked_event() raises:
    """Two chunks, the first with a chunk extension, then the last chunk and a
    trailer."""
    var answer = String(
        "HTTP/1.1 200 OK\r\nLambda-Runtime-Aws-Request-Id: rid-3\r\n"
        "Transfer-Encoding: chunked\r\n\r\n"
        "5;ext=1\r\n{\"a\":\r\nb\r\n \"chunked\"}\r\n0\r\nX-Trailer: t\r\n\r\n"
    )
    var log = _run(_MODE_NEXT, _one(answer))
    assert_equal(log.outcome, 'id=rid-3 event={"a": "chunked"}')


def test_next_reads_a_chunk_size_written_in_upper_case_hex() raises:
    var answer = String(
        "HTTP/1.1 200 OK\r\nLambda-Runtime-Aws-Request-Id: rid-8\r\n"
        "Transfer-Encoding: chunked\r\n\r\n"
        "B\r\n{\"c\": \"up\"}\r\n0\r\n\r\n"
    )
    var log = _run(_MODE_NEXT, _one(answer))
    assert_equal(log.outcome, 'id=rid-8 event={"c": "up"}')


def test_next_reads_an_event_delimited_by_the_close() raises:
    """No Content-Length and no chunking: the body runs to the close."""
    var answer = String(
        "HTTP/1.1 200 OK\r\nLambda-Runtime-Aws-Request-Id: rid-4\r\n\r\n{\"b\": 1}"
    )
    var log = _run(_MODE_NEXT, _one(answer))
    assert_equal(log.outcome, 'id=rid-4 event={"b": 1}')


def _next_failure(answer: String, detail: String) raises:
    var log = _run(_MODE_NEXT, _one(answer))
    assert_equal(
        log.outcome,
        _where(String("GET"), _port_of(log), String("/invocation/next"))
        + String(": ")
        + detail,
    )


def test_next_refuses_a_body_shorter_than_its_content_length() raises:
    _next_failure(
        String(
            "HTTP/1.1 200 OK\r\nLambda-Runtime-Aws-Request-Id: rid-5\r\n"
            "Content-Length: 100\r\n\r\n{\"short\""
        ),
        String(
            "the body is cut short: Content-Length 100, 8 bytes before the"
            " connection closed"
        ),
    )


def test_next_refuses_a_chunk_size_that_is_not_hex() raises:
    _next_failure(
        String(
            "HTTP/1.1 200 OK\r\nLambda-Runtime-Aws-Request-Id: rid-6\r\n"
            "Transfer-Encoding: chunked\r\n\r\nzz\r\n{}\r\n0\r\n\r\n"
        ),
        String("a chunked body with a malformed or unterminated chunk-size line"),
    )


def test_next_refuses_a_chunk_size_line_the_close_cuts_off() raises:
    _next_failure(
        String(
            "HTTP/1.1 200 OK\r\nLambda-Runtime-Aws-Request-Id: rid-9\r\n"
            "Transfer-Encoding: chunked\r\n\r\n1f"
        ),
        String("a chunked body with a malformed or unterminated chunk-size line"),
    )


def test_next_refuses_a_chunked_body_cut_short() raises:
    _next_failure(
        String(
            "HTTP/1.1 200 OK\r\nLambda-Runtime-Aws-Request-Id: rid-7\r\n"
            "Transfer-Encoding: chunked\r\n\r\na\r\n{}"
        ),
        String("a chunked body cut short, or a chunk not followed by CRLF"),
    )


def test_next_refuses_an_answer_that_is_not_http() raises:
    _next_failure(
        String("SSH-2.0-not-http\r\n\r\n"),
        String("no complete HTTP response before the connection closed (20 bytes)"),
    )


def test_next_refuses_an_answer_without_a_request_id() raises:
    var log = _run(
        _MODE_NEXT,
        _one(_answer(String("200 OK"), String(""), _event())),
    )
    assert_equal(
        log.outcome,
        'lambda runtime api: the invocation id "" is empty or holds a byte'
        ' other than a letter, a digit, "-" or "_"',
    )


def test_next_refuses_a_request_id_that_would_change_the_path() raises:
    var log = _run(_MODE_NEXT, _one(_next_answer(String("../init"), _event())))
    assert_equal(
        log.outcome,
        'lambda runtime api: the invocation id "../init" is empty or holds a'
        ' byte other than a letter, a digit, "-" or "_"',
    )


# =============================================================================
# §5 — the client: the three posts.
# =============================================================================


def _post(port: String, path: String, extra: String, body: String) -> String:
    return (
        String("POST ")
        + _API
        + path
        + String(" HTTP/1.1\r\nHost: 127.0.0.1:")
        + port
        + String("\r\nConnection: close\r\n")
        + extra
        + String("Content-Type: application/json\r\nContent-Length: ")
        + String(body.byte_length())
        + String("\r\n\r\n")
        + body
    )


def test_respond_ok_posts_the_payload_for_the_invocation() raises:
    var payload = String('{"statusCode": 200, "body": "hi"}')
    var log = _run(_MODE_RESPOND, _one(_accepted()), payload)
    assert_equal(log.outcome, "posted")
    assert_equal(len(log.requests), 2)
    assert_equal(
        log.requests[0],
        _post(_port_of(log), String("/invocation/rid-7/response"), String(""), payload),
    )


def test_respond_ok_posts_a_payload_larger_than_one_write() raises:
    var payload = String('{"pad": "')
    for _ in range(300_000):
        payload += "y"
    payload += '"}'
    var log = _run(_MODE_RESPOND, _one(_accepted()), payload)
    assert_equal(log.outcome, "posted")
    assert_equal(_body_of(log.requests[0]), payload)


def test_report_error_posts_the_message_as_error_json() raises:
    var log = _run(_MODE_REPORT_ERROR, _one(_accepted()), String('bad "event"'))
    assert_equal(log.outcome, "posted")
    assert_equal(
        log.requests[0],
        _post(
            _port_of(log),
            String("/invocation/rid-7/error"),
            String("Lambda-Runtime-Function-Error-Type: Runtime.HandlerError\r\n"),
            String('{"errorMessage":"bad \\"event\\"","errorType":"Runtime.HandlerError"}'),
        ),
    )


def test_report_init_error_posts_to_the_init_error_path() raises:
    var log = _run(_MODE_REPORT_INIT_ERROR, _one(_accepted()), String("no router"))
    assert_equal(log.outcome, "posted")
    assert_equal(
        log.requests[0],
        _post(
            _port_of(log),
            String("/init/error"),
            String("Lambda-Runtime-Function-Error-Type: Runtime.InitError\r\n"),
            String('{"errorMessage":"no router","errorType":"Runtime.InitError"}'),
        ),
    )


def test_a_post_answered_outside_2xx_raises_with_the_answer() raises:
    var log = _run(
        _MODE_RESPOND,
        _one(_answer(String("413 Request Entity Too Large"), String(""), String("too big"))),
        String("{}"),
    )
    assert_equal(
        log.outcome,
        _where(String("POST"), _port_of(log), String("/invocation/rid-7/response"))
        + String(" answered 413: too big"),
    )


def test_a_post_for_an_id_that_is_not_an_id_is_refused_before_dialling() raises:
    var client = LambdaRuntimeApiClient(
        LambdaRuntimeApiAddress(String("127.0.0.1:") + String(Int(_closed_port())))
    )
    var message = String("")
    try:
        client.respond_ok(String("a/b"), String("{}"))
    except e:
        message = String(e)
    assert_equal(
        message,
        'lambda runtime api: the invocation id "a/b" is empty or holds a byte'
        ' other than a letter, a digit, "-" or "_"',
    )


# =============================================================================
# §6 — the address.
# =============================================================================


def test_the_address_is_host_colon_port() raises:
    var a = LambdaRuntimeApiAddress(String("127.0.0.1:9001"))
    assert_equal(a.host, "127.0.0.1")
    assert_equal(Int(a.port), 9001)
    assert_equal(a.authority(), "127.0.0.1:9001")
    var b = LambdaRuntimeApiAddress(String("localhost:65535"))
    assert_equal(b.host, "localhost")
    assert_equal(Int(b.port), 65535)


def test_an_address_that_is_not_host_colon_port_is_refused() raises:
    var bad: List[String] = [
        "",
        "127.0.0.1",
        ":9001",
        "127.0.0.1:",
        "127.0.0.1:0",
        "127.0.0.1:65536",
        "127.0.0.1:123456",
        "127.0.0.1:90a1",
        "127.0.0.1:-1",
    ]
    for i in range(len(bad)):
        var message = String("")
        try:
            _ = LambdaRuntimeApiAddress(bad[i])
        except e:
            message = String(e)
        assert_equal(
            message,
            String('lambda runtime api address "')
            + bad[i]
            + String('" is not host:port with a port from 1 to 65535'),
        )


def main() raises:
    test_the_entry_serves_one_event_and_posts_its_response()
    test_a_failed_poll_ends_the_loop_with_an_error()
    test_a_poll_the_api_closes_unanswered_ends_the_loop_with_an_error()
    test_a_runtime_api_nobody_listens_on_ends_the_loop_with_an_error()
    test_next_returns_the_request_id_and_the_event()
    test_next_reads_an_event_larger_than_one_read()
    test_next_reads_a_chunked_event()
    test_next_reads_a_chunk_size_written_in_upper_case_hex()
    test_next_reads_an_event_delimited_by_the_close()
    test_next_refuses_a_body_shorter_than_its_content_length()
    test_next_refuses_a_chunk_size_that_is_not_hex()
    test_next_refuses_a_chunk_size_line_the_close_cuts_off()
    test_next_refuses_a_chunked_body_cut_short()
    test_next_refuses_an_answer_that_is_not_http()
    test_next_refuses_an_answer_without_a_request_id()
    test_next_refuses_a_request_id_that_would_change_the_path()
    test_respond_ok_posts_the_payload_for_the_invocation()
    test_respond_ok_posts_a_payload_larger_than_one_write()
    test_report_error_posts_the_message_as_error_json()
    test_report_init_error_posts_to_the_init_error_path()
    test_a_post_answered_outside_2xx_raises_with_the_answer()
    test_a_post_for_an_id_that_is_not_an_id_is_refused_before_dialling()
    test_the_address_is_host_colon_port()
    test_an_address_that_is_not_host_colon_port_is_refused()
    print("test_aws_serverless_entry: ALL PASS")
