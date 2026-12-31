# =============================================================================
# webpush/tests/test_webpush_work_stealing.mojo: `WebPushProvider` called
#   from tasks on `WorkStealingRuntime`
# =============================================================================
#
# A library never starts a runtime (docs/design/work_stealing_runtime.md, "A
# library never picks or starts a runtime"): the worker threads of
# `WorkStealingRuntime` carry the "drives a runtime" mark, and a
# `BlockingRuntime` built on one raises `NestedRuntimeError`. Each task here
# builds a provider and sends one wake from its worker, against a fake push
# service on 127.0.0.1 (stepped on the test's thread by komira_http_tls_e2e's
# `serve_while`; the runtime runs on the client leg's thread).
#
# The task passes the provider a reactor it opens for its one step:
# http_client sends on a per-core `Reactor` until it takes the shared reactor
# of `WorkStealingRuntime` (its own step of the design's order of work).
# Opening a `Reactor` is not starting a runtime, so the mark does not refuse
# it; the send still holds the worker for its one request.
#
# The fake answers by the last segment of the path: `ok` 201, `gone` 410.
#
#   test_send_one_from_a_work_stealing_task_finishes_without_nested_runtime_error
#       five tasks on a runtime of two workers, each on a marked worker
#       thread: three sends to `ok` ACCEPTED, one to `gone` DEAD, one to a
#       port nothing listens on TRANSIENT; every task ends DONE (none ends
#       with an error, `NestedRuntimeError` among them), and the fake
#       received exactly the four requests that reached it.
# =============================================================================

from std.testing import assert_equal

from std.sys.info import CompilationTarget

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.nested_runtime import thread_drives_runtime
from async_rt.runtime.runtime_trait import Runtime
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingJoinHandle,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_DONE,
    StealableTask,
    TaskStep,
)
from encoding import base64_url_decode_nopad, base64_url_encode_nopad
from http_client.client import HttpClient
from http_core.codec import HttpRequest, HttpResponse
from http_core.codec.types import HttpMethod
from http_core.transport.kernel_tcp import KernelTcpConnector
from http_server.dispatch import RequestDispatcher
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig
from push_provider import DeviceCredential, DeviceTransport

from komira_http_tls_e2e import ClientLeg, DispatchServeLoop, serve_while

from webpush import (
    VapidClock,
    VapidKey,
    WebPushEndpoints,
    WebPushProvider,
    p256_public_key,
)


comptime _VAPID_KEY = "yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw"
comptime _UA_PRIVATE = "q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94"
comptime _AUTH = "BTBZMqHH6r4Tts7J_aSIgg"
comptime _SUB = "mailto:push-ops@example.com"
comptime _NOW = 1_790_000_000
comptime _ID = "notif-42"
comptime _KIND = "build_failed"
comptime _REQUEST_TIMEOUT_US = 10_000_000

comptime _Provider = WebPushProvider[KernelTcpConnector, _FixedClock]


@fieldwise_init
struct _FixedClock(VapidClock):
    var unix_seconds: Int

    def now_unix_seconds(mut self) -> Int:
        return self.unix_seconds


# -----------------------------------------------------------------------------
# The fake push service, stepped on the test's thread.
# -----------------------------------------------------------------------------


struct _FakePushService(RequestDispatcher):
    var paths: List[String]

    def __init__(out self):
        self.paths = List[String]()

    def dispatch[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest
    ) raises -> HttpResponse:
        var path = String(req.path)
        self.paths.append(path.copy())
        var answer = String(path[byte = path.rfind("/").or_else(-1) + 1 :])
        var resp = HttpResponse(Int32(201) if answer == "ok" else Int32(410))
        resp.headers[String("content-length")] = String("0")
        return resp^


# -----------------------------------------------------------------------------
# The task: build a provider and send one wake, on a worker.
# -----------------------------------------------------------------------------


def _p256dh() raises -> String:
    var private = base64_url_decode_nopad(_UA_PRIVATE)
    var public = p256_public_key(Span[UInt8](private))
    return base64_url_encode_nopad(Span[UInt8](public))


def _credential(port: UInt16, answer: String) raises -> DeviceCredential:
    return DeviceCredential(
        DeviceTransport.webpush(),
        String("http://127.0.0.1:") + String(Int(port)) + "/push/v2/" + answer,
        _p256dh(),
        String(_AUTH),
    )


def _provider() raises -> _Provider:
    return _Provider(
        HttpClient[KernelTcpConnector].with_request_timeout_us(
            KernelTcpConnector.new(), _REQUEST_TIMEOUT_US
        ),
        VapidKey.from_base64url(_VAPID_KEY),
        String(_SUB),
        _FixedClock(_NOW),
        WebPushEndpoints.loopback_plaintext(),
    )


def _reactor() raises -> Reactor[NoopSink]:
    """A per-core reactor for one task's step, on the host's backend."""
    comptime if CompilationTarget.is_macos():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)
    else:
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)


def _send(port: UInt16, answer: String) raises -> String:
    """Build a provider on this thread and send one wake to `answer` at
    `port`, on a reactor opened here: the outcome's name."""
    var provider = _provider()
    var reactor = _reactor()
    return provider.send_one[WorkStealingRuntime[_SendTask]](
        _credential(port, answer), String(_ID), String(_KIND), reactor
    ).name()


struct _SendTask(StealableTask):
    """One send, in one step. It finishes with `marked|<outcome>` (or
    `unmarked|...` on a thread without the mark), or with the error the
    send raised."""

    comptime Output = String

    var port: UInt16
    var answer: String

    def __init__(out self, port: UInt16, answer: String):
        self.port = port
        self.answer = answer.copy()

    def step(mut self, mut io: StepIo) -> TaskStep[String]:
        _ = io
        var mark = String("marked") if thread_drives_runtime() else String(
            "unmarked"
        )
        try:
            return TaskStep[String].done(
                mark + "|" + _send(self.port, self.answer)
            )
        except e:
            return TaskStep[String].error(String(e))


def _joined(var handle: WorkStealingJoinHandle[_SendTask]) -> String:
    """The task's value when it ended DONE, else `ERR: <its message>`."""
    var outcome = handle^.join()
    if outcome.kind() != OUTCOME_DONE:
        return String("ERR: ") + outcome.message()
    return outcome.take_value()


# -----------------------------------------------------------------------------
# The client leg: the runtime, its tasks and their joins.
# -----------------------------------------------------------------------------


struct _WorkStealingLeg(ClientLeg):
    var port: UInt16
    var closed_port: UInt16
    var results: List[String]

    def __init__(out self, port: UInt16, closed_port: UInt16):
        self.port = port
        self.closed_port = closed_port
        self.results = List[String]()

    def run(mut self) raises:
        var rt = WorkStealingRuntime[_SendTask](
            WorkStealingConfig(
                blocking_queue=1,
                blocking_threads=1,
                max_registrations=4,
                max_tasks=8,
                worker_threads=Optional[Int](2),
            )
        )
        var h0 = rt.spawn(_SendTask(self.port, String("ok")))
        var h1 = rt.spawn(_SendTask(self.port, String("ok")))
        var h2 = rt.spawn(_SendTask(self.port, String("gone")))
        var h3 = rt.spawn(_SendTask(self.closed_port, String("ok")))
        var h4 = rt.spawn(_SendTask(self.port, String("ok")))
        self.results.append(_joined(h0^))
        self.results.append(_joined(h1^))
        self.results.append(_joined(h2^))
        self.results.append(_joined(h3^))
        self.results.append(_joined(h4^))
        _ = rt^


def _closed_port() raises -> UInt16:
    """A loopback port that was just bound and released."""
    var router = Router()
    router.add(HttpMethod.post(), "/", 0)
    var s = HttpServer(config=HttpServerConfig.default_ephemeral(), router=router^)
    var port = s.local_port()
    _ = s^
    return port


def test_send_one_from_a_work_stealing_task_finishes_without_nested_runtime_error() raises:
    var closed_port = _closed_port()
    var router = Router()
    router.add(HttpMethod.post(), "/", 0)
    var server = HttpServer(
        config=HttpServerConfig.default_ephemeral(), router=router^
    )
    var port = server.local_port()
    var loop = DispatchServeLoop(server^, _FakePushService())
    var leg = _WorkStealingLeg(port, closed_port)
    serve_while(loop, leg)

    assert_equal(len(leg.results), 5)
    assert_equal(leg.results[0], "marked|accepted", "task 0, ok")
    assert_equal(leg.results[1], "marked|accepted", "task 1, ok")
    assert_equal(leg.results[2], "marked|dead", "task 2, gone")
    assert_equal(leg.results[3], "marked|transient", "task 3, closed port")
    assert_equal(leg.results[4], "marked|accepted", "task 4, ok")

    # Every send that reached the fake, in any order: three to ok, one to
    # gone. The closed port's send reached nothing.
    ref fake = loop.dispatcher
    assert_equal(len(fake.paths), 4, "requests the fake received")
    var ok = 0
    var gone = 0
    for i in range(len(fake.paths)):
        if fake.paths[i] == "/push/v2/ok":
            ok += 1
        elif fake.paths[i] == "/push/v2/gone":
            gone += 1
    assert_equal(ok, 3, "requests to ok")
    assert_equal(gone, 1, "requests to gone")


def main() raises:
    test_send_one_from_a_work_stealing_task_finishes_without_nested_runtime_error()
    print("PASS webpush sends from tasks on WorkStealingRuntime")
