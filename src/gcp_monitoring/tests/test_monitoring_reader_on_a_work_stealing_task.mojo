# CloudMonitoringMetricsReader called from a task on WorkStealingRuntime
# (docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime", and step 15 of "Order of work").
#
# Every worker of WorkStealingRuntime marks its thread as one that drives a
# runtime, and building a BlockingRuntime on a marked thread raises
# `NestedRuntimeError`. The reader starts no runtime of its own: each read
# takes the reactor its caller passes. So a task that builds a reader and
# reads finishes with the page, and a non-2xx answer ends the task with the
# service's status error, whole, not with `NestedRuntimeError`.
#
# The task builds everything it uses inside its one step (the connector, the
# reader, and the reactor it passes in), so no field of the task is a reactor
# or a pool (StealableTask's rule). The generated client under the reader
# takes a per-core `Reactor`, not a work-stealing `TaskReactor`, so the task
# passes a `Reactor` it builds for the step, with the runtime it runs on,
# `WorkStealingRuntime`, as the read's `RT`; the scripted connector never
# waits on it. The connector is http_core's
# ScriptedConnector: no socket, and each request is captured as it reached
# the wire. No test reads a clock or sleeps: each joins its task.

from std.memory import ArcPointer
from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.nested_runtime import thread_drives_runtime
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_DONE,
    OUTCOME_ERR,
    StealableTask,
    TaskStep,
)
from gcp_core import StaticTokenSource
from gcp_monitoring import CloudMonitoringMetricsReader
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from metrics_reader import (
    MetricsAggregation,
    MetricsMatcher,
    MetricsPage,
    MetricsQuery,
)

comptime _T = Int64(1789207200) * Int64(1_000_000_000)
comptime _MIN = Int64(60) * Int64(1_000_000_000)
comptime _Reader = CloudMonitoringMetricsReader[ScriptedConnector, StaticTokenSource]


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(s.as_bytes()))
    return out^


def _answer(status_line: String, body: String) -> String:
    """A whole HTTP response with `body` as its JSON."""
    return (
        String("HTTP/1.1 ")
        + status_line
        + "\r\nContent-Type: application/json\r\nContent-Length: "
        + String(body.byte_length())
        + "\r\nConnection: close\r\n\r\n"
        + body
    )


def _query() -> MetricsQuery:
    """Two minutes of request_count, summed per series over one minute."""
    return MetricsQuery(
        _T,
        _T + 2 * _MIN,
        String("run.googleapis.com/request_count"),
        List[MetricsMatcher](),
        MetricsAggregation.sum(),
        60_000,
        List[String](),
        10,
        100,
    )


struct _Read(Movable, Deinitable):
    """What a task's read gave: the page, and the bytes it wrote."""

    var page: MetricsPage
    var wire: String

    def __init__(out self, var page: MetricsPage, var wire: String):
        self.page = page^
        self.wire = wire^


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor for one step, on the host's backend."""
    comptime if CompilationTarget.is_macos():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)
    else:
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)


def _read_once(answer: String) raises -> _Read:
    """Build a reader whose connector answers one dial with `answer`, and
    read `_query()` through it on the calling thread, on a reactor passed
    in."""
    var capture = ArcPointer[List[UInt8]](List[UInt8]())
    var conn = ScriptedConnector()
    conn.arm(ScriptedStream.from_read_script_with_capture(_bytes(answer), capture))
    var r = _Reader(
        HttpClient[ScriptedConnector].with_defaults(conn^),
        StaticTokenSource(String("test-token")),
        String("demo-project"),
    )
    r.set_host(String("127.0.0.1"), 8085, plaintext=True)
    var reactor = _reactor()
    var page = r.read[WorkStealingRuntime[_ReadTask]](_query(), reactor)
    return _Read(page^, String(unsafe_from_utf8=Span(capture[])))


struct _ReadTask(StealableTask):
    """A task whose one step builds a reader and reads (`_read_once`)."""

    comptime Output = _Read

    var answer: String

    def __init__(out self, answer: String):
        self.answer = answer.copy()

    def step(mut self, mut io: StepIo) -> TaskStep[_Read]:
        try:
            return TaskStep[_Read].done(_read_once(self.answer))
        except e:
            return TaskStep[_Read].error(String(e))


def _runtime() raises -> WorkStealingRuntime[_ReadTask]:
    return WorkStealingRuntime[_ReadTask](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=4,
            worker_threads=Optional[Int](2),
        )
    )


def test_a_read_on_a_work_stealing_task_finishes_without_nested_runtime_error() raises:
    """A task on a worker builds a reader and reads: it finishes with the
    page (one series, its points oldest first), and the request it sent is
    the GET with the bearer token. The thread that spawns and joins is not
    marked as driving a runtime."""
    var body = String(
        '{"timeSeries":[{"metric":{"type":"run.googleapis.com/request_count",'
        '"labels":{"response_code":"200"}},"resource":{"type":"cloud_run_revision",'
        '"labels":{"zone":"z"}},"valueType":"INT64","points":['
        '{"interval":{"endTime":"2026-09-12T10:02:00Z"},"value":{"int64Value":"5"}},'
        '{"interval":{"endTime":"2026-09-12T10:01:00Z"},"value":{"int64Value":"4"}}]}]}'
    )
    var rt = _runtime()
    var outcome = rt.spawn(_ReadTask(_answer(String("200 OK"), body)))^.join()
    assert_equal(outcome.kind(), OUTCOME_DONE, msg=outcome.message())
    var got = outcome.take_value()
    assert_equal(len(got.page.series), 1)
    assert_false(got.page.truncated)
    assert_equal(got.page.sources_scanned, 1)
    ref s = got.page.series[0]
    assert_equal(s.label(String("response_code")).value(), String("200"))
    assert_equal(len(s.samples), 2)
    assert_equal(s.samples[0].time_ns, _T + _MIN)
    assert_equal(s.samples[0].value, 4.0)
    assert_equal(s.samples[1].time_ns, _T + 2 * _MIN)
    assert_equal(s.samples[1].value, 5.0)
    assert_true(
        got.wire.startswith("GET /v3/projects/demo-project/timeSeries?filter="),
        got.wire,
    )
    assert_true(
        got.wire.lower().find("authorization: bearer test-token\r\n").or_else(-1) >= 0, got.wire
    )
    assert_false(thread_drives_runtime())
    _ = rt^


def test_an_error_answer_on_a_work_stealing_task_is_the_status_error() raises:
    """A 403 read on a worker ends the task with gcp_core's status error,
    whole (verb, method, status, code and byte counts, no byte of the body),
    and not with `NestedRuntimeError`."""
    var body = String(
        '{"error":{"code":403,"message":"denied on projects/demo-secret",'
        '"status":"PERMISSION_DENIED"}}'
    )
    var rt = _runtime()
    var outcome = rt.spawn(_ReadTask(_answer(String("403 Forbidden"), body)))^.join()
    assert_equal(outcome.kind(), OUTCOME_ERR)
    assert_equal(
        outcome.message(),
        String(
            "GET ListTimeSeries: HTTP 403, PERMISSION_DENIED (code 7),"
            " error.message 30 bytes, body "
        )
        + String(body.byte_length())
        + " bytes",
    )
    _ = rt^


def main() raises:
    test_a_read_on_a_work_stealing_task_finishes_without_nested_runtime_error()
    test_an_error_answer_on_a_work_stealing_task_is_the_status_error()
    print("OK")
