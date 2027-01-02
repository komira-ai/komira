# =============================================================================
# async_rt.work_stealing.task_join — a join that a task waits on
# =============================================================================
# docs/design/work_stealing_runtime.md, "Thread safety in Mojo": a
# `WorkStealingJoinHandle.join` blocks its thread, so it is for threads
# outside the runtime. Inside a task, a join waits on a completion entry
# (waits.mojo).
#
#   var join = rt.spawn_with_task_join(Child(...))  # a TaskJoin, no handle
#   var parent = rt.spawn(Parent(join^))            # the parent holds it
#   var got = join.poll(io)                         # in the parent's step
#
# `WorkStealingRuntime.spawn_with_task_join` takes a completion entry and
# spawns the task with a route to it in its cell, before the task is first
# queued, so no completion can race the route. When the task completes, the
# thread that completes it (runtime.mojo, `_task_completed` in worker.mojo)
# moves the outcome to the slot the join shares and signals the entry. The
# task that waits is woken, and its poll takes the outcome.
#
# A `TaskJoin` names its task by the task's outcome type only, not its body
# type, so a body may hold the join of a task of its own type. Dropping it
# frees the entry; the task runs on to its end, and its outcome is dropped.
# =============================================================================

from std.builtin.swap import swap
from std.memory import ArcPointer

from async_rt.work_stealing.shared_reactor import _Completion
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import TaskOutcome
from async_rt.work_stealing.waits import (
    WAIT_DONE,
    WAIT_PENDING,
    WAIT_YIELD,
    WaitPoll,
    _ValueSlot,
)


struct TaskJoin[O: Movable & Deinitable](Movable):
    """The join of a task spawned with `spawn_with_task_join`, for a task to
    hold in its body and poll from its steps. It owns a completion entry of
    the shared reactor, which counts against `max_registrations` until it is
    dropped."""

    var _entry: _Completion
    var _slot: ArcPointer[_ValueSlot[TaskOutcome[Self.O]]]

    def __init__(
        out self,
        var entry: _Completion,
        var slot: ArcPointer[_ValueSlot[TaskOutcome[Self.O]]],
    ):
        self._entry = entry^
        self._slot = slot^

    def op_id(self) -> Int64:
        """The op id of the join's completion entry."""
        return self._entry.op_id()

    def is_finished(self) -> Bool:
        """Whether the task is complete and its outcome is here."""
        return self._entry.is_ready()

    def poll(mut self, mut io: StepIo) -> WaitPoll[TaskOutcome[Self.O]]:
        """WAIT_DONE with the task's outcome (DONE, ERR or CANCELLED) once
        it is complete, spending one unit of the step's budget; the outcome
        is given once. WAIT_YIELD, without a look, when the budget is spent.
        Else WAIT_PENDING: the task `io` names waits in the entry, and the
        completion wakes it."""
        if not io._may_proceed():
            return WaitPoll[TaskOutcome[Self.O]](
                WAIT_YIELD, Optional[TaskOutcome[Self.O]]()
            )
        if not self._entry.is_ready() and self._entry.park(io._waiter):
            return WaitPoll[TaskOutcome[Self.O]](
                WAIT_PENDING, Optional[TaskOutcome[Self.O]]()
            )
        io._spend()
        var outcome = Optional[TaskOutcome[Self.O]]()
        swap(outcome, self._slot[].value)
        return WaitPoll[TaskOutcome[Self.O]](WAIT_DONE, outcome^)
