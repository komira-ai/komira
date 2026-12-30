# =============================================================================
# async_rt.work_stealing.task_mutex — a mutex that tasks wait on
# =============================================================================
# docs/design/work_stealing_runtime.md, "Thread safety in Mojo": `AsyncMutex`
# blocks its thread in `wait_on_address`, which holds a worker. In
# `TaskMutex` a task that finds the lock held waits on a completion entry
# (waits.mojo) and its worker runs other tasks:
#
#   var mutex = TaskMutex[Int](rt.reactor(), 0, max_waiters=16)
#   var lock = mutex.lock()             # in a step: the lock, or a place
#   var got = lock.poll(io)             # in the queue
#   if got.kind() == WAIT_PENDING: return PARKED
#   var guard = got.take_value()        # held across steps if need be
#   guard.set_data(guard.data() + 1)    # dropping the guard unlocks
#
#   lock    a free lock is taken at once. A held one gets a completion entry
#           queued at the back of the mutex's waiters, a ring of
#           `max_waiters` places made with the mutex.
#   unlock  dropping the guard hands the lock to the first queued wait, which
#           it signals, and the lock stays held; with none queued the lock
#           is free. So the lock goes to the waits in the order they came,
#           and a `lock` while any wait is queued queues too.
#
# A wait that was handed the lock and is dropped before a poll saw it hands
# the lock on in the same way, so a task cancelled while it was being woken
# does not keep the lock. A dropped wait that is still queued leaves the
# ring.
#
# The mutex's lock (a spin lock) guards the ring and the held flag; the
# value is touched only by the holder of the guard. A wait leaves the ring
# under the spin lock before its entry is freed, and a signal is given
# under it, so every entry on the ring is live when it is signalled.
# =============================================================================

from std.memory import ArcPointer

from sync import SpinMutex

from async_rt.work_stealing.shared_reactor import (
    READY_READ,
    SharedReactor,
    _Completion,
    _ReactorState,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.waits import (
    WAIT_DONE,
    WAIT_PENDING,
    WAIT_YIELD,
    WaitPoll,
    WaiterLimitError,
    _Waiters,
    _check_max_waiters,
    _wake_driver_of,
)


struct _MutexState[
    T: Copyable & ImplicitlyCopyable & Movable & Deinitable
](Movable, Deinitable):
    var reactor: SharedReactor
    var lock: SpinMutex
    # Touched only under `lock`.
    var held: Bool
    var waiters: _Waiters
    # Touched only by the holder of the guard.
    var value: Self.T

    def __init__(
        out self, var reactor: SharedReactor, var value: Self.T, max_waiters: Int
    ):
        self.reactor = reactor^
        self.lock = SpinMutex()
        self.held = False
        self.waiters = _Waiters(max_waiters)
        self.value = value^


def _hand_on_locked[
    T: Copyable & ImplicitlyCopyable & Movable & Deinitable
](mut state: ArcPointer[_MutexState[T]]) -> Bool:
    """Give the held lock to the first queued wait, or free it when none is
    queued; with the spin lock held. Returns whether the caller must write
    the driver's wake channel once it releases the spin lock."""
    if state[].waiters.is_empty():
        state[].held = False
        return False
    var reactor = ArcPointer[_ReactorState](copy=state[].reactor._state)
    return state[].waiters.pop_fire(reactor, READY_READ)


def _unlock[
    T: Copyable & ImplicitlyCopyable & Movable & Deinitable
](mut state: ArcPointer[_MutexState[T]]):
    """Give up the held lock (`_hand_on_locked`)."""
    state[].lock.lock()
    var wake = _hand_on_locked(state)
    state[].lock.unlock()
    if wake:
        _wake_driver_of(state[].reactor._state)


struct TaskMutex[T: Copyable & ImplicitlyCopyable & Movable & Deinitable](
    Movable
):
    """A mutex over a value of type `T`, whose waits are tasks of a
    work-stealing runtime. `clone` makes another handle to the same
    mutex."""

    var _state: ArcPointer[_MutexState[Self.T]]

    def __init__(
        out self, reactor: SharedReactor, var value: Self.T, *, max_waiters: Int
    ) raises:
        """A free mutex over `value`, on `reactor`, the shared reactor of the
        runtime whose tasks wait, with room for `max_waiters` waits at once.
        Raises for a `max_waiters` below 1."""
        _check_max_waiters(max_waiters)
        self._state = ArcPointer[_MutexState[Self.T]](
            _MutexState[Self.T](reactor.clone(), value^, max_waiters)
        )

    def __init__(out self, *, var state: ArcPointer[_MutexState[Self.T]]):
        self._state = state^

    def clone(self) -> Self:
        return Self(state=ArcPointer[_MutexState[Self.T]](copy=self._state))

    def lock(mut self) raises -> TaskLock[Self.T]:
        """Ask for the lock: it is taken now if it is free, else the
        returned wait is queued; poll it from a step for the guard.

        Raises with `RegistrationLimitError`'s message when the lock is held
        and every entry of the reactor's table is in use, and with
        `WaiterLimitError`'s when `max_waiters` waits are queued; neither
        queues anything."""
        # A held lock needs an entry, which is taken outside the spin lock
        # (taking it takes the table's own lock), and the lock is looked at
        # again after: if it was freed meanwhile, it is taken, and the entry
        # is freed when it goes out of scope.
        var entry = Optional[_Completion]()
        while True:
            self._state[].lock.lock()
            if not self._state[].held:
                self._state[].held = True
                self._state[].lock.unlock()
                return TaskLock[Self.T](
                    ArcPointer[_MutexState[Self.T]](copy=self._state),
                    Optional[_Completion](),
                )
            if entry:
                if not self._state[].waiters.push(
                    entry.value().index(), entry.value().generation()
                ):
                    var limit = self._state[].waiters.capacity()
                    self._state[].lock.unlock()
                    raise Error(String(WaiterLimitError(limit)))
                self._state[].lock.unlock()
                return TaskLock[Self.T](
                    ArcPointer[_MutexState[Self.T]](copy=self._state), entry^
                )
            self._state[].lock.unlock()
            entry = Optional[_Completion](
                self._state[].reactor._take_completion()
            )


struct TaskLock[T: Copyable & ImplicitlyCopyable & Movable & Deinitable](
    Movable
):
    """One ask for a `TaskMutex`'s lock, from `lock` until it is dropped:
    the lock itself when it was free, else a queued wait that owns a
    completion entry of the shared reactor (counted against
    `max_registrations`). Its guard is given once."""

    var _state: ArcPointer[_MutexState[Self.T]]
    var _entry: Optional[_Completion]
    # The lock is this ask's: it was free, or it was handed over and a poll
    # saw it.
    var _owned: Bool
    # The guard was given out; the guard gives the lock up.
    var _given: Bool

    def __init__(
        out self,
        var state: ArcPointer[_MutexState[Self.T]],
        var entry: Optional[_Completion],
    ):
        self._owned = not entry
        self._given = False
        self._state = state^
        self._entry = entry^

    def __deinit__(deinit self):
        """Give the lock up if this ask holds it and no guard was given;
        else leave the ring if still queued, or hand on a lock that was
        handed over and that no poll saw. The entry is freed after this."""
        if self._given:
            return
        if self._owned:
            _unlock(self._state)
            return
        self._state[].lock.lock()
        var wake = False
        if not self._state[].waiters.remove(
            self._entry.value().index(), self._entry.value().generation()
        ):
            wake = _hand_on_locked(self._state)
        self._state[].lock.unlock()
        if wake:
            _wake_driver_of(self._state[].reactor._state)

    def poll(mut self, mut io: StepIo) -> WaitPoll[TaskMutexGuard[Self.T]]:
        """WAIT_DONE with the guard once the lock is this ask's, spending one
        unit of the step's budget; the guard is given once. WAIT_YIELD,
        without a look, when the budget is spent (a lock handed over stays
        this ask's). Else WAIT_PENDING: the task `io` names waits in the
        entry, and the unlock that hands it the lock wakes it."""
        if self._given:
            return WaitPoll[TaskMutexGuard[Self.T]](
                WAIT_DONE, Optional[TaskMutexGuard[Self.T]]()
            )
        if not io._may_proceed():
            return WaitPoll[TaskMutexGuard[Self.T]](
                WAIT_YIELD, Optional[TaskMutexGuard[Self.T]]()
            )
        if not self._owned:
            if not self._entry.value().is_ready() and self._entry.value().park(
                io._waiter
            ):
                return WaitPoll[TaskMutexGuard[Self.T]](
                    WAIT_PENDING, Optional[TaskMutexGuard[Self.T]]()
                )
            self._owned = True
        io._spend()
        self._given = True
        return WaitPoll[TaskMutexGuard[Self.T]](
            WAIT_DONE,
            Optional[TaskMutexGuard[Self.T]](
                TaskMutexGuard[Self.T](
                    ArcPointer[_MutexState[Self.T]](copy=self._state)
                )
            ),
        )


struct TaskMutexGuard[T: Copyable & ImplicitlyCopyable & Movable & Deinitable](
    Movable
):
    """The held lock of a `TaskMutex`: it reads and writes the value, and a
    task may hold it across its steps. Dropping it unlocks."""

    var _state: ArcPointer[_MutexState[Self.T]]

    def __init__(out self, var state: ArcPointer[_MutexState[Self.T]]):
        self._state = state^

    def __deinit__(deinit self):
        _unlock(self._state)

    def data(self) -> Self.T:
        """A copy of the value."""
        return self._state[].value

    def set_data(mut self, var value: Self.T):
        """Replace the value; the old one is dropped."""
        self._state[].value = value^
