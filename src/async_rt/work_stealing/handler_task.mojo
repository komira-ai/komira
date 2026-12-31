# =============================================================================
# async_rt.work_stealing.handler_task — SuspendableHandler frames as
# stealable tasks
# =============================================================================
# docs/design/work_stealing_runtime.md, "Thread safety in Mojo". A
# `SuspendableHandler` (runtime/suspendable_handler.mojo) is a state machine
# whose `step` is handed its reactor each time and holds no borrow of it
# between steps. `HandlerTask[H]` runs one as a `StealableTask`, so any worker
# of `WorkStealingRuntime` may run each of its steps.
#
# The handle. A handler registers its waits through a `ReactorHandle`
# (reactor/reactor_handle.mojo) and returns PARKED with the op id of one of
# them. On the per-core runtime that handle is the worker's `Reactor`. Here it
# is the task's `TaskReactor`: a share of the runtime's shared reactor, and
# the `Registration`s and `Timer`s the handler made through it, by op id. The
# task owns them, so a task that ends, or is cancelled and dropped, frees every
# entry it held. Each holds an entry of the shared reactor's registration
# table, so a task holds at most `max_registrations` of them; past that a
# registration raises `RegistrationLimitError`'s message to the handler.
#
# Parking. After a step that returns PARKED(op id), the task leaves its waiter
# token in that entry's waiter field, as the steps of any work-stealing task
# do (shared_reactor.mojo, "The cross-worker protocol for parking"):
#
#   read   `Registration.park_read`, against the readiness tick the handle
#          read when the step began, or when the handler registered the
#          descriptor if it did so in this step. An edge that came since then
#          (during the handler's read, or between its EAGAIN and the park)
#          has moved the tick: the park refuses and the task yields, so its
#          next step reads again. No edge is lost.
#   timer  `Timer.park`: a timer that has fired refuses, and the task yields.
#
# A step that parks on an op id its handle does not hold could never be woken,
# so the task ends with ERR instead, naming the op id.
#
# What else a handler step returns becomes the task's step: DONE gives the
# response as the task's value; ERR, a raise, EMIT (a streaming chunk, which
# the per-core driver does not run either) and an unknown kind end the task
# with ERR and a message.
# =============================================================================

from clock.clock import now_ns

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor_handle import ReactorHandle
from async_rt.runtime.suspendable_handler import (
    HandlerStepResult,
    SuspendableHandler,
)
from async_rt.work_stealing.shared_reactor import (
    IO_WOULD_BLOCK,
    IoAttempt,
    Registration,
    SharedReactor,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    StealableTask,
    TaskStep,
)
from async_rt.work_stealing.timers import (
    NO_TIMER,
    Timer,
)


# What `TaskReactor._park` did.
comptime _PARKED: UInt8 = 0  # the waiter token is in the entry
comptime _REFUSED: UInt8 = 1  # an edge came, or the timer fired: run again
comptime _NOT_HELD: UInt8 = 2  # the handle holds no wait under the op id


def _deadline(now: Int64, delay_ns: Int64) -> Int64:
    """The deadline `delay_ns` after `now` on the timer wheel's clock: `now`
    for a delay that is not positive, and short of `NO_TIMER`, which means no
    timer, for one too long to add."""
    if delay_ns <= Int64(0):
        return now
    if delay_ns >= NO_TIMER - now:
        return NO_TIMER - 1
    return now + delay_ns


struct _Wait(Movable):
    """One registration or one timer of a `TaskReactor`, under its op id."""

    var op_id: Int64
    var read: Optional[Registration]
    var timer: Optional[Timer]
    # The readiness tick of the registration when the step began, or when it
    # was registered in this step; 0 for a timer.
    var seen_tick: UInt16

    def __init__(
        out self,
        op_id: Int64,
        var read: Optional[Registration],
        var timer: Optional[Timer],
        seen_tick: UInt16,
    ):
        self.op_id = op_id
        self.read = read^
        self.timer = timer^
        self.seen_tick = seen_tick


struct TaskReactor(Movable, ReactorHandle):
    """The `ReactorHandle` a `HandlerTask` hands its handler: a share of the
    work-stealing runtime's shared reactor, and the registrations and timers
    the handler made through it, which it frees when it is dropped.

    `register_read` takes a `Registration` of the shared reactor (an entry
    of its table, the descriptor edge-triggered in its set), and
    `register_timer` a `Timer` on its timer wheel. The op ids they return are
    those of the entries."""

    comptime Sink = NoopSink

    var _reactor: SharedReactor
    var _waits: List[_Wait]

    def __init__(out self, reactor: SharedReactor):
        self._reactor = reactor.clone()
        self._waits = List[_Wait]()

    def register_read(mut self, fd: Int32) raises -> Int64:
        """Register `fd` for read readiness (`SharedReactor.register`) and
        return the op id to park on. Raises with `RegistrationLimitError`'s
        message when the table is full, and when the kernel refuses `fd`;
        neither takes an entry."""
        var reg = self._reactor.register(fd)
        var op_id = reg.op_id()
        var tick = reg._tick()
        self._waits.append(
            _Wait(op_id, Optional[Registration](reg^), Optional[Timer](), tick)
        )
        return op_id

    def register_timer(mut self, deadline_ns: Int64) raises -> Int64:
        """Set a timer on the shared reactor's timer wheel that fires
        `deadline_ns` nanoseconds from now (at the driver's next turn when it
        is not positive), and return the op id to park on. Raises with
        `RegistrationLimitError`'s message when the table is full."""
        var timer = Timer(
            self._reactor, deadline_ns=_deadline(Int64(now_ns()), deadline_ns)
        )
        var op_id = timer.op_id()
        self._waits.append(
            _Wait(
                op_id, Optional[Registration](), Optional[Timer](timer^), UInt16(0)
            )
        )
        return op_id

    def deregister(mut self, op_id: Int64) raises:
        """Drop the registration or timer of `op_id`, which frees its entry
        (a registration's descriptor leaves the set first: close it only
        after this). An op id this handle does not hold is left alone."""
        var i = self._find(op_id)
        if i >= 0:
            _ = self._waits.pop(i)

    def _find(self, op_id: Int64) -> Int:
        for i in range(len(self._waits)):
            if self._waits[i].op_id == op_id:
                return i
        return -1

    def _begin_step(mut self):
        """Read the readiness tick of each registration, before the handler's
        step tries its reads."""
        for i in range(len(self._waits)):
            if self._waits[i].read:
                self._waits[i].seen_tick = self._waits[i].read.value()._tick()

    def _park(mut self, op_id: Int64, mut io: StepIo) -> UInt8:
        """Leave the running task, named by `io`, in the waiter field of the
        wait under `op_id`: `_PARKED`, or `_REFUSED` when an edge came since
        the step began (or the timer fired), or `_NOT_HELD`."""
        var i = self._find(op_id)
        if i < 0:
            return _NOT_HELD
        if self._waits[i].read:
            var attempt = IoAttempt(
                IO_WOULD_BLOCK, Int64(0), self._waits[i].seen_tick
            )
            if self._waits[i].read.value().park_read(io, attempt):
                return _PARKED
            return _REFUSED
        if self._waits[i].timer.value().park(io):
            return _PARKED
        return _REFUSED


struct HandlerTask[H: SuspendableHandler](StealableTask):
    """A `SuspendableHandler` run as a work-stealing task: each step of the
    task is one step of the handler, with the task's `TaskReactor` as its
    reactor, and the task's value is the handler's response.

    `H` keeps `StealableTask`'s rule on fields (task_cell.mojo): it is handed
    its reactor on each step, and holds no thread state between steps. A
    handler that reaches the per-core `Reactor` (`per_core_reactor`) does not
    compile as one."""

    comptime Output = Self.H.Resp

    var _handler: Self.H
    var _reactor: TaskReactor

    def __init__(out self, var handler: Self.H, reactor: SharedReactor):
        """A task that runs `handler`, its waits on `reactor`, the shared
        reactor of the runtime that runs it (`WorkStealingRuntime.reactor`)."""
        self._handler = handler^
        self._reactor = TaskReactor(reactor)

    def step(mut self, mut io: StepIo) -> TaskStep[Self.Output]:
        self._reactor._begin_step()
        try:
            var result = self._handler.step(self._reactor)
            return self._task_step(result^, io)
        except e:
            return TaskStep[Self.Output].error(String(e))

    def _task_step(
        mut self, var result: HandlerStepResult[Self.H.Resp], mut io: StepIo
    ) -> TaskStep[Self.Output]:
        """The task's step for what the handler's step returned."""
        if result.is_parked():
            var parked = self._reactor._park(result.op_id(), io)
            if parked == _PARKED:
                return TaskStep[Self.Output].parked()
            if parked == _REFUSED:
                return TaskStep[Self.Output].yielded()
            return TaskStep[Self.Output].error(
                String("work-stealing runtime: a handler parked on op id ")
                + String(result.op_id())
                + String(", which it did not register through its reactor handle")
            )
        if result.is_done():
            return TaskStep[Self.Output].done(result.take_response())
        if result.is_error():
            return TaskStep[Self.Output].error(result.err_text())
        if result.is_emit():
            return TaskStep[Self.Output].error(
                String("work-stealing runtime: a handler task does not run EMIT")
            )
        return TaskStep[Self.Output].error(
            String("work-stealing runtime: a handler step returned the kind ")
            + String(Int(result._kind))
        )
