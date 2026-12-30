# =============================================================================
# async_rt.work_stealing.timers — timers on the driver's timer wheel
# =============================================================================
# docs/design/work_stealing_runtime.md, "Timers", after tokio's time driver.
# The shared reactor (shared_reactor.mojo) has one timer wheel
# (`async_rt.timer.timer_wheel.TimerWheel`), which has no lock of its own: it
# sits behind one lock, the timer lock, and whoever holds that lock is the
# wheel's owner. Under the same lock the reactor keeps `next_wake`, the time
# the driver will wake (`NO_TIMER` while no timer is set).
#
#   set    `Timer(reactor, deadline_ns=...)` takes an entry of the
#          registration table (so the timers and the registrations in use
#          are at most `max_registrations` together), then, under the timer
#          lock, puts the entry's op id on the wheel. If the deadline is
#          earlier than `next_wake`, it sets `next_wake` to the deadline and,
#          after it releases the lock, writes the driver's wake channel, so a
#          driver that waits for a later deadline stops and takes the new one.
#   turn   the driver's holder, before each poll (`_driver_turn`): under the
#          timer lock, if `next_wake` has come, it advances the wheel to now,
#          takes the op ids of the timers that fired, and sets `next_wake` to
#          the wheel's next deadline. After it releases the lock, each fired
#          entry gets its "fired" bit (the first readiness bit), checked
#          against the entry's generation, and gives up its waiter. The poll
#          then waits until `next_wake`, in whole milliseconds rounded up, or
#          not at all when a timer woke a waiter.
#   park   a task stores its waiter token in the entry's waiter field, then
#          reads the fired bit: if the timer fired in between, it clears its
#          token and goes on in the same step. Otherwise the turn that fires
#          the timer takes the token and wakes the task.
#   drop   dropping the `Timer` takes its entry off the wheel under the timer
#          lock (unless it fired: an advance has taken it off already), then
#          frees the entry, which moves its generation on: a turn that took
#          the timer before the drop finds another generation and wakes
#          nothing. The wheel only marks a cancelled entry, and an advance
#          drops the marked ones; so that drops with no advance between them
#          cannot fill the wheel, the drop that makes `max_registrations`
#          marks since the last advance drops them all.
#
# Because an insert and a turn both read and write `next_wake` under the
# lock, an insert comes either before the turn sets it (and the turn sees the
# timer) or after (and the insert sees `next_wake` and wakes the driver).
#
# The clock. Deadlines are monotonic nanoseconds (`clock.clock.now_ns`). The
# wheel starts at the time the reactor was made, and a turn advances it to
# the clock's time. `WorkStealingRuntime.timer_advance` may move it further
# by hand; it never moves back, and a timer whose deadline the wheel has
# passed fires at the next advance.
# =============================================================================

from std.memory import ArcPointer

from clock.clock import now_ns

from async_rt.timer.timer_wheel import (
    TimerCallback,
    TimerHandle,
)
from async_rt.work_stealing.shared_reactor import (
    READY_READ,
    SharedReactor,
    _ReactorState,
    _clear_own_waiter,
    _dispatch_event,
    _entry_generation,
    _op_id,
    _readiness,
    _release_entry,
    _take_entry,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.waits import _drain_posted


comptime NO_TIMER: Int64 = Int64.MAX
"""`next_wake` while no timer is set: the driver waits with no limit."""

comptime _NS_PER_MS: Int64 = 1_000_000


def _never_called(op_id: UInt64):
    """The function of a timer's wheel callback: a turn routes a fired timer
    by the callback's argument, its op id, and never calls this."""
    pass


def _has_fired(state: ArcPointer[_ReactorState], index: Int) -> Bool:
    """Whether timer entry `index` has its fired bit."""
    var word = state[].entries.get_mut_interior(index).word[].load()
    return (_readiness(word) & READY_READ) != UInt64(0)


struct Timer(Movable):
    """One deadline on the shared reactor's timer wheel, from its making
    until it is dropped. It holds an entry of the registration table, whose
    first readiness bit says it fired; a task parks on it with `park`.

    Dropping it takes it off the wheel and frees the entry: a waiter parked
    on it is never woken by it after that."""

    var _state: ArcPointer[_ReactorState]
    var _index: Int
    var _generation: UInt64
    var _handle: TimerHandle

    def __init__(out self, mut reactor: SharedReactor, *, deadline_ns: Int64) raises:
        """A timer that fires once the wheel reaches `deadline_ns`, in
        monotonic nanoseconds (`clock.clock.now_ns`); a deadline that has
        passed fires at the next turn of the driver.

        Raises with `RegistrationLimitError`'s message when every entry of
        the registration table is in use; nothing is set then."""
        var state = ArcPointer[_ReactorState](copy=reactor._state)
        var index = _take_entry(state)
        var generation = _entry_generation(state, index)
        var cb = TimerCallback(
            _fn=_never_called, _arg=UInt64(_op_id(generation, index))
        )
        var handle = TimerHandle(_id=UInt64(0), _level=UInt8(0), _bucket=UInt8(0))
        state[].timer_lock.lock()
        try:
            handle = state[].wheel.schedule(deadline_ns, cb)
        except e:
            state[].timer_lock.unlock()
            _release_entry(state, index)
            raise e^
        var earlier = deadline_ns < state[].next_wake
        if earlier:
            state[].next_wake = deadline_ns
        state[].timer_lock.unlock()
        _ = state[].registrations[].fetch_add(Int64(1))
        if earlier:
            reactor._wake_driver()
        self._state = state^
        self._index = index
        self._generation = generation
        self._handle = handle

    def __deinit__(deinit self):
        if not _has_fired(self._state, self._index):
            self._state[].timer_lock.lock()
            try:
                self._state[].wheel.cancel(self._handle)
            except:
                pass  # `cancel` raises on no path
            self._state[].cancelled += 1
            if self._state[].cancelled >= self._state[].max_registrations:
                self._state[].wheel._purge_cancelled()
                self._state[].cancelled = 0
            self._state[].timer_lock.unlock()
        _release_entry(self._state, self._index)
        _ = self._state[].registrations[].fetch_sub(Int64(1))

    def op_id(self) -> Int64:
        """The op id of the timer's entry, as a registration has one."""
        return _op_id(self._generation, self._index)

    def fired(self) -> Bool:
        """Whether the timer has fired."""
        return _has_fired(self._state, self._index)

    def park(mut self, mut io: StepIo) -> Bool:
        """Leave the running task in the timer's waiter field. True when it
        is parked: the step returns PARKED, and the turn that fires the timer
        wakes the task. False when the timer has fired: the step goes on."""
        ref entry = self._state[].entries.get_mut_interior(self._index)
        entry.read_waiter[].store(io._waiter)
        if not self.fired():
            return True
        _clear_own_waiter(entry.read_waiter[], io._waiter)
        return False


# -----------------------------------------------------------------------------
# The driver's side.
# -----------------------------------------------------------------------------


def _fire_due(
    mut state: ArcPointer[_ReactorState],
    now: Int64,
    force: Bool,
    mut tokens: List[UInt64],
) raises -> Int64:
    """If `next_wake` has come by `now` (or `force`), advance the wheel to
    `now`, mark the entries of the timers that fired, and move the tokens of
    their waiters to `tokens`. Returns `next_wake`: the next deadline, or
    `NO_TIMER`."""
    var fired = List[TimerCallback]()
    state[].timer_lock.lock()
    if force or now >= state[].next_wake:
        try:
            fired = state[].wheel.advance(now)
        except e:
            state[].timer_lock.unlock()
            raise e^
        state[].next_wake = state[].wheel._next_deadline_ns()
        state[].cancelled = 0  # the advance swept every bucket
    var next_wake = state[].next_wake
    state[].timer_lock.unlock()
    for i in range(len(fired)):
        _ = _dispatch_event(state, fired[i]._arg, READY_READ, tokens)
    return next_wake


def _driver_timeout_ms(next_wake: Int64, now: Int64) -> Int32:
    """How long the driver may wait at `now` for a poll: until `next_wake`,
    in whole milliseconds rounded up, as the poll takes them; 0 when it has
    come, -1 (no limit) for `NO_TIMER`, and at most `Int32.MAX`."""
    if next_wake == NO_TIMER:
        return Int32(-1)
    if next_wake <= now:
        return Int32(0)
    var delta = next_wake - now
    var ms = delta // _NS_PER_MS
    if delta % _NS_PER_MS != Int64(0):
        ms += 1
    if ms > Int64(Int32.MAX):
        return Int32.MAX
    return Int32(ms)


def _shorter_wait(a: Int32, b: Int32) -> Int32:
    """The shorter of two poll timeouts, where a negative one has no
    limit."""
    if a < 0:
        return b
    if b < 0:
        return a
    return min(a, b)


def _driver_turn(
    mut reactor: SharedReactor, wait_ms: Int32, mut tokens: List[UInt64]
) raises -> Int:
    """One turn of the driver, for its holder only: fire the timers that are
    due, then poll the set, waiting up to `wait_ms` (-1: no limit) and no
    longer than the next deadline, or not at all when a fired timer gave a
    waiter; then take the entries posted by signals from outside the
    workers (waits.mojo), after the poll read the wake channel they wrote.
    The tokens of the waiters woken go to `tokens`, which comes in empty.
    Returns the events of registrations the poll read. Raises when the poll
    fails; the tokens of the timers that fired are in `tokens` then, and the
    caller still wakes them."""
    var now = Int64(now_ns())
    var next_wake = _fire_due(reactor._state, now, False, tokens)
    var timeout = Int32(0)
    if len(tokens) == 0:
        timeout = _shorter_wait(wait_ms, _driver_timeout_ms(next_wake, now))
    var events = reactor._poll(timeout, tokens)
    _ = _drain_posted(reactor._state, tokens)
    return events


def _advance_timers(
    mut reactor: SharedReactor, now_ns: Int64, mut tokens: List[UInt64]
) raises:
    """Advance the wheel to `now_ns` now (it never moves back), whoever
    holds the driver, and move the tokens of the waiters of the timers that
    fired to `tokens`."""
    _ = _fire_due(reactor._state, now_ns, True, tokens)


def _timer_now_ns(mut reactor: SharedReactor) -> Int64:
    """The wheel's time: the time of its last advance."""
    reactor._state[].timer_lock.lock()
    var now = reactor._state[].wheel._now_ns
    reactor._state[].timer_lock.unlock()
    return now
