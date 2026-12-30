# =============================================================================
# async_rt.work_stealing.task_notify — a notify that tasks wait on
# =============================================================================
# docs/design/work_stealing_runtime.md, "Thread safety in Mojo": `Notify`
# blocks its thread in `wait_on_address`, which holds a worker. `TaskNotify`
# has tokio's `Notify` semantics, and each wait is a completion entry
# (waits.mojo):
#
#   var notify = TaskNotify(rt.reactor(), max_waiters=16)
#   var wait = notify.notified()        # in a step: queued from now on
#   if wait.poll(io) == WAIT_PENDING: return PARKED
#   notify.notify_one()                 # from any thread, or a task
#
#   notified        takes a completion entry and queues it at the back of
#                   the notify's waiters, a ring of `max_waiters` places made
#                   with the notify; a stored permit is taken instead, and
#                   the wait is ready at once.
#   notify_one      signals the first waiter, which it takes off the ring;
#                   with none queued, it stores one permit (at most one).
#   notify_waiters  signals every waiter queued now, and stores no permit.
#
# A wait that `notify_one` signalled (or that took the permit) and that is
# dropped before a poll saw it ready hands the notification on, as
# `notify_one` would: so a task cancelled while it was being woken loses no
# notification. A dropped wait that is still queued leaves the ring.
#
# The notify's lock guards the permit and the ring. A wait leaves the ring
# under it before its entry is freed, and a signal is given under it, so
# every entry on the ring is live when it is signalled.
# =============================================================================

from std.memory import ArcPointer

from sync import SpinMutex

from async_rt.work_stealing.shared_reactor import (
    READY_READ,
    READY_WRITE,
    SharedReactor,
    _Completion,
    _ReactorState,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.waits import (
    WAIT_DONE,
    WAIT_PENDING,
    WAIT_YIELD,
    WaiterLimitError,
    _Waiters,
    _check_max_waiters,
    _fire_entry,
    _ready_bits,
    _wake_driver_of,
)


# The bits a notify signals a wait with: READY_READ, ready; with READY_WRITE
# too, the wait holds a notification of `notify_one` (or the permit), which
# it hands on if it is dropped before a poll sees it.
comptime _BY_ONE: UInt64 = READY_READ | READY_WRITE


struct _NotifyState(Movable, Deinitable):
    var reactor: SharedReactor
    var lock: SpinMutex
    # Touched only under `lock`.
    var permit: Bool
    var waiters: _Waiters

    def __init__(out self, var reactor: SharedReactor, max_waiters: Int):
        self.reactor = reactor^
        self.lock = SpinMutex()
        self.permit = False
        self.waiters = _Waiters(max_waiters)


def _notify_one_locked(mut state: ArcPointer[_NotifyState]) -> Bool:
    """`notify_one` with the lock held. Returns whether the caller must
    write the driver's wake channel once it releases the lock."""
    if state[].waiters.is_empty():
        state[].permit = True
        return False
    var reactor = ArcPointer[_ReactorState](copy=state[].reactor._state)
    return state[].waiters.pop_fire(reactor, _BY_ONE)


struct TaskNotify(Movable):
    """A notify whose waits are tasks of a work-stealing runtime. `clone`
    makes another handle to the same notify; any thread may notify."""

    var _state: ArcPointer[_NotifyState]

    def __init__(out self, reactor: SharedReactor, *, max_waiters: Int) raises:
        """A notify on `reactor`, the shared reactor of the runtime whose
        tasks wait, with room for `max_waiters` waits at once. Raises for a
        `max_waiters` below 1."""
        _check_max_waiters(max_waiters)
        self._state = ArcPointer[_NotifyState](
            _NotifyState(reactor.clone(), max_waiters)
        )

    def __init__(out self, *, var state: ArcPointer[_NotifyState]):
        self._state = state^

    def clone(self) -> Self:
        return Self(state=ArcPointer[_NotifyState](copy=self._state))

    def notify_one(mut self):
        """Wake the first queued wait; with none, store one permit, which
        the next `notified` takes. Two calls with no wait store one."""
        self._state[].lock.lock()
        var wake = _notify_one_locked(self._state)
        self._state[].lock.unlock()
        if wake:
            _wake_driver_of(self._state[].reactor._state)

    def notify_waiters(mut self):
        """Wake every wait queued now. A wait made after this call is not
        woken by it, and no permit is stored."""
        var wake = False
        var reactor = ArcPointer[_ReactorState](copy=self._state[].reactor._state)
        self._state[].lock.lock()
        while not self._state[].waiters.is_empty():
            if self._state[].waiters.pop_fire(reactor, READY_READ):
                wake = True
        self._state[].lock.unlock()
        if wake:
            _wake_driver_of(self._state[].reactor._state)

    def notified(mut self) raises -> TaskNotified:
        """A wait for the next notification, queued now; poll it from a
        step. A stored permit is taken, and the wait is ready at once.

        Raises with `RegistrationLimitError`'s message when every entry of
        the reactor's table is in use, and with `WaiterLimitError`'s when
        `max_waiters` waits are queued; neither queues anything."""
        var entry = self._state[].reactor._take_completion()
        self._state[].lock.lock()
        if self._state[].permit:
            self._state[].permit = False
            # No waiter is in the entry yet, so this posts nothing.
            _ = _fire_entry(entry, _BY_ONE)
        elif not self._state[].waiters.push(entry.index(), entry.generation()):
            var limit = self._state[].waiters.capacity()
            self._state[].lock.unlock()
            raise Error(String(WaiterLimitError(limit)))
        self._state[].lock.unlock()
        return TaskNotified(entry^, ArcPointer[_NotifyState](copy=self._state))


struct TaskNotified(Movable):
    """One wait on a `TaskNotify`, from `notified` until it is dropped. It
    owns a completion entry of the shared reactor, which counts against
    `max_registrations`."""

    var _entry: _Completion
    var _state: ArcPointer[_NotifyState]
    var _done: Bool

    def __init__(out self, var entry: _Completion, var state: ArcPointer[_NotifyState]):
        self._entry = entry^
        self._state = state^
        self._done = False

    def __deinit__(deinit self):
        """Leave the ring if still queued; else hand on a notification of
        `notify_one` that no poll saw. The entry is freed after this."""
        if self._done:
            return
        self._state[].lock.lock()
        var wake = False
        if not self._state[].waiters.remove(
            self._entry.index(), self._entry.generation()
        ):
            if (_ready_bits(self._entry) & READY_WRITE) != UInt64(0):
                wake = _notify_one_locked(self._state)
        self._state[].lock.unlock()
        if wake:
            _wake_driver_of(self._state[].reactor._state)

    def op_id(self) -> Int64:
        """The op id of the wait's completion entry."""
        return self._entry.op_id()

    def poll(mut self, mut io: StepIo) -> UInt8:
        """WAIT_DONE once notified, spending one unit of the step's budget
        the first time (a later poll reports it again and spends nothing).
        WAIT_YIELD, without a look, when the budget is spent. Else
        WAIT_PENDING: the task `io` names waits in the entry, and the
        notification wakes it."""
        if self._done:
            return WAIT_DONE
        if not io._may_proceed():
            return WAIT_YIELD
        if not self._entry.is_ready() and self._entry.park(io._waiter):
            return WAIT_PENDING
        io._spend()
        self._done = True
        return WAIT_DONE
