# =============================================================================
# async_rt.work_stealing.task_cell — the task cell and StealableTask
# =============================================================================
# A work-stealing task (docs/design/work_stealing_runtime.md, "Tasks and the
# task state word") is a heap cell: a header with the state word
# (`task_state.mojo`), the body, a state machine whose `step` runs until the
# task parks, yields or finishes, and the join slot its outcome goes to.
#
# References. The cell is shared through `ArcPointer`; each reference of the
# design is one share, and the cell is freed with the last one:
#
#   TaskRef[T]    a plain reference: the spawner's, a waiter's, the join
#                 handle's. It wakes and cancels the task and reads its state.
#   Notified[T]   the queue reference. Only a transition that queues the task
#                 makes one (`TaskRef.wake`, `TaskRef.cancel`, or a run that
#                 hands the task back), and running it consumes it: it becomes
#                 the run reference for the length of the step. Holding a
#                 `Notified` is what "the task is in a queue" means.
#
# The two guarantees of the state word hold through these types: a task has at
# most one `Notified` at a time, and only the thread that consumed it runs the
# step. That is why the body and the join slot need no lock: the body is
# touched only by the runner, and the join slot is written by the runner before
# COMPLETE is published and read only after it.
#
# The body runs on whichever thread holds the `Notified`, so a task must keep
# no state of the thread. `StealableTask` states that; its rule on fields is
# below. A step is handed the `StepIo` of the worker that runs it
# (step_io.mojo): its cooperative budget, and the task's waiter token, which a
# runtime that keeps the task in a slot (task_slots.mojo) writes in the cell.
#
# A task spawned with `spawn_with_task_join` (task_join.mojo) keeps in its
# cell the route to its join: when it completes, its outcome moves there
# instead of staying in the join slot.
#
# The global queue is a list linked through the cells (`_TaskList`): each
# cell holds the queue reference of the task after it. A task is in at most
# one queue, so one link field is enough, and a push needs no storage.
# =============================================================================

from std.builtin.swap import swap
from std.memory import ArcPointer

from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_state import TaskState, TaskStateWord
from async_rt.work_stealing.waits import _JoinRoute


# -----------------------------------------------------------------------------
# What a step returns.
# -----------------------------------------------------------------------------


comptime TASK_STEP_PARKED: UInt8 = 0
comptime TASK_STEP_YIELDED: UInt8 = 1
comptime TASK_STEP_DONE: UInt8 = 2
comptime TASK_STEP_ERR: UInt8 = 3


struct TaskStep[T: Movable & Deinitable](Movable):
    """What one `step` of a task returns: PARKED (wait for a wake), YIELDED
    (run again after the other queued tasks), DONE with the task's value, or
    ERR with a message."""

    var _kind: UInt8
    var _value: Optional[Self.T]
    var _message: String

    def __init__(
        out self, kind: UInt8, var value: Optional[Self.T], var message: String
    ):
        self._kind = kind
        self._value = value^
        self._message = message^

    @staticmethod
    def parked() -> Self:
        return Self(TASK_STEP_PARKED, Optional[Self.T](), String())

    @staticmethod
    def yielded() -> Self:
        return Self(TASK_STEP_YIELDED, Optional[Self.T](), String())

    @staticmethod
    def done(var value: Self.T) -> Self:
        return Self(TASK_STEP_DONE, Optional[Self.T](value^), String())

    @staticmethod
    def error(var message: String) -> Self:
        return Self(TASK_STEP_ERR, Optional[Self.T](), message^)

    def kind(self) -> UInt8:
        """One of the `TASK_STEP_*` values."""
        return self._kind


# -----------------------------------------------------------------------------
# What the join slot holds once the task is complete.
# -----------------------------------------------------------------------------


comptime OUTCOME_DONE: UInt8 = 0
comptime OUTCOME_ERR: UInt8 = 1
comptime OUTCOME_CANCELLED: UInt8 = 2


struct TaskOutcome[T: Movable & Deinitable](Movable):
    """How a task ended: DONE with its value, ERR with the message its step
    returned, or CANCELLED (a run found it cancelled and ran no step)."""

    var _kind: UInt8
    var _value: Optional[Self.T]
    var _message: String

    def __init__(
        out self, kind: UInt8, var value: Optional[Self.T], var message: String
    ):
        self._kind = kind
        self._value = value^
        self._message = message^

    def kind(self) -> UInt8:
        """One of the `OUTCOME_*` values."""
        return self._kind

    def message(self) -> String:
        """The step's error message when the kind is ERR; else empty."""
        return self._message

    def take_value(mut self) -> Self.T:
        """The task's value. Only for the kind DONE, and only once."""
        return self._value.take()


# -----------------------------------------------------------------------------
# StealableTask
# -----------------------------------------------------------------------------


trait StealableTask(Movable, Deinitable):
    """A task that any worker may run, and whose next step may run on a
    different thread from its last.

    A type conforms only by stating it. Its rule, which the compiler cannot
    check: every field is a plain value (an integer, a `String`, a `List` of
    plain values); an owned heap value (`OwnedPointer[T]`) of a type that
    keeps this rule; a shared value whose shared part is atomic (an
    `ArcPointer` of atomics, a `CancellationToken` clone, the producer side of
    an `mpsc` channel); or an op id of the shared reactor, or the
    `Registration` that owns one, or a `SharedReactor` handle, or a
    `TaskReactor`; or a `BlockingPool` handle, or the `BlockingCall` a job's
    result comes through; or a wait on a completion entry and what it waits
    on: a `TaskJoin`, a `TaskSender` or `TaskReceiver`, a `TaskNotify` or
    `TaskNotified`, a `TaskMutex`, `TaskLock` or `TaskMutexGuard`. It holds
    no
    `UnsafePointer` or `Pointer` borrow, no worker id or reactor address, no
    `Reactor`, and no per-thread pool."""

    comptime Output: Movable & Deinitable

    def step(mut self, mut io: StepIo) -> TaskStep[Self.Output]:
        """Run until the task parks, yields or finishes. `io` carries the
        step's budget: an operation of the shared reactor that reports
        IO_YIELD means the step returns YIELDED. A step may run again with
        nothing new to find (a wake can come while it runs); it then tries
        its operations again."""
        ...


# -----------------------------------------------------------------------------
# The cell and its references.
# -----------------------------------------------------------------------------


struct _TaskCell[T: StealableTask](Movable, Deinitable):
    var state: TaskStateWord
    var body: Self.T
    # The join slot. Written once, by the thread that completes the task,
    # before COMPLETE is published; taken only after COMPLETE is read.
    var outcome: Optional[TaskOutcome[Self.T.Output]]
    # The next task of the `_TaskList` this task is in, if any. Touched only
    # by the holder of that list (under the global queue's lock, or by the
    # one thread that builds a batch), and empty when the task is in no list.
    var queue_next: Optional[Notified[Self.T]]
    # When the task was last put on a queue, in monotonic nanoseconds; the
    # runtime's ready-wait histogram reads it when a worker takes the task.
    # Written and read only by the holder of the task's queue reference.
    var queued_at_ns: UInt64
    # The task's waiter token (task_slots.mojo), 0 when no runtime holds it
    # in a slot. Written once, before the task is first queued.
    var waiter: UInt64
    # The route to the task's `TaskJoin`, if it has one. Written once,
    # before the task is first queued; used by the thread that completes it.
    var join_route: Optional[_JoinRoute[TaskOutcome[Self.T.Output]]]

    def __init__(out self, var body: Self.T):
        self.state = TaskStateWord()
        self.body = body^
        self.outcome = Optional[TaskOutcome[Self.T.Output]]()
        self.queue_next = Optional[Notified[Self.T]]()
        self.queued_at_ns = UInt64(0)
        self.waiter = UInt64(0)
        self.join_route = Optional[_JoinRoute[TaskOutcome[Self.T.Output]]]()

    def __deinit__(deinit self):
        # A cell is freed only when no list links to it, and a list unlinks
        # a task before it drops it, so `queue_next` is empty here.
        _ = self.queue_next^


struct TaskRef[T: StealableTask](Movable, Deinitable):
    """A reference to a task: it wakes and cancels the task and reads its
    state. `clone` makes another; the task's cell is freed when its last
    reference, of either kind, is dropped."""

    var _cell: ArcPointer[_TaskCell[Self.T]]

    def __init__(out self, var cell: ArcPointer[_TaskCell[Self.T]]):
        self._cell = cell^

    @staticmethod
    def new(var body: Self.T) -> Self:
        """A new task holding `body`, idle and on no queue. Its first `wake`
        queues it."""
        return Self(ArcPointer[_TaskCell[Self.T]](_TaskCell[Self.T](body^)))

    def clone(self) -> Self:
        return Self(ArcPointer[_TaskCell[Self.T]](copy=self._cell))

    def state(self) -> TaskState:
        return self._cell[].state.load()

    def wake(mut self) -> Optional[Notified[Self.T]]:
        """Wake the task. Returns its queue reference when the caller must put
        it on a queue (or run it): the task was idle. Returns nothing when it
        is queued already, when it is running (the runner requeues it after
        the step), or when it is complete."""
        if self._cell[].state.wake():
            return Optional[Notified[Self.T]](self._notified())
        return Optional[Notified[Self.T]]()

    def cancel(mut self) -> Optional[Notified[Self.T]]:
        """Cancel the task: its next run ends it without a step, with the
        outcome CANCELLED. Wakes it as `wake` does, so the run comes; returns
        a queue reference on the same terms. A complete task is left as it
        is."""
        if self._cell[].state.cancel():
            return Optional[Notified[Self.T]](self._notified())
        return Optional[Notified[Self.T]]()

    def take_outcome(mut self) -> Optional[TaskOutcome[Self.T.Output]]:
        """The task's outcome, once it is complete; nothing before that. The
        outcome is moved out, so it is given once: one holder takes it (the
        join handle, when the runtime has one)."""
        if not self._cell[].state.load().is_complete():
            return Optional[TaskOutcome[Self.T.Output]]()
        return self._take_slot()

    def _set_waiter(mut self, token: UInt64):
        """Record the task's waiter token; before its first wake."""
        self._cell[].waiter = token

    def _set_join_route(
        mut self, var route: _JoinRoute[TaskOutcome[Self.T.Output]]
    ):
        """Record the route to the task's `TaskJoin`; before its first
        wake."""
        self._cell[].join_route = Optional[
            _JoinRoute[TaskOutcome[Self.T.Output]]
        ](route^)

    def _take_slot(mut self) -> Optional[TaskOutcome[Self.T.Output]]:
        var slot = Optional[TaskOutcome[Self.T.Output]]()
        swap(slot, self._cell[].outcome)
        return slot^

    def _notified(self) -> Notified[Self.T]:
        return Notified[Self.T](ArcPointer[_TaskCell[Self.T]](copy=self._cell))


struct Notified[T: StealableTask](Movable, Deinitable):
    """The queue reference of a task. Running it consumes it.

    It is made only by `TaskRef.wake`, `TaskRef.cancel` and `run` (its
    constructor takes the private cell type). Whoever gets one must run it
    or put it on a queue: dropping it leaves the task NOTIFIED with no queue
    holding it, and no later wake queues it again."""

    var _cell: ArcPointer[_TaskCell[Self.T]]

    def __init__(out self, var cell: ArcPointer[_TaskCell[Self.T]]):
        self._cell = cell^

    def run(var self) -> Optional[Notified[Self.T]]:
        """Run the task's next step on this thread, then apply the transition
        its result asks for. Returns the queue reference again when the task
        must go back on a queue: the step yielded, or it parked and a wake
        came while it ran. Returns nothing when the task parked with no wake
        (the run reference is dropped) or completed.

        A task found cancelled completes with the outcome CANCELLED and runs
        no step. The step gets a full budget and no waiter token: a park
        through it leaves no waiter."""
        var io = StepIo()
        var ran = self^._run(io)
        var finished = ran.take_finished()
        if finished:
            finished.take()._publish_complete()
        return ran.take_again()

    def _run(var self, mut io: StepIo) -> _Ran[Self.T]:
        """`run`, except that a run that ends the task stores its outcome
        and hands the task back in `_Ran.finished` without setting COMPLETE:
        the runtime first counts the task gone (`live_tasks`), then
        publishes COMPLETE with `_publish_complete`, so a join that returns
        never sees a count that still holds its task. `io` is refilled for
        this step and names the task's waiter token."""
        var started = self._cell[].state.start_run()
        if started.is_cancelled():
            self._store_outcome(
                TaskOutcome[Self.T.Output](
                    OUTCOME_CANCELLED, Optional[Self.T.Output](), String()
                )
            )
            return _Ran[Self.T].completed(self^)
        io._begin(self._cell[].waiter)
        var result = self._cell[].body.step(io)
        var kind = result.kind()
        if kind == TASK_STEP_PARKED:
            if self._cell[].state.to_idle():
                return _Ran[Self.T].requeue(self^)
            return _Ran[Self.T].idle()
        if kind == TASK_STEP_YIELDED:
            self._cell[].state.to_yield()
            return _Ran[Self.T].requeue(self^)
        if kind == TASK_STEP_DONE:
            self._store_outcome(
                TaskOutcome[Self.T.Output](
                    OUTCOME_DONE,
                    Optional[Self.T.Output](result._value.take()),
                    String(),
                )
            )
            return _Ran[Self.T].completed(self^)
        self._store_outcome(
            TaskOutcome[Self.T.Output](
                OUTCOME_ERR, Optional[Self.T.Output](), String(result._message)
            )
        )
        return _Ran[Self.T].completed(self^)

    def _cancel_queued(var self) -> _Ran[Self.T]:
        """End a queued task without a step: mark it cancelled (it stays
        NOTIFIED, so no second queue reference is made), then run it, which
        completes it CANCELLED. For a runtime that shuts down with the task
        still in a queue."""
        _ = self._cell[].state.cancel()
        var io = StepIo()
        return self^._run(io)

    def _waiter(self) -> UInt64:
        """The task's waiter token (`TaskRef._set_waiter`)."""
        return self._cell[].waiter

    def _queued_at(self) -> UInt64:
        """When the task was put on the queue it came from (`_mark_queued`)."""
        return self._cell[].queued_at_ns

    def _mark_queued(mut self, now_ns: UInt64):
        """Record that the task goes on a queue at `now_ns`."""
        self._cell[].queued_at_ns = now_ns

    def _store_outcome(mut self, var outcome: TaskOutcome[Self.T.Output]):
        """Write the outcome to the join slot. COMPLETE is set later, by
        `_publish_complete`, so a thread that reads COMPLETE finds the slot
        filled."""
        self._cell[].outcome = Optional[TaskOutcome[Self.T.Output]](outcome^)

    def _deliver_join(mut self):
        """Move the stored outcome to the task's `TaskJoin`, if it has one,
        and signal the join; for the thread that completes the task."""
        if not self._cell[].join_route:
            return
        var outcome = Optional[TaskOutcome[Self.T.Output]]()
        swap(outcome, self._cell[].outcome)
        # The runner stored the outcome before the task came here.
        self._cell[].join_route.value().deliver(outcome.take())

    def _publish_complete(var self):
        """Set COMPLETE on a task whose outcome is stored; joins may then
        take it."""
        self._cell[].state.complete()


struct _Ran[T: StealableTask](Movable, Deinitable):
    """What `Notified._run` did: the queue reference again when the task must
    go back on a queue, or the task whose outcome is stored and whose
    COMPLETE is still to be published."""

    var again: Optional[Notified[Self.T]]
    var finished: Optional[Notified[Self.T]]

    def __init__(
        out self,
        var again: Optional[Notified[Self.T]],
        var finished: Optional[Notified[Self.T]],
    ):
        self.again = again^
        self.finished = finished^

    @staticmethod
    def requeue(var task: Notified[Self.T]) -> Self:
        return Self(
            Optional[Notified[Self.T]](task^), Optional[Notified[Self.T]]()
        )

    @staticmethod
    def idle() -> Self:
        return Self(Optional[Notified[Self.T]](), Optional[Notified[Self.T]]())

    @staticmethod
    def completed(var task: Notified[Self.T]) -> Self:
        return Self(
            Optional[Notified[Self.T]](), Optional[Notified[Self.T]](task^)
        )

    def take_finished(mut self) -> Optional[Notified[Self.T]]:
        var out = Optional[Notified[Self.T]]()
        swap(out, self.finished)
        return out^

    def take_again(mut self) -> Optional[Notified[Self.T]]:
        var out = Optional[Notified[Self.T]]()
        swap(out, self.again)
        return out^


# -----------------------------------------------------------------------------
# A list of queued tasks, linked through their cells.
# -----------------------------------------------------------------------------


struct _TaskList[T: StealableTask](Movable, Deinitable):
    """Queue references in FIFO order, linked through `_TaskCell.queue_next`.

    The head is the first task's queue reference, and each cell holds the
    next one, so the list owns every task in it. `_tail` is one more share of
    the last cell, so a push links in without a walk. The list is not
    thread-safe: the global queue holds it under its lock, and a batch is
    built by one thread before it is handed over."""

    var _head: Optional[Notified[Self.T]]
    var _tail: Optional[ArcPointer[_TaskCell[Self.T]]]
    var _len: Int

    def __init__(out self):
        self._head = Optional[Notified[Self.T]]()
        self._tail = Optional[ArcPointer[_TaskCell[Self.T]]]()
        self._len = 0

    def __deinit__(deinit self):
        """Drop the tasks one link at a time: dropping the head with its
        links still in place would drop the cells recursively, as deep as
        the list is long."""
        var next = self._head^
        while next:
            var task = next.take()
            swap(next, task._cell[].queue_next)
            _ = task^
        _ = self._tail^

    def len(self) -> Int:
        return self._len

    def push_back(mut self, var task: Notified[Self.T]):
        var cell = ArcPointer[_TaskCell[Self.T]](copy=task._cell)
        if self._tail:
            self._tail.value()[].queue_next = Optional[Notified[Self.T]](
                task^
            )
        else:
            self._head = Optional[Notified[Self.T]](task^)
        self._tail = Optional[ArcPointer[_TaskCell[Self.T]]](cell^)
        self._len += 1

    def pop_front(mut self) -> Optional[Notified[Self.T]]:
        if not self._head:
            return Optional[Notified[Self.T]]()
        var task = self._head.take()
        swap(self._head, task._cell[].queue_next)
        self._len -= 1
        if not self._head:
            self._tail = Optional[ArcPointer[_TaskCell[Self.T]]]()
        return Optional[Notified[Self.T]](task^)

    def append(mut self, mut other: Self):
        """Move every task of `other` to the back of this list, in order;
        `other` is left empty."""
        if not other._head:
            return
        if self._tail:
            swap(self._tail.value()[].queue_next, other._head)
        else:
            swap(self._head, other._head)
        swap(self._tail, other._tail)
        other._tail = Optional[ArcPointer[_TaskCell[Self.T]]]()
        self._len += other._len
        other._len = 0
