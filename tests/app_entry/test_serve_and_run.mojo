# =============================================================================
# tests/app_entry/test_serve_and_run.mojo — the public serve and run of a
# program built for each place, in a real process.
# =============================================================================
# tests/app_entry/BUCK builds this file once per value of the build setting.
# Each build starts itself again (its own `argv()[0]`) through `supervisor` as
# the program: `--app-entry-child serve [--port 0]` calls `serve(_Echo())`,
# `--app-entry-child run` calls `run(_Shows())`, the calls a program's `main`
# makes. The child inherits this process's environment (the loader's library
# path among it) with all three place markers written over it, "" for a marker
# a case leaves unset, so nothing inherited decides a case.
#
#   * test_serve_refuses_in_another_place_with_status_2: the whole message on
#     standard error, nothing on standard output, exit status 2
#   * test_run_refuses_in_another_place_with_status_2: the same for run
#   * test_run_hands_the_program_the_built_runtime: the program prints the
#     model and worker count of the runtime it was handed; status 0
#   * test_serve_answers_a_request_on_the_built_runtime: the start line names
#     the setting, the runtime and the entry; then a request reaches `_Echo`,
#     which answers with the runtime model it was dispatched with:
#       - a machine (either host): an HTTP request to the listener the child
#         announces (`LISTENING port=N`, `--port 0` so the kernel picks N);
#       - Cloud Run: the same through GcpServerlessEntry
#         (`SERVERLESS_LISTENING port=N`), with K_SERVICE set;
#       - Lambda: this test is the Runtime API, a loopback listener on port 0
#         whose address is the child's AWS_LAMBDA_RUNTIME_API. It answers the
#         child's poll with one API Gateway v2 event whose authorizer names a
#         subject, reads the response the child posts for that invocation
#         (`_Echo` echoes the subject from the `x-app-authz-` header the
#         entry forwards), and closes the next poll unanswered, which ends
#         serve with an error.
#
# Nothing here reads a clock; the only ports are ones the kernel picks.
# =============================================================================

from std.sys import argv, num_physical_cores
from std.testing import TestSuite, assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.runtime.tcp_stream import TcpListener, TcpStream
from http_core.codec.types import HttpRequest, HttpResponse
from http_server.dispatch import RequestDispatcher
from json import parse_json_value
from supervisor import ChildSpec, Supervisor

from app_entry import Program, built_choice, run, serve

comptime _CHILD = "--app-entry-child"
"""The marker that makes this binary run as the program."""

comptime _API = "/2018-06-01/runtime"

comptime _NOT_IN_LAMBDA = 'this program was built for AWS Lambda (runs-on = "aws-lambda"), and AWS_LAMBDA_RUNTIME_API is not set: it is not running in Lambda. Build it for this place with mopm build --runs-on <place>.\n'
comptime _NOT_IN_CLOUD_RUN = 'this program was built for Cloud Run (runs-on = "cloud-run"), and K_SERVICE is not set: it is not running as a Cloud Run service. Build it for this place with mopm build --runs-on <place>.\n'
comptime _MACHINE_IN_CLOUD_RUN = 'this program was built for a machine (runs-on = "machine"), and K_SERVICE is set: it is running as a Cloud Run service. Build it with mopm build --runs-on cloud-run.\n'


# =============================================================================
# §1 — the program.
# =============================================================================


struct _Echo(RequestDispatcher, Movable, Deinitable):
    """Answers 200 with the path, the query, the authorizer's subject (empty
    when the request has none) and the model of the runtime it is dispatched
    with."""

    def __init__(out self):
        pass

    def dispatch[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        _ = reactor
        var text = (
            String("served ")
            + req.path
            + String("?")
            + req.query_string
            + String(" as ")
            + req.headers.get(String("x-app-authz-subjectid"), String(""))
            + String(" on model=")
            + String(Int(RT.RUNTIME_MODEL))
        )
        return HttpResponse.ok(text)


struct _Shows(Program):
    """Prints the model and the worker count of the runtime it is handed."""

    def __init__(out self):
        pass

    def run[RT: Runtime](self, mut rt: RT) raises:
        print(
            String("ran on model=")
            + String(Int(RT.RUNTIME_MODEL))
            + String(" workers=")
            + String(rt.worker_count())
        )


def _program(args: List[String]) raises:
    """The child: `args[0]` is serve or run; `serve` reads the rest of the
    command line (`--port`) itself."""
    if args[0] == "serve":
        serve(_Echo())
    else:
        run(_Shows())


# =============================================================================
# §2 — what this build is, and its environments.
# =============================================================================


def _runs_on() raises -> String:
    return built_choice().runs_on


def _right_place(lambda_api: String) raises -> List[String]:
    """The three markers of the place this build is for."""
    var runs_on = _runs_on()
    if runs_on == "aws-lambda":
        return _markers(lambda_api, "", "")
    if runs_on == "cloud-run":
        return _markers("", "svc", "")
    return _markers("", "", "")


def _wrong_place() raises -> List[String]:
    """Markers of another place: none for Lambda and Cloud Run, a Cloud Run
    service for a machine."""
    if _runs_on() == "machine":
        return _markers("", "svc", "")
    return _markers("", "", "")


def _refusal() raises -> String:
    var runs_on = _runs_on()
    if runs_on == "aws-lambda":
        return String(_NOT_IN_LAMBDA)
    if runs_on == "cloud-run":
        return String(_NOT_IN_CLOUD_RUN)
    return String(_MACHINE_IN_CLOUD_RUN)


def _expected_model() raises -> String:
    """The RUNTIME_MODEL and worker count each setting's runtime has
    (async_rt's runtime_trait): written here, not read from app_entry."""
    var choice = built_choice()
    if choice.runs_on == "aws-lambda":
        return String("model=4 workers=1")
    if choice.runs_on == "cloud-run":
        return String("model=3 workers=1")
    if choice.host == "owned":
        return String("model=0 workers=") + String(num_physical_cores())
    return String("model=2 workers=1")


def _start_line() raises -> String:
    var choice = built_choice()
    if choice.runs_on == "aws-lambda":
        return String("app_entry: runs-on=aws-lambda runtime=AwsLambdaRuntime entry=AwsServerlessEntry")
    if choice.runs_on == "cloud-run":
        return String("app_entry: runs-on=cloud-run runtime=GcpCloudRunRuntime entry=GcpServerlessEntry")
    if choice.host == "owned":
        return String("app_entry: runs-on=machine host=owned runtime=PerCoreAsyncRuntime entry=HttpServer")
    return String("app_entry: runs-on=machine host=shared runtime=BlockingRuntime entry=HttpServer")


def _markers(lambda_api: String, k_service: String, job: String) -> List[String]:
    return [
        String("AWS_LAMBDA_RUNTIME_API=") + lambda_api,
        String("K_SERVICE=") + k_service,
        String("CLOUD_RUN_JOB=") + job,
    ]


# =============================================================================
# §3 — the child process.
# =============================================================================


def _spawn(
    mut sup: Supervisor, what: String, var markers: List[String], port_0: Bool
) raises:
    var spec = ChildSpec(String(argv()[0]))
    spec.with_arg(String(_CHILD))
    spec.with_arg(what)
    if port_0:
        spec.with_arg(String("--port"))
        spec.with_arg(String("0"))
    spec.set_env_over_inherited(markers)
    assert_true(sup.spawn(spec) > 0, "the child did not start")


@fieldwise_init
struct _Ended(Movable):
    var stdout: String
    var stderr: String
    var exit_code: Int
    var signal: Int


def _run_to_end(what: String, var markers: List[String]) raises -> _Ended:
    var sup = Supervisor()
    _spawn(sup, what, markers^, False)
    var out = sup.drain_pipe(sup.stdout_fd())
    var err = sup.drain_pipe(sup.stderr_fd())
    var info = sup.wait_exit()
    sup.close()
    return _Ended(out^, err^, Int(info.exit_code), Int(info.signal))


def _read_lines(mut sup: Supervisor, var seen: String, count: Int) raises -> String:
    """Read the child's standard output until it holds `count` whole lines;
    fail when it ends first."""
    while seen.count("\n") < count:
        var chunk = sup.read_blocking(sup.stdout_fd())
        if chunk.eof or chunk.error:
            raise Error(String("the child's output ended after: ") + seen)
        seen += chunk.text
    return seen^


def _line(text: String, i: Int) -> String:
    return String(text.split("\n")[i])


def _announced_port(line: String, token: String) raises -> UInt16:
    """The port of an announce line `<token>port=N bind=...`."""
    assert_true(line.startswith(token + "port="), line)
    var start = token.byte_length() + 5
    var end = line.find(" ", start).or_else(-1)
    return UInt16(atol(String(line[byte=start:end])))


# =============================================================================
# §4 — HTTP over loopback.
# =============================================================================


def _new_runtime() raises -> BlockingRuntime[NoopSink]:
    return BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))


def _complete(raw: List[UInt8]) raises -> Bool:
    """True once `raw` holds a whole head and the body its Content-Length
    names (a head without one is whole)."""
    var text = String(from_utf8=Span(raw))
    var end = text.find("\r\n\r\n").or_else(-1)
    if end < 0:
        return False
    var lower = text.lower()
    var at = lower.find("content-length: ").or_else(-1)
    if at < 0 or at > end:
        return True
    var line_end = text.find("\r\n", at).or_else(-1)
    var length = atol(String(text[byte = at + 16 : line_end]))
    return text.byte_length() >= end + 4 + length


def _read_message(mut conn: TcpStream, mut reactor: Reactor[NoopSink]) raises -> String:
    var raw = List[UInt8]()
    var chunk = List[UInt8](length=65536, fill=UInt8(0))
    while not _complete(raw):
        var n = Int(conn.read[NoopSink](reactor, Span(chunk)))
        if n == 0:
            break
        raw.extend(Span(chunk)[0:n])
    return String(from_utf8=Span(raw))


def _write_all(mut conn: TcpStream, mut reactor: Reactor[NoopSink], text: String) raises:
    var bytes = List[UInt8]()
    bytes.extend(Span(text.as_bytes()))
    var off = 0
    while off < len(bytes):
        off += Int(conn.write[NoopSink](reactor, Span(bytes)[off : len(bytes)]))


def _body_of(message: String) -> String:
    var at = message.find("\r\n\r\n").or_else(-1)
    return String(message[byte = at + 4 : message.byte_length()])


def _get(port: UInt16, target: String) raises -> String:
    """One GET of `target` on 127.0.0.1:`port`; the whole response."""
    var rt = _new_runtime()
    ref reactor = rt.reactor()
    var conn = TcpStream.connect_loopback[NoopSink](reactor, port)
    _write_all(
        conn,
        reactor,
        String("GET ")
        + target
        + String(" HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n"),
    )
    return _read_message(conn, reactor)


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


def _event() -> String:
    """An API Gateway v2 event whose Lambda authorizer names a subject, and
    whose client forges the authorizer's header (the entry drops it)."""
    return String(
        '{"version": "2.0", "rawPath": "/api/items", "rawQueryString": "tag=a",'
        '"headers": {"x-app-authz-subjectid": "subject-forged"},'
        '"requestContext": {"http": {"method": "GET"},'
        '"authorizer": {"lambda": {"subjectId": "subject-real"}}},'
        '"isBase64Encoded": false}'
    )


# =============================================================================
# §5 — the tests.
# =============================================================================


def _assert_refused(r: _Ended) raises:
    assert_equal(r.stdout, "")
    assert_equal(r.stderr, _refusal())
    assert_equal(r.exit_code, 2)
    assert_equal(r.signal, -1)


def test_serve_refuses_in_another_place_with_status_2() raises:
    _assert_refused(_run_to_end("serve", _wrong_place()))


def test_run_refuses_in_another_place_with_status_2() raises:
    _assert_refused(_run_to_end("run", _wrong_place()))


def test_run_hands_the_program_the_built_runtime() raises:
    var r = _run_to_end("run", _right_place("127.0.0.1:1"))
    assert_equal(r.stdout, String("ran on ") + _expected_model() + "\n")
    assert_equal(r.stderr, "")
    assert_equal(r.exit_code, 0)


def _stop(mut sup: Supervisor):
    """Kill the child unless it has ended, reap it, close its pipes: every
    serve case ends here, passed or failed, so no child outlives its test."""
    if not sup.try_wait().collected:
        _ = sup.signal(Int32(9))
    _ = sup.wait_exit()
    sup.close()


def _accept_while_alive(
    mut api: TcpListener, mut sup: Supervisor, what: String
) raises -> TcpStream:
    """The child's next connection to the Runtime API. Raises, with what the
    child wrote to standard error, when the child ends first, so a child that
    stops early fails the test by name instead of leaving it waiting."""
    while True:
        var r = api.try_accept()
        if r.is_ready():
            return TcpStream(Int32(Int(r.value())))
        if r.is_error():
            raise Error("accept failed waiting for " + what)
        if sup.try_wait().collected:
            raise Error(
                "the child ended before "
                + what
                + ": "
                + sup.drain_pipe(sup.stderr_fd())
            )


def _serve_a_listener(token: String) raises:
    """A machine or Cloud Run: the start line, the announce line, then one
    request answered on the built runtime."""
    var sup = Supervisor()
    _spawn(sup, "serve", _right_place(""), True)
    var response = String("")
    try:
        var out = _read_lines(sup, String(""), 2)
        assert_equal(_line(out, 0), _start_line())
        var port = _announced_port(_line(out, 1), token)
        response = _get(port, String("/api/items?tag=a"))
    except e:
        _stop(sup)
        raise e^
    _stop(sup)
    assert_true(response.startswith("HTTP/1.1 200"), response)
    var model = _expected_model()
    assert_equal(
        _body_of(response),
        String("served /api/items?tag=a as  on ")
        + String(model[byte = 0 : model.find(" ").or_else(-1)]),
    )


def _serve_lambda() raises:
    """Lambda: this test is the Runtime API the child polls."""
    var api = TcpListener.bind_loopback(port=UInt16(0), backlog=Int32(8))
    var port = api.local_port()
    var sup = Supervisor()
    _spawn(sup, "serve", _right_place(String("127.0.0.1:") + String(Int(port))), False)
    var start = String("")
    var first = String("")
    var posted = String("")
    try:
        start = _read_lines(sup, String(""), 1)
        var rt = _new_runtime()
        ref reactor = rt.reactor()

        var poll = _accept_while_alive(api, sup, "its first poll")
        first = _read_message(poll, reactor)
        _write_all(
            poll,
            reactor,
            _answer(
                String("200 OK"),
                String("Lambda-Runtime-Aws-Request-Id: rid-1\r\nContent-Type: application/json\r\n"),
                _event(),
            ),
        )
        _ = poll^

        var post = _accept_while_alive(api, sup, "its response")
        posted = _read_message(post, reactor)
        _write_all(
            post,
            reactor,
            _answer(String("202 Accepted"), String("Content-Type: application/json\r\n"), String('{"status":"OK"}')),
        )
        _ = post^

        # The next poll is closed unanswered: serve ends with an error.
        var last = _accept_while_alive(api, sup, "its second poll")
        _ = _read_message(last, reactor)
        _ = last^
    except e:
        _stop(sup)
        raise e^
    var info = sup.wait_exit()
    _stop(sup)

    assert_equal(_line(start, 0), _start_line())
    assert_true(
        first.startswith(String("GET ") + _API + "/invocation/next HTTP/1.1\r\n"),
        first,
    )
    assert_true(
        posted.startswith(String("POST ") + _API + "/invocation/rid-1/response HTTP/1.1\r\n"),
        posted,
    )
    var response = parse_json_value(_body_of(posted))
    assert_equal(response.get(String("statusCode")).text, "200")
    assert_equal(
        response.get(String("body")).as_string(),
        "served /api/items?tag=a as subject-real on model=4",
    )
    assert_true(Int(info.exit_code) != 0, "serve ended without an error")


def test_serve_answers_a_request_on_the_built_runtime() raises:
    var runs_on = _runs_on()
    if runs_on == "aws-lambda":
        _serve_lambda()
    elif runs_on == "cloud-run":
        _serve_a_listener(String("SERVERLESS_LISTENING "))
    else:
        _serve_a_listener(String("LISTENING "))


def main() raises:
    var args = argv()
    if len(args) > 2 and String(args[1]) == _CHILD:
        var rest = List[String]()
        for i in range(2, len(args)):
            rest.append(String(args[i]))
        _program(rest)
        return
    var suite = TestSuite()
    suite.test[test_serve_refuses_in_another_place_with_status_2]()
    suite.test[test_run_refuses_in_another_place_with_status_2]()
    suite.test[test_run_hands_the_program_the_built_runtime]()
    suite.test[test_serve_answers_a_request_on_the_built_runtime]()
    suite^.run()
