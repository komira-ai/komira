# =============================================================================
# test_token_on_work_stealing.mojo — gcp_core's token calls from a task on
# WorkStealingRuntime
# =============================================================================
#
# docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime": every worker of `WorkStealingRuntime` marks its thread as one
# that drives a runtime, and building a `BlockingRuntime` on a marked thread
# raises `NestedRuntimeError`. A library that started a private runtime for
# its own I/O would fail by that name when a service calls it from a task.
#
# Each task here runs one gcp_core call in one step, on a worker: a token
# from `CachingTokenSource` over `MetadataServerFetcher`, a token's
# principal from `fetch_token_info`, and a token fetch whose dial is
# refused, which must end with the fetch's own error. Both send through
# `GcpConnectorTransport` over a http_core `ScriptedConnector` (canned
# HTTP/1.1 answers, no socket), on the reactor the task passes in. The task
# finishes DONE with what the call returned, and says whether its thread was
# marked, so a pass is a call made on a worker and not on the thread that
# spawned it.
#
# The reactor. http_client sends on a `Reactor[RT.Sink]`, and a task holds
# no `Reactor` between steps (the `StealableTask` rule), so each step makes
# one of its own for the call: a BACKEND_MOCK reactor, which opens no
# descriptor, since a ScriptedConnector has no socket to wait on. `RT` is
# the runtime the task runs on, `WorkStealingRuntime`, whose `Sink` is
# `NoopSink`.
#
# No clock and no sleep: each test joins its tasks.
# =============================================================================

from std.memory import ArcPointer
from std.testing import assert_equal, assert_false, assert_true

from containers.slab import Slab

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.runtime.nested_runtime import thread_drives_runtime
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingJoinHandle,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_DONE,
    OUTCOME_ERR,
    StealableTask,
    TaskStep,
)
from gcp_core import (
    CachingTokenSource,
    GcpConnectorTransport,
    MetadataServerFetcher,
    fetch_token_info,
    metadata_endpoint,
)
from http_client.client import HttpClientConfig
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from retry import ManualClock


comptime Transport = GcpConnectorTransport[ScriptedConnector]

comptime _TOKEN_BODY = '{"access_token":"ya29.FROM-WORKER","expires_in":3599,"token_type":"Bearer"}'
comptime _INFO_BODY = '{"email":"deployer@demo-project.example","expires_in":"3599"}'

comptime _ACCESS_TOKEN: Int = 0  # CachingTokenSource.access_token
comptime _TOKEN_INFO: Int = 1  # fetch_token_info
comptime _REFUSED: Int = 2  # MetadataServerFetcher.fetch over a refused dial

comptime _TOKEN_URL = "http://127.0.0.1:8080/computeMetadata/v1/instance/service-accounts/default/token"


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _answer(body: String) -> List[UInt8]:
    """A 200 answer that closes the connection after it."""
    return _bytes(
        String("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n")
        + "Content-Length: "
        + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n"
        + body
    )


def _plain(body: String) raises -> Transport:
    var c = ScriptedConnector()
    c.arm(
        ScriptedStream.from_read_script_with_capture(
            _answer(body), ArcPointer(List[UInt8]())
        )
    )
    return Transport(HttpClientConfig.defaults(), c^)


def _tls(body: String) raises -> Transport:
    var c = ScriptedConnector.with_stream_tls(
        ScriptedStream.from_read_script_with_capture(
            _answer(body), ArcPointer(List[UInt8]())
        )
    )
    return Transport(HttpClientConfig.defaults(), c^)


def _refused() raises -> Transport:
    """A connector whose one dial is refused (ECONNREFUSED)."""
    var c = ScriptedConnector()
    c.arm_connect_error(111)
    return Transport(HttpClientConfig.defaults(), c^)


def _call(kind: Int) raises -> String:
    """The gcp_core call of `kind`, made on a reactor of the step's own,
    and what it returned."""
    var reactor = Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK)
    if kind == _ACCESS_TOKEN:
        var source = CachingTokenSource(
            MetadataServerFetcher(
                _plain(_TOKEN_BODY),
                metadata_endpoint(String("127.0.0.1:8080")),
                List[String](),
            ),
            ManualClock(),
        )
        return source.access_token[_Rt](reactor)
    if kind == _REFUSED:
        var fetcher = MetadataServerFetcher(
            _refused(), metadata_endpoint(String("127.0.0.1:8080")), List[String]()
        )
        return fetcher.fetch[_Rt](0, reactor).token.copy()
    var transport = _tls(_INFO_BODY)
    var info = fetch_token_info[_Rt](
        transport, String("ya29.FROM-WORKER"), reactor, host=String("127.0.0.1")
    )
    return info.principal()


struct _GcpCall(StealableTask):
    """A task whose one step makes the gcp_core call of `kind`. It finishes
    DONE with "marked " or "unmarked " (whether its thread drives a
    runtime), then what the call returned; ERR with the call's message."""

    comptime Output = String

    var kind: Int

    def __init__(out self, kind: Int):
        self.kind = kind

    def step(mut self, mut io: StepIo) -> TaskStep[String]:
        var mark = String("marked ") if thread_drives_runtime() else String(
            "unmarked "
        )
        try:
            return TaskStep[String].done(mark + _call(self.kind))
        except e:
            return TaskStep[String].error(String(e))


comptime _Rt = WorkStealingRuntime[_GcpCall]
"""The runtime the tasks run on, and the `RT` of each gcp_core call."""


def _runtime(workers: Int, max_tasks: Int) raises -> _Rt:
    return _Rt(
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=max_tasks,
            worker_threads=Optional[Int](workers),
        )
    )


def _join_done(var handle: WorkStealingJoinHandle[_GcpCall]) raises -> String:
    """Join a task that must finish DONE; its value. A task that ended ERR
    fails here with its message, so a NestedRuntimeError is named."""
    var outcome = handle^.join()
    if outcome.kind() != OUTCOME_DONE:
        raise Error(
            String("the task did not finish DONE: ") + outcome.message()
        )
    return outcome.take_value()


def test_access_token_from_a_work_stealing_task_needs_no_runtime_of_its_own() raises:
    """A task on a worker gets a token from `CachingTokenSource` over
    `MetadataServerFetcher`, on every task of a batch larger than the worker
    count, and each call ran on a marked worker thread. The spawning thread
    is not marked."""
    var rt = _runtime(3, 16)
    var handles = Slab[WorkStealingJoinHandle[_GcpCall]]()
    for _ in range(9):
        handles.append(rt.spawn(_GcpCall(_ACCESS_TOKEN)))
    for _ in range(len(handles)):
        var last = handles.pop()
        assert_equal(_join_done(last.take()), "marked ya29.FROM-WORKER")
    assert_false(thread_drives_runtime())
    _ = rt^


def test_token_info_from_a_work_stealing_task_needs_no_runtime_of_its_own() raises:
    """A task on a worker asks `fetch_token_info` who a token is, and gets
    the principal, on a marked worker thread."""
    var rt = _runtime(2, 4)
    var done = _join_done(rt.spawn(_GcpCall(_TOKEN_INFO)))
    assert_equal(done, "marked deployer@demo-project.example")
    _ = rt^


def test_a_refused_fetch_from_a_work_stealing_task_ends_with_its_own_error() raises:
    """A fetch from a task whose dial is refused ends ERR with the
    fetcher's message, which names the endpoint it could not reach, and not
    with a runtime the call started."""
    var rt = _runtime(2, 4)
    var handle = rt.spawn(_GcpCall(_REFUSED))
    var outcome = handle^.join()
    assert_equal(outcome.kind(), OUTCOME_ERR)
    var msg = outcome.message()
    assert_true(
        msg.startswith(
            String("the metadata server at ")
            + _TOKEN_URL
            + " could not be reached: "
        ),
        msg,
    )
    assert_false("NestedRuntimeError" in msg, msg)
    _ = rt^


def main() raises:
    test_access_token_from_a_work_stealing_task_needs_no_runtime_of_its_own()
    test_token_info_from_a_work_stealing_task_needs_no_runtime_of_its_own()
    test_a_refused_fetch_from_a_work_stealing_task_ends_with_its_own_error()
    print("PASS gcp_core token calls on WorkStealingRuntime")
