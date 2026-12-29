# =============================================================================
# gcp_fcm/tests/test_fcm_work_stealing.mojo -- `FcmClient.send_one` called
#   from a task of `WorkStealingRuntime`.
# =============================================================================
#
# docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime": the worker threads of `WorkStealingRuntime` carry the "drives a
# runtime" mark, and a `BlockingRuntime` built on such a thread raises
# `NestedRuntimeError`. A library that starts a private `BlockingRuntime`
# therefore fails by name when a service calls it from a task.
#
# `_FakeFcm` is a http_server `RequestDispatcher` on an ephemeral loopback
# port that records each request's Authorization and body and answers the
# right bearer 200 `{"name": ...}` (anything else 401). The client leg runs
# on its own thread (komira_http_tls_e2e's `serve_while`): it builds a
# `WorkStealingRuntime` of one worker, spawns one `_SendTask`, and joins it.
# The task's one step builds an `FcmClient` over a real `KernelTcpConnector`
# with a static bearer and sends one wake to `tok-ok`. The client takes its
# reactor from the task: http_client drives a per-core `Reactor` (gcp_fcm's
# `send_one` reaches it with `per_core_reactor`), so the task passes one it
# builds in the step and drops before the step returns (a task holds no
# `Reactor` between steps), with `RT = WorkStealingRuntime[_SendTask]`, whose
# `Sink` is that reactor's. Building a `Reactor` starts no runtime; building
# a `BlockingRuntime` there raises.
#
# What the test proves, and the defect it catches:
#   * test_send_one_from_a_work_stealing_task: the task ends DONE with no
#     error message, on a worker thread that carries the mark (so a
#     `BlockingRuntime` started there would have raised), and its outcome is
#     ACCEPTED, HTTP 200, with the fake's message name; the fake received
#     exactly one request, with the bearer and the body
#     `fcm_message_json("tok-ok", wake)`. Catches a client that starts a
#     runtime of its own inside a call (the task would end ERR with
#     `NestedRuntimeError: BlockingRuntime: cannot start a runtime on a
#     thread that drives one`), and one that sends nothing or something else
#     from a task.
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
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
from gcp_core import StaticTokenSource
from http_client.client import HttpClient
from http_core.codec import HttpMethod, HttpRequest, HttpResponse
from http_core.transport.kernel_tcp import KernelTcpConnector
from http_server.dispatch import RequestDispatcher
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig

from komira_http_tls_e2e import ClientLeg, DispatchServeLoop, serve_while

from gcp_fcm import (
    FCM_ACCEPTED,
    FcmClient,
    FcmEndpoint,
    FcmOutcome,
    FcmWake,
    fcm_message_json,
    fcm_outcome_name,
)


comptime _PROJECT = "example-project-123"
comptime _BEARER = "ya29.WORK-STEALING-5c1e"
comptime _NAME = "projects/example-project-123/messages/0:1790000000000000%52ab7d10"
comptime _REQUEST_TIMEOUT_US = 10_000_000

comptime _Client = FcmClient[KernelTcpConnector, StaticTokenSource]


def _wake() -> FcmWake:
    return FcmWake(String("evt-0002"), String("job.done"), String("jobs.example.com"))


# -----------------------------------------------------------------------------
# The fake FCM, stepped on the server's thread.
# -----------------------------------------------------------------------------


def _json_response(status: Int, body: String) -> HttpResponse:
    var resp = HttpResponse(Int32(status))
    resp.headers[String("content-type")] = String("application/json; charset=UTF-8")
    resp.headers[String("content-length")] = String(body.byte_length())
    var bytes = List[UInt8]()
    bytes.extend(Span(body.as_bytes()))
    resp.body = bytes^
    return resp^


struct _FakeFcm(RequestDispatcher):
    var auths: List[String]
    var bodies: List[String]

    def __init__(out self):
        self.auths = List[String]()
        self.bodies = List[String]()

    def dispatch[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        var auth = req.headers.get(String("authorization")).or_else(
            String("<absent>")
        )
        self.auths.append(auth.copy())
        self.bodies.append(String(unsafe_from_utf8=Span(req.body)))
        if auth != String("Bearer ") + _BEARER:
            return _json_response(401, String('{"error":{"code":401}}'))
        return _json_response(200, String('{"name":"') + _NAME + '"}')


# -----------------------------------------------------------------------------
# The task, and the client leg that runs it.
# -----------------------------------------------------------------------------


def _http() raises -> HttpClient[KernelTcpConnector]:
    return HttpClient[KernelTcpConnector].with_request_timeout_us(
        KernelTcpConnector.new(), _REQUEST_TIMEOUT_US
    )


def _host_backend() -> UInt8:
    comptime if CompilationTarget.is_macos():
        return BACKEND_KQUEUE
    else:
        return BACKEND_EPOLL


def _send_from_task(port: UInt16) raises -> FcmOutcome:
    """One wake to `tok-ok` through a client built in the task's step, on a
    reactor the step builds (module header)."""
    var reactor = Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), _host_backend())
    var client = _Client(
        _http(),
        StaticTokenSource(String(_BEARER)),
        String(_PROJECT),
        FcmEndpoint.loopback_plaintext(port),
    )
    return client.send_one[WorkStealingRuntime[_SendTask]](
        reactor, String("tok-ok"), _wake()
    )


struct _Sent(Movable, Deinitable):
    """What the task's step saw: whether its thread carries the "drives a
    runtime" mark, and the send's outcome."""

    var marked: Bool
    var outcome: FcmOutcome

    def __init__(out self, marked: Bool, var outcome: FcmOutcome):
        self.marked = marked
        self.outcome = outcome^


@fieldwise_init
struct _SendTask(StealableTask):
    """Sends one wake in its one step; its only field is the fake's port."""

    comptime Output = _Sent

    var port: UInt16

    def step(mut self, mut io: StepIo) -> TaskStep[_Sent]:
        _ = io
        var marked = thread_drives_runtime()
        try:
            var outcome = _send_from_task(self.port)
            return TaskStep[_Sent].done(_Sent(marked, outcome^))
        except e:
            return TaskStep[_Sent].error(String(e))


struct _TaskLeg(ClientLeg):
    var port: UInt16
    var kind: UInt8
    var message: String
    var marked: Bool
    var outcomes: List[FcmOutcome]

    def __init__(out self, port: UInt16):
        self.port = port
        self.kind = UInt8(255)
        self.message = String("<not run>")
        self.marked = False
        self.outcomes = List[FcmOutcome]()

    def run(mut self) raises:
        var rt = WorkStealingRuntime[_SendTask](
            WorkStealingConfig(
                blocking_queue=1,
                blocking_threads=1,
                max_registrations=4,
                max_tasks=1,
                worker_threads=Optional[Int](1),
            )
        )
        var handle = rt.spawn(_SendTask(port=self.port))
        var ended = handle^.join()
        self.kind = ended.kind()
        self.message = ended.message()
        if ended.kind() == OUTCOME_DONE:
            var sent = ended.take_value()
            self.marked = sent.marked
            self.outcomes.append(sent.outcome.copy())
        _ = rt^


def test_send_one_from_a_work_stealing_task() raises:
    var router = Router()
    router.add(HttpMethod.post(), "/", 0)
    var server = HttpServer(
        config=HttpServerConfig.default_ephemeral(), router=router^
    )
    var port = server.local_port()
    var loop = DispatchServeLoop(server^, _FakeFcm())
    var leg = _TaskLeg(port)
    serve_while(loop, leg)

    assert_equal(leg.message, String(), "the task's error")
    assert_equal(Int(leg.kind), Int(OUTCOME_DONE), "the task's end")
    assert_true(leg.marked, "the step ran on a worker that drives a runtime")
    assert_equal(len(leg.outcomes), 1)
    ref ok = leg.outcomes[0]
    assert_equal(fcm_outcome_name(ok.kind), fcm_outcome_name(FCM_ACCEPTED))
    assert_equal(ok.http_status, 200)
    assert_equal(ok.message_name, _NAME)

    ref fake = loop.dispatcher
    assert_equal(len(fake.bodies), 1, "requests the fake received")
    assert_equal(fake.auths[0], String("Bearer ") + _BEARER)
    assert_equal(fake.bodies[0], fcm_message_json(String("tok-ok"), _wake()))
    print("  test_send_one_from_a_work_stealing_task PASS")


def main() raises:
    test_send_one_from_a_work_stealing_task()
    print("PASS gcp_fcm work-stealing task")
