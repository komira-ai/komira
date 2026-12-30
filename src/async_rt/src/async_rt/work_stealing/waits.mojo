# =============================================================================
# async_rt.work_stealing.waits — waits on a completion entry
# =============================================================================
# docs/design/work_stealing_runtime.md, "The registration table": a wait with
# no descriptor (a join, a channel receive, a notify, a lock) uses a
# completion entry of the shared reactor as a stand-in for tokio's `Waker`.
# The waiting task owns the entry and leaves its waiter token in the entry's
# read waiter field; a producer, on any thread, signals the entry. This
# module holds what the four waits share (task_join.mojo, task_channel.mojo,
# task_notify.mojo, task_mutex.mojo):
#
#   signal  `_Signal.fire` gives the entry an event: with one
#           compare-and-swap that checks the generation and the ACTIVE state,
#           it adds the ready bits and one more tick. A signal for an entry
#           that was freed (and perhaps taken again) does nothing. If the
#           entry then has a waiter, the signal posts the entry.
#   post    the producer may not be a worker, and it knows no task type, so
#           it cannot wake the task itself. It puts the entry's index on the
#           reactor's posted list (shared_reactor.mojo), at most once until a
#           drain takes it (the entry's posted flag), so the list never holds
#           more than `max_registrations` indices. A post that finds the list
#           empty writes the driver's wake channel.
#   drain   `_drain_posted` takes every posted index, clears its flag, and
#           moves the token of its read waiter to the caller, who wakes the
#           task. A worker drains after each step, so a wake from a step goes
#           on that worker's ring; each turn of the driver drains after its
#           poll, so a wake from outside the workers reaches a task while
#           every worker is parked.
#   park    the waiter stores its token, then looks again. A one-shot wait (a
#           join, a notify, a lock) looks at the ready bit
#           (`_Completion.park`). A channel receive clears the ready bit only
#           if the tick is still the one it read before it looked at the
#           channel (`_park_after`), as a descriptor read does. A signal sets
#           its bits before it reads the waiter field, so either the park sees
#           the bits or the signal sees the token.
#
# An entry stays on the list, flagged, if it is freed before a drain, and it
# may be taken again meanwhile: the drain then takes the token of whatever
# task waits in it now. That task runs a step with nothing new, looks again
# and parks again, as after any wake that comes while nothing is ready
# (`StealableTask.step`).
#
# A post that finds the list empty is the one that writes the wake channel:
# a later post finds an index there, which a drain still to come takes with
# its own. A drain takes the indices after the poll that read the wake
# channel, so a post after that read finds the list empty again, or is taken
# by that drain.
#
# A waiter queue (`_Waiters`) is a fixed ring of entries, for a notify and a
# lock: its owner's lock guards it, and a waiter leaves it under that lock
# before its entry is freed, so every entry on it is live when it is
# signalled.
#
# Locks. The posted list's lock is the last one a thread takes: a signal may
# take it while it holds a notify's or a lock's own lock, and nothing is taken
# under it. The driver's wake channel is written after every lock is released
# (`_fire` returns whether the caller must).
# =============================================================================

from std.memory import ArcPointer

from async_rt.work_stealing.shared_reactor import (
    READY_READ,
    SharedReactor,
    _ACTIVE,
    _Completion,
    _READY_SHIFT,
    _ReactorState,
    _clear_own_waiter,
    _entry_state,
    _generation,
    _readiness,
    _take_waiter,
    _tick,
    _with_event,
)


# -----------------------------------------------------------------------------
# What a poll reports.
# -----------------------------------------------------------------------------


comptime WAIT_PENDING: UInt8 = 0
"""Not ready; the task's token is in the entry's waiter field: return PARKED,
and the signal wakes the task."""
comptime WAIT_DONE: UInt8 = 1
"""Ready: the wait is over, with its value when it has one."""
comptime WAIT_YIELD: UInt8 = 2
"""The step's budget is spent and the poll did not look: return YIELDED."""


struct WaitPoll[T: Movable & Deinitable](Movable):
    """What one poll of a wait reported: WAIT_DONE with the wait's value,
    WAIT_PENDING or WAIT_YIELD."""

    var _kind: UInt8
    var _value: Optional[Self.T]

    def __init__(out self, kind: UInt8, var value: Optional[Self.T]):
        self._kind = kind
        self._value = value^

    def kind(self) -> UInt8:
        """One of the `WAIT_*` values."""
        return self._kind

    def take_value(mut self) -> Self.T:
        """The wait's value. Only for the kind WAIT_DONE, and only once."""
        return self._value.take()


struct WaiterLimitError(Copyable, Movable, Writable):
    """A wait refused because `max_waiters` tasks already wait on the notify
    or the lock. `TaskNotify.notified` and `TaskMutex.lock` raise with this
    error's message."""

    var max_waiters: Int

    def __init__(out self, max_waiters: Int):
        self.max_waiters = max_waiters

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            "work-stealing runtime: waiter limit reached (max_waiters=",
            self.max_waiters,
            ")",
        )


def _check_max_waiters(max_waiters: Int) raises:
    """Refuse a waiter queue of fewer than one place."""
    if max_waiters < 1:
        raise Error(
            "work-stealing runtime: max_waiters must be at least 1"
            " (max_waiters="
            + String(max_waiters)
            + ")"
        )


# -----------------------------------------------------------------------------
# Signal, post, drain.
# -----------------------------------------------------------------------------


def _fire(
    mut state: ArcPointer[_ReactorState],
    index: Int,
    generation: UInt64,
    ready: UInt64,
) -> Bool:
    """Give entry `index` an event: add `ready` and one more tick, if the
    entry is still ACTIVE in `generation`; then post it if it has a waiter.
    Returns whether the caller must write the driver's wake channel
    (`_wake_driver_of`), after it releases any lock it holds."""
    ref entry = state[].entries.get_mut_interior(index)
    while True:
        var cur = entry.word[].load()
        if _generation(cur) != generation or _entry_state(cur) != _ACTIVE:
            return False
        var expected = cur
        if entry.word[].compare_exchange(expected, _with_event(cur, ready)):
            break
    if entry.read_waiter[].load() == UInt64(0):
        return False
    return _post(state, index)


def _post(mut state: ArcPointer[_ReactorState], index: Int) -> Bool:
    """Put entry `index` on the posted list unless it is there already.
    Returns whether the list was empty: the caller writes the wake channel."""
    ref entry = state[].entries.get_mut_interior(index)
    var expected = UInt64(0)
    if not entry.posted[].compare_exchange(expected, UInt64(1)):
        return False
    state[].posted_lock.lock()
    var was_empty = len(state[].posted) == 0
    state[].posted.append(index)
    _ = state[].posted_len[].fetch_add(Int64(1))
    state[].posted_lock.unlock()
    return was_empty


def _wake_driver_of(state: ArcPointer[_ReactorState]):
    """Write the wake channel of the driver of `state`'s reactor."""
    var reactor = SharedReactor(state=ArcPointer[_ReactorState](copy=state))
    reactor._wake_driver()


def _drain_posted(
    mut state: ArcPointer[_ReactorState], mut tokens: List[UInt64]
) -> Int:
    """Take every posted entry: clear its flag and move the token of its read
    waiter, if any, to `tokens`. Returns the entries taken."""
    if state[].posted_len[].load() == Int64(0):
        return 0
    state[].posted_lock.lock()
    var n = len(state[].posted)
    for i in range(n):
        var index = state[].posted[i]
        ref entry = state[].entries.get_mut_interior(index)
        entry.posted[].store(UInt64(0))
        _take_waiter(entry.read_waiter[], tokens)
    state[].posted.clear()
    state[].posted_len[].store(Int64(0))
    state[].posted_lock.unlock()
    return n


struct _Signal(Movable):
    """The producer's side of a completion entry: the reactor, and the
    entry's index and generation. It owns nothing; a signal after the entry
    was freed does nothing."""

    var _state: ArcPointer[_ReactorState]
    var _index: Int
    var _generation: UInt64

    def __init__(
        out self,
        var state: ArcPointer[_ReactorState],
        index: Int,
        generation: UInt64,
    ):
        self._state = state^
        self._index = index
        self._generation = generation

    def clone(self) -> Self:
        return Self(
            ArcPointer[_ReactorState](copy=self._state),
            self._index,
            self._generation,
        )

    def fire(mut self, ready: UInt64):
        """Signal the entry with `ready`, and write the driver's wake channel
        if the post asks for it. For a caller that holds no lock."""
        if _fire(self._state, self._index, self._generation, ready):
            _wake_driver_of(self._state)


def _signal_of(entry: _Completion) -> _Signal:
    """The signal of completion entry `entry`."""
    return _Signal(
        ArcPointer[_ReactorState](copy=entry._state),
        entry.index(),
        entry.generation(),
    )


def _fire_entry(mut entry: _Completion, ready: UInt64) -> Bool:
    """Signal `entry` itself, as `_fire` does."""
    return _fire(entry._state, entry.index(), entry.generation(), ready)


# -----------------------------------------------------------------------------
# The waiter's side.
# -----------------------------------------------------------------------------


def _tick_of(entry: _Completion) -> UInt16:
    """The readiness tick of `entry` now."""
    return _tick(entry._state[].entries.get_mut_interior(entry.index()).word[].load())


def _ready_bits(entry: _Completion) -> UInt64:
    """The readiness bits of `entry` now."""
    return _readiness(
        entry._state[].entries.get_mut_interior(entry.index()).word[].load()
    )


def _park_after(mut entry: _Completion, waiter: UInt64, tick: UInt16) -> Bool:
    """Leave `waiter` in `entry`'s read waiter field, then clear the ready bit
    with one compare-and-swap only if the tick is still `tick`. True when it
    is parked. False when a signal came since `tick` was read: the token is
    cleared again, and the caller looks again."""
    ref e = entry._state[].entries.get_mut_interior(entry.index())
    e.read_waiter[].store(waiter)
    while True:
        var cur = e.word[].load()
        if _tick(cur) != tick:
            _clear_own_waiter(e.read_waiter[], waiter)
            return False
        var expected = cur
        if e.word[].compare_exchange(
            expected, cur & ~(READY_READ << _READY_SHIFT)
        ):
            return True


# -----------------------------------------------------------------------------
# A value handed over once.
# -----------------------------------------------------------------------------


struct _ValueSlot[V: Movable & Deinitable](Movable, Deinitable):
    """Where a value goes that one thread writes, before it signals, and
    another takes, after it sees the signal."""

    var value: Optional[Self.V]

    def __init__(out self):
        self.value = Optional[Self.V]()


struct _JoinRoute[V: Movable & Deinitable](Movable, Deinitable):
    """Where a task's outcome goes when a `TaskJoin` waits for it
    (task_join.mojo): the slot the join shares, and the signal of its
    entry. The task's cell holds it from the spawn."""

    var slot: ArcPointer[_ValueSlot[Self.V]]
    var signal: _Signal

    def __init__(
        out self, var slot: ArcPointer[_ValueSlot[Self.V]], var signal: _Signal
    ):
        self.slot = slot^
        self.signal = signal^

    def deliver(mut self, var value: Self.V):
        """Write `value` to the slot, then signal the join's entry. A join
        dropped before this frees its entry, and the signal does nothing."""
        self.slot[].value = Optional[Self.V](value^)
        self.signal.fire(READY_READ)


# -----------------------------------------------------------------------------
# A waiter queue.
# -----------------------------------------------------------------------------


struct _Waiters(Movable):
    """A FIFO ring of completion entries, by index and generation, of a size
    fixed when it is made. Its owner's lock guards it."""

    var _index: List[Int]
    var _generation: List[UInt64]
    var _head: Int
    var _count: Int

    def __init__(out self, capacity: Int):
        self._index = List[Int](length=capacity, fill=0)
        self._generation = List[UInt64](length=capacity, fill=UInt64(0))
        self._head = 0
        self._count = 0

    def capacity(self) -> Int:
        return len(self._index)

    def is_empty(self) -> Bool:
        return self._count == 0

    def push(mut self, index: Int, generation: UInt64) -> Bool:
        """Queue an entry at the back. False, and no change, when every place
        is taken."""
        if self._count == len(self._index):
            return False
        var place = (self._head + self._count) % len(self._index)
        self._index[place] = index
        self._generation[place] = generation
        self._count += 1
        return True

    def pop_fire(mut self, mut state: ArcPointer[_ReactorState], ready: UInt64) -> Bool:
        """Take the first entry and signal it with `ready`. Returns whether
        the caller must write the driver's wake channel. Only when the queue
        is not empty."""
        var index = self._index[self._head]
        var generation = self._generation[self._head]
        self._head = (self._head + 1) % len(self._index)
        self._count -= 1
        return _fire(state, index, generation, ready)

    def remove(mut self, index: Int, generation: UInt64) -> Bool:
        """Take the entry out of the queue, keeping the order of the others.
        False when it is not in the queue."""
        var n = len(self._index)
        for k in range(self._count):
            var place = (self._head + k) % n
            if self._index[place] == index and self._generation[place] == generation:
                for j in range(k, self._count - 1):
                    var to = (self._head + j) % n
                    var src = (self._head + j + 1) % n
                    self._index[to] = self._index[src]
                    self._generation[to] = self._generation[src]
                self._count -= 1
                return True
        return False
