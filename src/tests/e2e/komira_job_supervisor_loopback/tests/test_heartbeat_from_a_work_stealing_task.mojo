# =============================================================================
# test_heartbeat_from_a_work_stealing_task.mojo -- the REAL
# HttpHeartbeatReporter called from a task on WorkStealingRuntime, against the
# stateful heartbeat receiver on a real http_server HttpServer
# =============================================================================
#
# docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime": every worker thread of `WorkStealingRuntime` is marked as one that
# drives a runtime, and building a `BlockingRuntime` on a marked thread raises
# `NestedRuntimeError`. A heartbeat reporter that started a private runtime
# inside `report` could therefore never deliver a beat from such a task: the
# error comes back as a failed beat (status 0, "never connected").
#
# The case: one task on a `WorkStealingRuntime` sends a RUNNING beat and then
# a COMPLETED beat through `HttpHeartbeatReporter[NoHeartbeatAuth]` to a
# `HeartbeatReceiver` served on 127.0.0.1 on another thread (`serve_while`).
# The task is the caller, so it hands `report` a reactor: one of its own,
# built in the step and dropped when the step ends (the HTTP client drives a
# per-core `Reactor`; a task holds none between steps). Building a reactor is
# not starting a runtime, so the marked worker allows it.
# The task fails with the beat's status when a beat is not delivered, and
# finishes with whether its thread was marked. Asserted:
#
#   * the task finished (DONE), not ERR: both beats were delivered with a 2xx
#     reply and no NestedRuntimeError reached the call;
#   * the task's thread drives a runtime (`thread_drives_runtime`), so the
#     beats were made where a nested runtime is refused, not on an unmarked
#     thread;
#   * the receiver saw ASSIGNED, RUNNING, COMPLETED with no violation of its
#     state machine, so what arrived is the two beats, decoded from the wire.
#
# Catches: a reporter that starts a runtime of its own inside a call.
# =============================================================================

from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_true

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
    StealableTask,
    TaskStep,
)
from http_core.codec import HttpMethod
from http_server.routing import Router
from http_server.server import HttpServer, HttpServerConfig

from job_supervisor import (
    HttpHeartbeatReporter,
    JobSupervisorPhase,
    SupervisorHeartbeat,
)
from job_supervisor.heartbeat_auth import NoHeartbeatAuth

from komira_job_supervisor_loopback import (
    BEAT_PATH,
    ClientLeg,
    DispatchServeLoop,
    HeartbeatReceiver,
    RECEIVER_ASSIGNED,
    RECEIVER_COMPLETED,
    RECEIVER_RUNNING,
    receiver_state_name,
    serve_while,
)


comptime _JOB_ID = "job-work-stealing"
comptime _INSTANCE = "instance-work-stealing"


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor on the host's backend (kqueue on macOS, epoll on Linux)."""
    comptime if CompilationTarget.is_macos():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)
    else:
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)


def _beat(phase: JobSupervisorPhase) -> SupervisorHeartbeat:
    return SupervisorHeartbeat(
        String(_JOB_ID), phase, String(_INSTANCE), None, None, None
    )


struct _BeatTask(StealableTask):
    """One step: a RUNNING beat, then a COMPLETED beat, through the real
    HTTP reporter. Finishes with 1 when its thread drives a runtime, else 0;
    fails naming the beat and its status when a beat is not delivered."""

    comptime Output = Int

    var url: String

    def __init__(out self, var url: String):
        self.url = url^

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        var marked = 1 if thread_drives_runtime() else 0
        try:
            var reactor = _reactor()
            var reporter = HttpHeartbeatReporter[NoHeartbeatAuth](
                self.url, NoHeartbeatAuth()
            )
            var running = reporter.report[WorkStealingRuntime[_BeatTask]](
                _beat(JobSupervisorPhase.running()), reactor
            )
            if not running.ok:
                return TaskStep[Int].error(
                    String("the RUNNING beat was not delivered: status ")
                    + String(running.status)
                )
            var completed = reporter.report[WorkStealingRuntime[_BeatTask]](
                _beat(JobSupervisorPhase.completed()), reactor
            )
            if not completed.ok:
                return TaskStep[Int].error(
                    String("the COMPLETED beat was not delivered: status ")
                    + String(completed.status)
                )
        except e:
            return TaskStep[Int].error(String(e))
        return TaskStep[Int].done(marked)


struct _WorkStealingLeg(ClientLeg):
    """Thread 1: a `WorkStealingRuntime` of two workers runs one `_BeatTask`
    and is joined; what the join gave is kept for the test."""

    var url: String
    var kind: UInt8
    var message: String
    var marked: Int

    def __init__(out self, var url: String):
        self.url = url^
        self.kind = UInt8(0)
        self.message = String("")
        self.marked = -1

    def run(mut self) raises:
        var rt = WorkStealingRuntime[_BeatTask](
            WorkStealingConfig(
                blocking_queue=1,
                blocking_threads=1,
                max_registrations=4,
                max_tasks=2,
                worker_threads=Optional[Int](2),
            )
        )
        var handle = rt.spawn(_BeatTask(self.url))
        var outcome = handle^.join()
        self.kind = outcome.kind()
        if self.kind == OUTCOME_DONE:
            self.marked = outcome.take_value()
        else:
            self.message = outcome.message()
        _ = rt^


def _history(r: HeartbeatReceiver) -> String:
    var s = String("")
    for i in range(len(r.history)):
        if i > 0:
            s += String(" -> ")
        s += receiver_state_name(r.history[i])
    return s^


def test_a_task_on_the_work_stealing_runtime_delivers_its_beats() raises:
    var router = Router()
    router.add(HttpMethod.post(), BEAT_PATH, 0)
    var server = HttpServer(
        config=HttpServerConfig.default_ephemeral(), router=router^
    )
    var url = String("http://127.0.0.1:") + String(server.local_port()) + String(
        BEAT_PATH
    )
    var loop = DispatchServeLoop(
        server^, HeartbeatReceiver(String(_JOB_ID), String(_INSTANCE))
    )
    var leg = _WorkStealingLeg(url^)
    serve_while(loop, leg)
    ref r = loop.dispatcher
    try:
        assert_equal(
            leg.kind,
            OUTCOME_DONE,
            "the task finished; it failed with: " + leg.message,
        )
        assert_equal(leg.marked, 1, "the beats were sent from a marked worker")
        var listed = String("")
        for v in r.violations:
            listed += String("\n    ") + v
        assert_equal(len(r.violations), 0, "receiver violations:" + listed)
        var want = (
            receiver_state_name(RECEIVER_ASSIGNED)
            + String(" -> ")
            + receiver_state_name(RECEIVER_RUNNING)
            + String(" -> ")
            + receiver_state_name(RECEIVER_COMPLETED)
        )
        assert_equal(_history(r), want, "receiver state history")
    except e:
        print(
            "  test_a_task_on_the_work_stealing_runtime_delivers_its_beats:"
            + " FAIL\n  "
            + r.describe()
        )
        raise e^
    print(
        "  test_a_task_on_the_work_stealing_runtime_delivers_its_beats: PASS ("
        + _history(r)
        + ")"
    )


def main() raises:
    print("test_heartbeat_from_a_work_stealing_task:")
    test_a_task_on_the_work_stealing_runtime_delivers_its_beats()
    print("test_heartbeat_from_a_work_stealing_task: ALL PASS")
