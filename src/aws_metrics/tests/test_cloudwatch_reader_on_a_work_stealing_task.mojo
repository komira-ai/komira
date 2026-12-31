# CloudWatchMetricsReader called from a task on WorkStealingRuntime
# (docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime", and step 15 of "Order of work").
#
# Every worker of WorkStealingRuntime marks its thread as one that drives a
# runtime, and building a BlockingRuntime on a marked thread raises
# `NestedRuntimeError`. The reader starts no runtime of its own: each read
# takes the reactor its caller passes. So a task that builds a reader and
# reads finishes with the page, and a non-2xx answer ends the task with the
# call's error, whole, not with `NestedRuntimeError`.
#
# The task builds everything it uses inside its one step (the transport, the
# reader, and the reactor it passes in), so no field of the task is a reactor
# or a pool (StealableTask's rule). The signing and the retry are aws_core's;
# the transport is a double that replays one answer and opens no connection,
# so it never waits on the reactor. No test reads a clock or sleeps: each
# joins its task.

from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_false, assert_true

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
    OUTCOME_ERR,
    StealableTask,
    TaskStep,
)
from aws_core import (
    AwsCredential,
    AwsHttpTransport,
    CredentialHttpRequest,
    FixedClock,
    HttpResult,
    StaticCredsSource,
)
from aws_metrics import (
    CloudWatchMetricsReader,
    cloudwatch_endpoint,
    ecs_service_dimensions,
)
from metrics_reader import (
    MetricsAggregation,
    MetricsMatcher,
    MetricsPage,
    MetricsQuery,
)

comptime _T0 = Int64(1789120800)
comptime _NS = Int64(1_000_000_000)


struct _Answer(AwsHttpTransport, Movable, Deinitable):
    """Replays one answer, whatever the request."""

    var _status: Int
    var _body: String

    def __init__(out self, status: Int, body: String):
        self._status = status
        self._body = body.copy()

    def send[RT: Runtime](mut self, req: CredentialHttpRequest, mut reactor: Reactor[RT.Sink]) raises -> HttpResult:
        _ = reactor
        var bytes = List[UInt8]()
        bytes.extend(Span(self._body.as_bytes()))
        return HttpResult(self._status, bytes^)


def _query() -> MetricsQuery:
    """An hour of CPUUtilization, averaged over one minute."""
    return MetricsQuery(
        _T0 * _NS,
        (_T0 + 3599) * _NS + 999_999_999,
        String("CPUUtilization"),
        List[MetricsMatcher](),
        MetricsAggregation.mean(),
        60_000,
        List[String](),
        10,
        1440,
    )


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor for one step, on the host's backend."""
    comptime if CompilationTarget.is_macos():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)
    else:
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)


def _read_once(status: Int, body: String) raises -> MetricsPage:
    """Build a reader whose transport answers every call with `status` and
    `body`, and read `_query()` through it on the calling thread, on a
    reactor built here and passed in."""
    var r = CloudWatchMetricsReader[_Answer, FixedClock, StaticCredsSource](
        _Answer(status, body),
        FixedClock(1789207200),
        StaticCredsSource(
            AwsCredential(
                String("AKIDEXAMPLE"),
                String("wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"),
                String(""),
            )
        ),
        String("us-east-1"),
        cloudwatch_endpoint(String("us-east-1")),
        String("AWS/ECS"),
        ecs_service_dimensions(
            String("arn:aws:ecs:us-east-1:111122223333:service/prod/api")
        ),
    )
    var reactor = _reactor()
    return r.read[WorkStealingRuntime[_ReadTask]](_query(), reactor)


struct _ReadTask(StealableTask):
    """A task whose one step builds a reader and reads (`_read_once`)."""

    comptime Output = MetricsPage

    var status: Int
    var body: String

    def __init__(out self, status: Int, body: String):
        self.status = status
        self.body = body.copy()

    def step(mut self, mut io: StepIo) -> TaskStep[MetricsPage]:
        try:
            return TaskStep[MetricsPage].done(_read_once(self.status, self.body))
        except e:
            return TaskStep[MetricsPage].error(String(e))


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
    page (one series, its points oldest first, each at its period's end).
    The thread that spawns and joins is not marked as driving a runtime."""
    var body = String(
        '{"MetricDataResults":[{"Id":"m1","Label":"x","Timestamps":['
        '1789120860,1789120800],"Values":[2.5,1.5],"StatusCode":"Complete"}]}'
    )
    var rt = _runtime()
    var outcome = rt.spawn(_ReadTask(200, body))^.join()
    assert_equal(outcome.kind(), OUTCOME_DONE, msg=outcome.message())
    var page = outcome.take_value()
    assert_equal(len(page.series), 1)
    assert_false(page.truncated)
    assert_equal(page.sources_scanned, 1)
    ref s = page.series[0]
    assert_equal(len(s.samples), 2)
    assert_equal(s.samples[0].time_ns, (_T0 + 60) * _NS)
    assert_equal(s.samples[0].value, 1.5)
    assert_equal(s.samples[1].time_ns, (_T0 + 120) * _NS)
    assert_equal(s.samples[1].value, 2.5)
    assert_false(thread_drives_runtime())
    _ = rt^


def test_an_error_answer_on_a_work_stealing_task_is_the_call_error() raises:
    """A 403 read on a worker ends the task with the GetMetricData error, and
    not with `NestedRuntimeError`."""
    var body = String('{"__type":"AccessDeniedException","message":"no"}')
    var rt = _runtime()
    var outcome = rt.spawn(_ReadTask(403, body))^.join()
    assert_equal(outcome.kind(), OUTCOME_ERR)
    var msg = outcome.message()
    assert_true("GetMetricData failed: HTTP 403 AccessDeniedException" in msg, msg)
    assert_false("NestedRuntimeError" in msg, msg)
    _ = rt^


def main() raises:
    test_a_read_on_a_work_stealing_task_finishes_without_nested_runtime_error()
    test_an_error_answer_on_a_work_stealing_task_is_the_call_error()
    print("OK")
