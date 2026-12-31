# =============================================================================
# wns/tests/test_wns_work_stealing.mojo -- the production composition
#   (`WnsProvider` over two `WnsHttpTransport`s) called from tasks on
#   `WorkStealingRuntime`, over http_core's scripted connector: no socket, no
#   DNS.
# =============================================================================
#
# What the test proves:
#   * test_send_from_a_work_stealing_task: a task on a worker of
#     `WorkStealingRuntime` (a thread marked as one that drives a runtime)
#     builds two reactors in its step, one for each transport of the
#     provider, and sends one wake: the token request, then the wake with that
#     token, and the outcome of the status the scripted WNS answers (200
#     accepted, 410 dead, 503 transient). Every task finishes with its
#     outcome, none with `NestedRuntimeError`, and each step ran on a marked
#     thread; the thread that spawns and joins is not marked.
# =============================================================================

from std.memory import ArcPointer
from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_false

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.nested_runtime import thread_drives_runtime
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingJoinHandle,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import OUTCOME_DONE, StealableTask, TaskStep
from containers.slab import Slab
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from oauth import ClientSecretSource
from push_provider import DeviceCredential, DeviceTransport
from secret_store import SecretValue

from wns import (
    WNS_LIVE_SCOPE,
    WNS_LIVE_TOKEN_ENDPOINT,
    SystemWnsClock,
    WnsHttpTransport,
    WnsProvider,
)


comptime _CHANNEL = "https://db5.notify.windows.com/?token=AwYAAAB%2Bx"
comptime _TOKEN_ANSWER = '{"access_token":"tok-wns-7","token_type":"bearer","expires_in":86400}'


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _response(status_line: String, body: String) -> List[UInt8]:
    return _bytes(
        String("HTTP/1.1 ") + status_line + "\r\nContent-Type: application/json\r\nContent-Length: "
        + String(body.byte_length()) + "\r\n\r\n" + body
    )


def _scripted_tls(var script: List[UInt8], written: ArcPointer[List[UInt8]]) -> ScriptedConnector:
    return ScriptedConnector.with_stream_tls(
        ScriptedStream.from_read_script_with_capture(script^, written)
    )


def _wire(written: ArcPointer[List[UInt8]]) -> String:
    return String(from_utf8_lossy=Span(written[].copy()))


def _backend() -> UInt8:
    comptime if CompilationTarget.is_macos():
        return BACKEND_KQUEUE
    else:
        return BACKEND_EPOLL


# The caller's runtime: the task's own. Its `Sink` is `NoopSink`, the sink of
# the reactor the task builds.
comptime _Rt = WorkStealingRuntime[_SendTask]
comptime _Http[o: MutOrigin] = WnsHttpTransport[ScriptedConnector, _Rt, o]


def _transport[
    o: MutOrigin
](var c: ScriptedConnector, ref [o] reactor: Reactor[NoopSink]) -> _Http[o]:
    return _Http[o](HttpClient[ScriptedConnector].with_defaults(c^), reactor)


def _send(status_line: String) raises -> String:
    """Build a reactor for each transport and the production composition
    over them and over scripted connectors, send one wake, and answer the
    outcome's name, then `|` and the first line of the wake as written, then
    `|` and its bearer header. A call cannot take two values that borrow one
    reactor mutably, so the token transport and the wake transport each have
    their own."""
    var token_reactor = Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), _backend())
    var wake_reactor = Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), _backend())
    var answer = _send_on(status_line, token_reactor, wake_reactor)
    _ = token_reactor^
    _ = wake_reactor^
    return answer^


def _send_on[
    t: MutOrigin, w: MutOrigin
](
    status_line: String,
    ref [t] token_reactor: Reactor[NoopSink],
    ref [w] wake_reactor: Reactor[NoopSink],
) raises -> String:
    var token_wire = ArcPointer[List[UInt8]](List[UInt8]())
    var wake_wire = ArcPointer[List[UInt8]](List[UInt8]())
    var p = WnsProvider[_Http[t], _Http[w], SystemWnsClock](
        ClientSecretSource[_Http[t]](
            _transport(_scripted_tls(_response("200 OK", _TOKEN_ANSWER), token_wire), token_reactor),
            SecretValue.from_string("s3cr+t"),
            client_id="ms-app://s-1-15-2-1111",
            token_endpoint=WNS_LIVE_TOKEN_ENDPOINT,
            scope=WNS_LIVE_SCOPE,
        ),
        _transport(_scripted_tls(_response(status_line, ""), wake_wire), wake_reactor),
        SystemWnsClock(),
    )
    var outcome = p.send_one(
        DeviceCredential(DeviceTransport.wns(), String(_CHANNEL), String(""), String("")),
        String("evt-0001"),
        String("job.failed"),
    )
    var ww = _wire(wake_wire)
    var first = ww[byte = 0 : ww.find("\r\n").or_else(-1)]
    var bearer = String("<none>")
    if ww.lower().find("authorization: bearer tok-wns-7\r\n").or_else(-1) >= 0:
        bearer = String("bearer tok-wns-7")
    if not _wire(token_wire).startswith("POST /accesstoken.srf HTTP/1.1\r\n"):
        raise Error("the token request was not sent first")
    return String(outcome.name()) + "|" + String(first) + "|" + bearer


struct _SendTask(StealableTask):
    """A task that sends one wake in its one step, and finishes with what
    `_send` answers, or with its error."""

    comptime Output = String

    var status_line: String

    def __init__(out self, status_line: String):
        self.status_line = status_line.copy()

    def step(mut self, mut io: StepIo) -> TaskStep[String]:
        if not thread_drives_runtime():
            return TaskStep[String].error(String("the step ran on a thread that drives no runtime"))
        try:
            return TaskStep[String].done(_send(self.status_line))
        except e:
            return TaskStep[String].error(String(e))


def test_send_from_a_work_stealing_task() raises:
    var rt = WorkStealingRuntime[_SendTask](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=6,
            worker_threads=Optional[Int](2),
        )
    )
    var statuses = List[String]()
    var expected = List[String]()
    for _ in range(2):
        statuses.append(String("200 OK"))
        expected.append(String("accepted"))
        statuses.append(String("410 Gone"))
        expected.append(String("dead"))
        statuses.append(String("503 Service Unavailable"))
        expected.append(String("transient"))
    var handles = Slab[WorkStealingJoinHandle[_SendTask]]()
    for i in range(len(statuses)):
        handles.append(rt.spawn(_SendTask(statuses[i])))
    # A Slab pops its last entry first: join in reverse spawn order.
    var i = len(statuses)
    while i > 0:
        i -= 1
        var last = handles.pop()
        var outcome = last.take().join()
        assert_equal(outcome.message(), String(""), statuses[i])
        assert_equal(outcome.kind(), OUTCOME_DONE, statuses[i])
        assert_equal(
            outcome.take_value(),
            expected[i] + "|POST /?token=AwYAAAB%2Bx HTTP/1.1|bearer tok-wns-7",
            statuses[i],
        )
    assert_false(thread_drives_runtime())
    _ = rt^
    print("  test_send_from_a_work_stealing_task PASS")


def main() raises:
    test_send_from_a_work_stealing_task()
    print("PASS wns work stealing")
