# =============================================================================
# test_task_state.mojo — the task cell and its state word
# =============================================================================
# The transitions of docs/design/work_stealing_runtime.md, "Tasks and the task
# state word", driven by hand: there is no work-stealing runtime yet. A
# "queue" here is the `Notified` value a transition hands back; the tests count
# those values, because a `Notified` is the one way a task gets on a queue.
#
# The second thread is the worker of a one-worker `PerCoreAsyncRuntime`:
# `_RunTask` runs a task there, and `_WakeTask` wakes one there.
# Each schedule is forced: the task's step stores a word and waits for the test
# to store another, so the test acts while the step is in progress. No test
# reads a clock or sleeps; a lost store shows as a hang that the build's time
# limit stops.
# =============================================================================

from std.memory import ArcPointer, OwnedPointer
from std.memory.alloc import unsafe_alloc
from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_false, assert_true

from atomic_alias import AtomicI32

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE
from async_rt.runtime.runtime import PLACEMENT_FIXED, PerCoreAsyncRuntime
from async_rt.runtime.wake_primitives import (
    wait_on_address,
    wake_all_by_address,
)
from async_rt.spawner.spawner import SpawnableTask
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    Notified,
    OUTCOME_CANCELLED,
    OUTCOME_DONE,
    OUTCOME_ERR,
    StealableTask,
    TaskOutcome,
    TaskRef,
    TaskStep,
)


# -----------------------------------------------------------------------------
# Shared words the test and the task's step both see.
# -----------------------------------------------------------------------------


struct _Probe(Movable, Deinitable):
    """The words a test and its task share through an `ArcPointer`.

    `entered` counts the steps that began, `released` how many steps the test
    let finish past their wait point, and `dropped` how many task bodies were
    destroyed. `Atomic` is not movable, so each lives behind an
    `OwnedPointer`."""

    var entered: OwnedPointer[AtomicI32]
    var released: OwnedPointer[AtomicI32]
    var dropped: OwnedPointer[AtomicI32]

    def __init__(out self):
        self.entered = _new_word()
        self.released = _new_word()
        self.dropped = _new_word()


def _new_word() -> OwnedPointer[AtomicI32]:
    var raw = unsafe_alloc[AtomicI32](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI32 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it.
    raw[] = AtomicI32(Int32(0))
    return OwnedPointer[AtomicI32](unsafe_from_raw_pointer=raw)


def _raise(mut word: AtomicI32):
    """Add one to `word` and wake every thread waiting on it."""
    _ = word.fetch_add(Int32(1))
    _ = wake_all_by_address(word)


def _wait_until(ref [_] word: AtomicI32, value: Int32):
    """Wait until `word` holds at least `value`, parked on the word between
    reads. No clock: a raise that never comes is a hang the build's time
    limit stops."""
    while True:
        var cur = word.load()
        if cur >= value:
            return
        _ = wait_on_address(word, expected=cur)


# -----------------------------------------------------------------------------
# The task body: a script of step results.
# -----------------------------------------------------------------------------


comptime _PARK: Int = 0
comptime _YIELD: Int = 1
comptime _DONE: Int = 2
comptime _ERR: Int = 3


struct _Scripted(StealableTask):
    """A task whose step number `i` returns `script[i]`. The step numbered
    `hold_at` stores `entered`, then waits until the test raises `released`,
    so the test acts while that step runs. Its output is the number of steps
    it ran; its error message is "step failed"."""

    comptime Output = Int

    var probe: ArcPointer[_Probe]
    var script: List[Int]
    var hold_at: Int
    var steps: Int

    def __init__(
        out self, probe: ArcPointer[_Probe], var script: List[Int], hold_at: Int
    ):
        self.probe = ArcPointer[_Probe](copy=probe)
        self.script = script^
        self.hold_at = hold_at
        self.steps = 0

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        var i = self.steps
        self.steps += 1
        _raise(self.probe[].entered[])
        if i == self.hold_at:
            _wait_until(self.probe[].released[], Int32(1))
        var kind = self.script[i]
        if kind == _PARK:
            return TaskStep[Int].parked()
        if kind == _YIELD:
            return TaskStep[Int].yielded()
        if kind == _DONE:
            return TaskStep[Int].done(self.steps)
        return TaskStep[Int].error("step failed")

    def __deinit__(deinit self):
        _raise(self.probe[].dropped[])


def _script(*kinds: Int) -> List[Int]:
    var out = List[Int]()
    for k in kinds:
        out.append(k)
    return out^


comptime _NO_HOLD: Int = -1


# -----------------------------------------------------------------------------
# What the worker thread does.
# -----------------------------------------------------------------------------


struct _RunTask(SpawnableTask):
    """Runs a queued task on the worker thread, then runs again every
    `Notified` the run hands back, as a queue would. Returns how many times
    the task was put back on the queue."""

    comptime T = Int

    var queued: Optional[Notified[_Scripted]]

    def __init__(out self, var queued: Notified[_Scripted]):
        self.queued = Optional[Notified[_Scripted]](queued^)

    def run(mut self) raises -> Int:
        var requeued = 0
        var next = self.queued.take().run()
        while next:
            requeued += 1
            next = next.take().run()
        return requeued


struct _WakeTask(SpawnableTask):
    """Waits until `released` reaches `gate`, then wakes the task once.
    Returns 1 when the wake handed back a `Notified` (the task went on a
    queue), else 0. The `Notified` is then dropped, which leaves the task's
    NOTIFIED bit set: a later wake still finds it queued."""

    comptime T = Int

    var task: TaskRef[_Scripted]
    var probe: ArcPointer[_Probe]
    var gate: Int32

    def __init__(
        out self,
        var task: TaskRef[_Scripted],
        probe: ArcPointer[_Probe],
        gate: Int32,
    ):
        self.task = task^
        self.probe = ArcPointer[_Probe](copy=probe)
        self.gate = gate

    def run(mut self) raises -> Int:
        _raise(self.probe[].entered[])
        _wait_until(self.probe[].released[], self.gate)
        if _queued(self.task.wake()):
            return 1
        return 0


def _queued(var n: Optional[Notified[_Scripted]]) -> Bool:
    """Whether a transition handed back a queue reference. The reference is
    dropped here; the task's NOTIFIED bit stays set."""
    if n:
        return True
    return False


def _has_outcome(var o: Optional[TaskOutcome[Int]]) -> Bool:
    if o:
        return True
    return False


def _take_queued(var n: Optional[Notified[_Scripted]]) -> Notified[_Scripted]:
    """The queue reference a transition handed back; aborts the test when it
    handed back none."""
    return n.take()


def _outcome(mut task: TaskRef[_Scripted]) -> TaskOutcome[Int]:
    """The outcome of a complete task; aborts the test when there is none."""
    var o = task.take_outcome()
    return o.take()


def _done_value(mut task: TaskRef[_Scripted]) -> Int:
    """The value of a task that completed DONE."""
    var o = _outcome(task)
    return o.take_value()


def _noop_sink() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


def _start_one_worker(mut rt: PerCoreAsyncRuntime[NoopSink]) raises:
    """Attach one worker thread to `rt` and start it. The runtime is started
    where it lives: its worker thread holds parts of it, so it is not moved
    after `start`. The worker uses the platform's reactor: a worker that
    parks waits in it, and only a real reactor carries the wake that a spawn
    sends (the mock reactor has no wake channel)."""
    comptime backend = (
        BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    )
    rt.attach_workers(1, _noop_sink, backend)
    rt.start()


def _new_task(
    probe: ArcPointer[_Probe], var script: List[Int], hold_at: Int
) -> TaskRef[_Scripted]:
    return TaskRef[_Scripted].new(_Scripted(probe, script^, hold_at))


# -----------------------------------------------------------------------------
# The tests of the design's table.
# -----------------------------------------------------------------------------


def test_task_state_wake_while_running_reschedules_once() raises:
    """Two wakes arrive while the step runs on the worker thread. Each sets
    NOTIFIED and hands back no queue reference; after the step parks, the
    task goes back on the queue exactly once, and its second step finishes
    it."""
    var probe = ArcPointer[_Probe](_Probe())
    var task = _new_task(probe, _script(_PARK, _DONE), hold_at=0)
    var first = task.wake()
    assert_true(Bool(first))
    assert_true(task.state().is_notified())

    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    _start_one_worker(rt)
    var handle = rt.spawner().spawn[_RunTask](_RunTask(first.take()))
    _wait_until(probe[].entered[], Int32(1))
    # Read everything while the step is held, and assert after the release:
    # a failed assert here would leave the worker held and the test hung.
    var running = task.state()
    var first_wake_queued = _queued(task.wake())
    var woken = task.state()
    var second_wake_queued = _queued(task.wake())
    var after_second = task.state()
    _raise(probe[].released[])
    var requeued = handle^.join()
    rt.shutdown()

    assert_true(running.is_running())
    assert_false(running.is_notified())
    assert_false(first_wake_queued)
    assert_true(woken.is_running())
    assert_true(woken.is_notified())
    assert_false(second_wake_queued)
    assert_equal(after_second.bits(), woken.bits())
    assert_equal(requeued, 1)
    assert_equal(probe[].entered[].load(), Int32(2))
    var done = task.state()
    assert_true(done.is_complete())
    assert_false(done.is_running())
    var outcome = _outcome(task)
    assert_equal(outcome.kind(), OUTCOME_DONE)
    assert_equal(outcome.take_value(), 2)


def test_task_state_double_wake_queues_once() raises:
    """Two wakes of an idle task, from one thread and then from two threads
    (the worker and the test, in whichever order they come): exactly one
    hands back a queue reference, and the one run that follows parks the
    task without putting it back."""
    var probe = ArcPointer[_Probe](_Probe())
    var task = _new_task(probe, _script(_PARK, _DONE), hold_at=_NO_HOLD)
    var first = task.wake()
    assert_true(Bool(first))
    assert_false(_queued(task.wake()))
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    _start_one_worker(rt)
    var requeued = rt.spawner().spawn[_RunTask](_RunTask(first.take())).join()
    assert_equal(requeued, 0)
    assert_equal(probe[].entered[].load(), Int32(1))
    var parked = task.state()
    assert_false(parked.is_notified())
    assert_false(parked.is_running())
    assert_false(parked.is_complete())

    # The worker and the test thread each wake a new task, many times over.
    # The order is not forced; in either order one wake queues the task and
    # the other does not.
    var rounds = 200
    var r = 0
    while r < rounds:
        var race_probe = ArcPointer[_Probe](_Probe())
        var raced = _new_task(race_probe, _script(_DONE), hold_at=_NO_HOLD)
        var handle = rt.spawner().spawn[_WakeTask](
            _WakeTask(raced.clone(), race_probe, gate=Int32(1))
        )
        _wait_until(race_probe[].entered[], Int32(1))
        _raise(race_probe[].released[])
        var mine = raced.wake()
        var theirs = handle^.join()
        var queued_here = 1 if Bool(mine) else 0
        assert_equal(queued_here + theirs, 1)
        assert_true(raced.state().is_notified())
        r += 1
    rt.shutdown()


def test_task_state_wake_after_complete_does_nothing() raises:
    """A task that finished, by DONE or by ERR, ignores a wake and a cancel:
    no queue reference, and the state word does not change."""
    var probe = ArcPointer[_Probe](_Probe())
    var done = _new_task(probe, _script(_DONE), hold_at=_NO_HOLD)
    var failed = _new_task(probe, _script(_ERR), hold_at=_NO_HOLD)
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    _start_one_worker(rt)
    var run_done = _RunTask(_take_queued(done.wake()))
    assert_equal(rt.spawner().spawn[_RunTask](run_done^).join(), 0)
    var run_failed = _RunTask(_take_queued(failed.wake()))
    assert_equal(rt.spawner().spawn[_RunTask](run_failed^).join(), 0)

    var done_bits = done.state().bits()
    assert_true(done.state().is_complete())
    assert_false(_queued(done.wake()))
    assert_false(_queued(done.cancel()))
    assert_equal(done.state().bits(), done_bits)
    assert_false(done.state().is_cancelled())

    var failed_bits = failed.state().bits()
    assert_true(failed.state().is_complete())
    assert_false(_queued(failed.wake()))
    assert_false(_queued(failed.cancel()))
    assert_equal(failed.state().bits(), failed_bits)

    # The wake from another thread is ignored too.
    var late = rt.spawner().spawn[_WakeTask](
        _WakeTask(done.clone(), probe, gate=Int32(0))
    ).join()
    rt.shutdown()
    assert_equal(late, 0)
    assert_equal(done.state().bits(), done_bits)

    var d = _outcome(done)
    assert_equal(d.kind(), OUTCOME_DONE)
    assert_equal(d.take_value(), 1)
    var f = _outcome(failed)
    assert_equal(f.kind(), OUTCOME_ERR)
    assert_equal(f.message(), "step failed")


# -----------------------------------------------------------------------------
# The other transitions: yield, park, cancel, and the last reference.
# -----------------------------------------------------------------------------


def test_task_state_new_task_is_idle_and_has_no_outcome() raises:
    """A new task has no flag set and no outcome until it completes."""
    var probe = ArcPointer[_Probe](_Probe())
    var task = _new_task(probe, _script(_DONE), hold_at=_NO_HOLD)
    var s = task.state()
    assert_equal(s.bits(), UInt64(0))
    assert_false(s.is_running())
    assert_false(s.is_notified())
    assert_false(s.is_complete())
    assert_false(s.is_cancelled())
    assert_false(_has_outcome(task.take_outcome()))


def test_task_state_yield_requeues_and_clears_running() raises:
    """A step that yields puts the task back on the queue at once, with
    NOTIFIED set and RUNNING clear; its next step runs."""
    var probe = ArcPointer[_Probe](_Probe())
    var task = _new_task(
        probe, _script(_YIELD, _YIELD, _DONE), hold_at=_NO_HOLD
    )
    var queued = _take_queued(task.wake())
    var again = queued^.run()
    assert_true(Bool(again))
    var s = task.state()
    assert_true(s.is_notified())
    assert_false(s.is_running())
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    _start_one_worker(rt)
    var requeued = rt.spawner().spawn[_RunTask](_RunTask(again.take())).join()
    rt.shutdown()
    assert_equal(requeued, 1)
    assert_equal(_done_value(task), 3)


def test_task_state_park_without_wake_leaves_task_idle() raises:
    """A step that parks with no wake leaves the task idle and off every
    queue; a later wake queues it again, and the run finishes it."""
    var probe = ArcPointer[_Probe](_Probe())
    var task = _new_task(probe, _script(_PARK, _PARK, _DONE), hold_at=_NO_HOLD)
    assert_false(_queued(_take_queued(task.wake()).run()))
    assert_equal(task.state().bits(), UInt64(0))
    assert_false(_queued(_take_queued(task.wake()).run()))
    assert_equal(task.state().bits(), UInt64(0))
    assert_false(_queued(_take_queued(task.wake()).run()))
    assert_true(task.state().is_complete())
    assert_equal(_done_value(task), 3)
    assert_false(_has_outcome(task.take_outcome()))


def test_task_state_cancel_of_idle_task_ends_it_without_a_step() raises:
    """Cancelling a parked task queues it; its next run completes it with
    the cancelled outcome and does not call its step."""
    var probe = ArcPointer[_Probe](_Probe())
    var task = _new_task(probe, _script(_PARK, _DONE), hold_at=_NO_HOLD)
    assert_false(_queued(_take_queued(task.wake()).run()))
    assert_equal(probe[].entered[].load(), Int32(1))

    var queued = task.cancel()
    assert_true(Bool(queued))
    var s = task.state()
    assert_true(s.is_cancelled())
    assert_true(s.is_notified())
    assert_false(_queued(task.cancel()))
    assert_false(_queued(task.wake()))

    assert_false(_queued(queued.take().run()))
    assert_equal(probe[].entered[].load(), Int32(1))
    var end = task.state()
    assert_true(end.is_complete())
    assert_true(end.is_cancelled())
    assert_false(end.is_running())
    assert_equal(_outcome(task).kind(), OUTCOME_CANCELLED)


def test_task_state_cancel_of_queued_task_adds_no_queue_reference() raises:
    """Cancelling a task that is already queued sets CANCELLED and hands
    back nothing; the queued run then ends it without a step."""
    var probe = ArcPointer[_Probe](_Probe())
    var task = _new_task(probe, _script(_DONE), hold_at=_NO_HOLD)
    var queued = task.wake()
    assert_false(_queued(task.cancel()))
    assert_true(task.state().is_cancelled())
    assert_false(_queued(queued.take().run()))
    assert_equal(probe[].entered[].load(), Int32(0))
    assert_equal(_outcome(task).kind(), OUTCOME_CANCELLED)


def test_task_state_cancel_while_running_ends_it_on_its_next_run() raises:
    """A cancel from the test thread while the step runs on the worker
    thread sets CANCELLED and NOTIFIED and hands back nothing. The step's
    PARKED puts the task back once, and that run ends it without a step."""
    var probe = ArcPointer[_Probe](_Probe())
    var task = _new_task(probe, _script(_PARK, _DONE), hold_at=0)
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    _start_one_worker(rt)
    var run = _RunTask(_take_queued(task.wake()))
    var handle = rt.spawner().spawn[_RunTask](run^)
    _wait_until(probe[].entered[], Int32(1))
    # Read while the step is held; assert after the release (a failed assert
    # here would leave the worker held).
    var cancel_queued = _queued(task.cancel())
    var s = task.state()
    _raise(probe[].released[])
    var requeued = handle^.join()
    rt.shutdown()
    assert_false(cancel_queued)
    assert_true(s.is_running())
    assert_true(s.is_cancelled())
    assert_true(s.is_notified())
    assert_equal(requeued, 1)
    assert_equal(probe[].entered[].load(), Int32(1))
    assert_equal(_outcome(task).kind(), OUTCOME_CANCELLED)


def test_task_state_done_step_wins_over_cancel_during_it() raises:
    """A cancel that comes while the final step runs does not discard the
    step's result: the task completes with DONE and its value. The state
    keeps CANCELLED: on a complete task the bit records that a cancel came,
    and the outcome says how the task ended."""
    var probe = ArcPointer[_Probe](_Probe())
    var task = _new_task(probe, _script(_DONE), hold_at=0)
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    _start_one_worker(rt)
    var run = _RunTask(_take_queued(task.wake()))
    var handle = rt.spawner().spawn[_RunTask](run^)
    _wait_until(probe[].entered[], Int32(1))
    var cancel_queued = _queued(task.cancel())
    _raise(probe[].released[])
    var requeued = handle^.join()
    rt.shutdown()
    assert_false(cancel_queued)
    assert_equal(requeued, 0)
    var end = task.state()
    assert_true(end.is_complete())
    assert_true(end.is_cancelled())
    assert_false(end.is_running())
    var outcome = _outcome(task)
    assert_equal(outcome.kind(), OUTCOME_DONE)
    assert_equal(outcome.take_value(), 1)


def test_task_state_body_is_dropped_once_with_the_last_reference() raises:
    """The cell outlives every reference but the last: dropping the
    `TaskRef` while the task is queued keeps the body; the run that
    completes it, as the last holder, drops it exactly once."""
    var probe = ArcPointer[_Probe](_Probe())
    var task = _new_task(probe, _script(_DONE), hold_at=_NO_HOLD)
    var other = task.clone()
    var queued = _take_queued(task.wake())
    _ = task^
    _ = other^
    assert_equal(probe[].dropped[].load(), Int32(0))
    assert_false(_queued(queued^.run()))
    assert_equal(probe[].dropped[].load(), Int32(1))


def main() raises:
    test_task_state_wake_while_running_reschedules_once()
    test_task_state_double_wake_queues_once()
    test_task_state_wake_after_complete_does_nothing()
    test_task_state_new_task_is_idle_and_has_no_outcome()
    test_task_state_yield_requeues_and_clears_running()
    test_task_state_park_without_wake_leaves_task_idle()
    test_task_state_cancel_of_idle_task_ends_it_without_a_step()
    test_task_state_cancel_of_queued_task_adds_no_queue_reference()
    test_task_state_cancel_while_running_ends_it_on_its_next_run()
    test_task_state_done_step_wins_over_cancel_during_it()
    test_task_state_body_is_dropped_once_with_the_last_reference()
    print("PASS async_rt.work_stealing task state")
