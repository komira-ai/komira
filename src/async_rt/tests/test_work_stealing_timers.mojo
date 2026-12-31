# =============================================================================
# test_work_stealing_timers.mojo — timers on the driver's timer wheel
# =============================================================================
# Step 6 of docs/design/work_stealing_runtime.md, "Order of work". A task
# takes a `Timer` of the runtime's shared reactor and parks on it; whoever
# holds the driver advances the one timer wheel and wakes the task when its
# timer fires. What a step does is set by the task's kind.
#
# No test asserts time, and none sleeps. A test forces its schedule with
# words on a shared board that the steps raise, with the counters of the
# metrics snapshot, read again after a `cpu_pause` until they hold the value,
# and with `timer_advance`, which moves the wheel's time by hand. A timer
# whose deadline has passed when it is set fires at the next advance of the
# wheel, whoever makes it. Two tests set a deadline from the clock, one an
# hour away, which no test waits for, and one a few milliseconds away, which
# the driver must wait for in its poll. A wake that is lost shows as a hang
# that the build's time limit stops.
# =============================================================================

from std.memory import (
    ArcPointer,
    OwnedPointer,
)
from std.memory.alloc import unsafe_alloc
from std.testing import (
    assert_equal,
    assert_false,
    assert_true,
)

from atomic_alias import (
    AtomicI32,
    AtomicI64,
)
from clock.clock import now_ns

from async_rt.runtime.wake_primitives import (
    cpu_pause,
    wait_on_address,
    wake_all_by_address,
)
from async_rt.timer.timer_wheel import (
    TimerCallback,
    TimerHandle,
    TimerWheel,
)
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingJoinHandle,
    WorkStealingRuntime,
)
from async_rt.work_stealing.shared_reactor import (
    RegistrationLimitError,
    SharedReactor,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_CANCELLED,
    OUTCOME_DONE,
    StealableTask,
    TaskStep,
)
from async_rt.work_stealing.timers import (
    NO_TIMER,
    Timer,
    _advance_timers,
    _driver_timeout_ms,
    _shorter_wait,
)


comptime _MS: Int64 = 1_000_000
comptime _HOUR: Int64 = 3_600_000 * _MS


# -----------------------------------------------------------------------------
# The board: words the test and the steps raise and wait on, and values the
# steps record.
# -----------------------------------------------------------------------------


comptime _WORDS: Int = 8
comptime _VALUES: Int = 16


def _new_word() -> OwnedPointer[AtomicI32]:
    var raw = unsafe_alloc[AtomicI32](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI32 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it. The cell is zeroed through its Int32 storage, as
    # AtomicI32 is not movable.
    raw.unsafe_bitcast[Scalar[DType.int32]]().unsafe_write(Scalar[DType.int32](0))
    return OwnedPointer[AtomicI32](unsafe_from_raw_pointer=raw)


def _new_value() -> OwnedPointer[AtomicI64]:
    var raw = unsafe_alloc[AtomicI64](1)
    # SAFETY: as `_new_word`: a fresh allocation of one AtomicI64 that this
    # function alone holds, handed to the OwnedPointer, zeroed through its
    # Int64 storage.
    raw.unsafe_bitcast[Scalar[DType.int64]]().unsafe_write(Scalar[DType.int64](0))
    return OwnedPointer[AtomicI64](unsafe_from_raw_pointer=raw)


struct _Board(Movable, Deinitable):
    var words: List[OwnedPointer[AtomicI32]]
    var values: List[OwnedPointer[AtomicI64]]

    def __init__(out self):
        self.words = List[OwnedPointer[AtomicI32]](capacity=_WORDS)
        for _ in range(_WORDS):
            self.words.append(_new_word())
        self.values = List[OwnedPointer[AtomicI64]](capacity=_VALUES)
        for _ in range(_VALUES):
            self.values.append(_new_value())


def _raise(mut board: ArcPointer[_Board], w: Int):
    """Add one to word `w` and wake every thread waiting on it."""
    _ = board[].words[w][].fetch_add(Int32(1))
    _ = wake_all_by_address(board[].words[w][])


def _wait_until(mut board: ArcPointer[_Board], w: Int, value: Int32):
    """Wait until word `w` holds at least `value`, parked on the word."""
    while True:
        var cur = board[].words[w][].load()
        if cur >= value:
            return
        _ = wait_on_address(board[].words[w][], expected=cur)


def _word(board: ArcPointer[_Board], w: Int) -> Int32:
    return board[].words[w][].load()


def _record(mut board: ArcPointer[_Board], v: Int, value: Int64):
    board[].values[v][].store(value)


def _bump(mut board: ArcPointer[_Board], v: Int):
    _ = board[].values[v][].fetch_add(Int64(1))


def _value(board: ArcPointer[_Board], v: Int) -> Int64:
    return board[].values[v][].load()


# -----------------------------------------------------------------------------
# The task body.
# -----------------------------------------------------------------------------


comptime _BUSY = 0  # raise `w2` on the first step; yield until `w1` is
# raised, then finish
comptime _WAIT = 1  # take a timer at `deadline` (from now, when `relative`)
# and park on it; once it has fired, raise `w1` and finish
comptime _DROP = 2  # take a timer an hour away and one already due, park on
# both; once woken, record which fired, drop both, raise `w1`, and park with
# no waiter

# The values a step records, at the task's base plus one of these.
comptime _V_STEPS = 0  # steps run
comptime _V_LATE_FIRED = 1  # _DROP: 1 if the late timer had fired
comptime _V_DUE_FIRED = 2  # _DROP: 1 if the due timer had fired


struct _TimerProbe(StealableTask):
    """A task whose steps follow its kind (above)."""

    comptime Output = Int

    var kind: Int
    var board: ArcPointer[_Board]
    var reactor: SharedReactor
    var deadline: Int64
    var relative: Bool
    var w1: Int
    var w2: Int
    var base: Int
    var steps: Int
    var late: Optional[Timer]
    var due: Optional[Timer]
    var dropped: Bool

    def __init__(
        out self,
        kind: Int,
        board: ArcPointer[_Board],
        reactor: SharedReactor,
        deadline: Int64 = 0,
        relative: Bool = False,
        w1: Int = 0,
        w2: Int = 0,
        base: Int = 0,
    ):
        self.kind = kind
        self.board = ArcPointer[_Board](copy=board)
        self.reactor = reactor.clone()
        self.deadline = deadline
        self.relative = relative
        self.w1 = w1
        self.w2 = w2
        self.base = base
        self.steps = 0
        self.late = Optional[Timer]()
        self.due = Optional[Timer]()
        self.dropped = False

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        self.steps += 1
        _bump(self.board, self.base + _V_STEPS)
        if self.kind == _BUSY:
            if self.steps == 1:
                _raise(self.board, self.w2)
            if _word(self.board, self.w1) > Int32(0):
                return TaskStep[Int].done(self.steps)
            return TaskStep[Int].yielded()
        if self.kind == _WAIT:
            return self._wait(io)
        return self._drop(io)

    def _wait(mut self, mut io: StepIo) -> TaskStep[Int]:
        if not self.late:
            var at = self.deadline
            if self.relative:
                at += Int64(now_ns())
            try:
                self.late = Optional[Timer](Timer(self.reactor, deadline_ns=at))
            except e:
                return TaskStep[Int].error(String(e))
        if self.late.value().park(io):
            return TaskStep[Int].parked()
        # The timer has fired (a wake that came before it did parks again).
        _raise(self.board, self.w1)
        return TaskStep[Int].done(self.steps)

    def _drop(mut self, mut io: StepIo) -> TaskStep[Int]:
        if self.dropped:
            return TaskStep[Int].parked()
        if not self.late:
            try:
                self.late = Optional[Timer](
                    Timer(self.reactor, deadline_ns=Int64(now_ns()) + _HOUR)
                )
                self.due = Optional[Timer](Timer(self.reactor, deadline_ns=0))
            except e:
                return TaskStep[Int].error(String(e))
            var late_parked = self.late.value().park(io)
            var due_parked = self.due.value().park(io)
            if late_parked and due_parked:
                return TaskStep[Int].parked()
        _record(
            self.board,
            self.base + _V_LATE_FIRED,
            Int64(1) if self.late.value().fired() else Int64(0),
        )
        _record(
            self.board,
            self.base + _V_DUE_FIRED,
            Int64(1) if self.due.value().fired() else Int64(0),
        )
        # The late timer still holds this task's waiter token: dropping it
        # must take the timer off the wheel and free its entry.
        self.late = Optional[Timer]()
        self.due = Optional[Timer]()
        self.dropped = True
        _raise(self.board, self.w1)
        return TaskStep[Int].parked()


# -----------------------------------------------------------------------------
# Helpers.
# -----------------------------------------------------------------------------


def _runtime(
    workers: Int, max_registrations: Int
) raises -> WorkStealingRuntime[_TimerProbe]:
    return WorkStealingRuntime[_TimerProbe](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=max_registrations,
            max_tasks=16,
            worker_threads=Optional[Int](workers),
        )
    )


def _join(var handle: WorkStealingJoinHandle[_TimerProbe]) raises -> Int:
    var outcome = handle^.join()
    assert_equal(outcome.kind(), OUTCOME_DONE, outcome.message())
    return outcome.take_value()


def _await_parked(rt: WorkStealingRuntime[_TimerProbe], count: Int):
    while rt.metrics().parked_workers != count:
        cpu_pause()


def _await_registrations(rt: WorkStealingRuntime[_TimerProbe], count: Int):
    while rt.metrics().registrations != count:
        cpu_pause()


def _await_steps(board: ArcPointer[_Board], base: Int, count: Int64):
    while _value(board, base + _V_STEPS) < count:
        cpu_pause()


def _never_called(arg: UInt64):
    pass


# -----------------------------------------------------------------------------
# The design's tests.
# -----------------------------------------------------------------------------


def test_timer_fires_while_every_worker_is_busy() raises:
    """The one worker runs a task that yields in a loop, so it never parks
    and never waits in the driver. Another task sets a timer that is due
    and parks on it. The worker's maintenance poll advances the wheel and
    the timer fires: the waiting task finishes in its second step, and the
    worker has not parked since the busy task started."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(1, 4)
    var reactor = rt.reactor()

    var busy = rt.spawn(_TimerProbe(_BUSY, board, reactor, w1=0, w2=1, base=0))
    _wait_until(board, 1, Int32(1))  # the busy task runs
    var parks = rt.metrics().workers[0].park_count

    var waiter = rt.spawn(
        _TimerProbe(_WAIT, board, reactor, deadline=0, w1=2, base=4)
    )
    assert_equal(_join(waiter^), 2)
    assert_equal(_word(board, 2), Int32(1))
    assert_equal(rt.metrics().workers[0].park_count, parks)
    assert_equal(_word(board, 0), Int32(0))  # the busy task still yields

    _raise(board, 0)
    _ = _join(busy^)
    _await_registrations(rt, 0)
    _ = rt^


def test_timer_fires_when_every_worker_is_parked() raises:
    """A task sets a timer a few milliseconds away and parks on it; then
    every worker parks, one of them in the driver. The driver waits in its
    poll only until the timer's deadline, advances the wheel, and the task
    finishes. It finishes in its second step, or in its first when its
    thread was held off its CPU past the deadline before it parked (the park
    then finds the timer fired): the test asserts no time, so it takes
    either."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(2, 4)
    var reactor = rt.reactor()
    _await_parked(rt, 2)

    var waiter = rt.spawn(
        _TimerProbe(
            _WAIT, board, reactor, deadline=20 * _MS, relative=True, w1=0, base=0
        )
    )
    _await_steps(board, 0, 1)
    _await_parked(rt, 2)
    var steps = _join(waiter^)
    assert_true(steps == 1 or steps == 2, String(steps))
    assert_equal(_word(board, 0), Int32(1))
    _await_registrations(rt, 0)
    _ = rt^


comptime _CYCLES: Int = 200


def test_earlier_timer_wakes_parked_driver() raises:
    """A task parks on a timer an hour away, so the worker that waits in
    the driver waits for that deadline. A new task sets a timer that is due
    and parks on it: the insert ends the driver's wait, and the timer fires.
    Repeated over many cycles. In every other cycle both workers are parked
    first, so the driver is in its wait or on its way to it when the push
    comes; in the others the push comes as the workers park after the last
    cycle. The task that sets the timer runs on the worker that is not in
    the driver, which then parks on its own word: without the driver's wake
    nothing would advance the wheel for an hour."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(2, 4)
    var reactor = rt.reactor()

    var late = rt.spawn(
        _TimerProbe(
            _WAIT, board, reactor, deadline=_HOUR, relative=True, w1=0, base=0
        )
    )
    _await_steps(board, 0, 1)

    for cycle in range(_CYCLES):
        if cycle % 2 == 0:
            _await_parked(rt, 2)
            for _ in range(cycle % 13):
                cpu_pause()
        var early = rt.spawn(
            _TimerProbe(_WAIT, board, reactor, deadline=0, w1=1, base=4)
        )
        var steps = _join(early^)
        assert_true(steps == 1 or steps == 2, String(steps))
        assert_equal(_word(board, 1), Int32(cycle + 1))

    assert_equal(_word(board, 0), Int32(0))  # the late timer has not fired
    late.cancel()
    assert_equal(late^.join().kind(), OUTCOME_CANCELLED)
    _await_registrations(rt, 0)
    _ = rt^


def test_dropped_timer_never_fires() raises:
    """A task parks on a timer an hour away and on one already due. The due
    one wakes it, and it drops both; the late one still held its waiter
    token. `registrations` goes back down to the entry of a control task
    that parks on a timer an hour away too. The test then moves the wheel's
    time two hours on: the control task's timer fires and the task
    finishes, while the task that dropped its timer is not woken: it is
    neither queued nor running, and it ran no third step."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(1, 4)
    var reactor = rt.reactor()

    var control = rt.spawn(
        _TimerProbe(
            _WAIT, board, reactor, deadline=_HOUR, relative=True, w1=0, base=0
        )
    )
    _await_steps(board, 0, 1)
    var dropper = rt.spawn(_TimerProbe(_DROP, board, reactor, w1=1, base=4))
    _wait_until(board, 1, Int32(1))  # both timers are dropped
    _await_parked(rt, 1)  # and the dropper's step has returned
    assert_equal(_value(board, 4 + _V_LATE_FIRED), Int64(0))
    assert_equal(_value(board, 4 + _V_DUE_FIRED), Int64(1))
    assert_equal(_value(board, 4 + _V_STEPS), Int64(2))
    assert_equal(rt.metrics().registrations, 1)

    var target = rt.timer_now_ns(0) + 2 * _HOUR
    rt.timer_advance(0, target)
    assert_equal(rt.timer_now_ns(0), target)
    # `timer_advance` wakes what fired before it returns. Read the state
    # first: a task woken by it is queued or running now, or has run its
    # third step already.
    var state = dropper._task.state()
    var steps = _value(board, 4 + _V_STEPS)
    assert_equal(state.bits(), UInt64(0))
    assert_equal(steps, Int64(2))

    assert_equal(_join(control^), 2)
    assert_equal(_word(board, 0), Int32(1))
    _await_registrations(rt, 0)
    dropper.cancel()
    assert_equal(dropper^.join().kind(), OUTCOME_CANCELLED)
    assert_equal(_value(board, 4 + _V_STEPS), Int64(2))
    _ = rt^


# -----------------------------------------------------------------------------
# The parts the design's tests rest on.
# -----------------------------------------------------------------------------


def test_timer_takes_a_registration_entry_and_refuses_past_the_limit() raises:
    """A timer takes an entry of the registration table: with
    `max_registrations` entries in use, the next timer, and the next
    registration, raise `RegistrationLimitError`'s message and count the
    refusal. Dropping a timer frees its entry for the next one. A timer that
    fired wakes the waiter parked on it once, and a park on a timer that has
    fired is refused, so the step goes on at once."""
    var rt = _runtime(1, 1)
    var reactor = rt.reactor()
    var first = Timer(reactor, deadline_ns=0)
    assert_equal(rt.metrics().registrations, 1)
    var refused = String()
    try:
        _ = Timer(reactor, deadline_ns=0)
    except e:
        refused = String(e)
    assert_equal(refused, String(RegistrationLimitError(1)))
    assert_equal(
        refused,
        "work-stealing runtime: registration limit reached"
        " (max_registrations=1)",
    )
    assert_equal(rt.metrics().registration_refused, 1)
    assert_equal(rt.metrics().registrations, 1)
    _ = first^
    assert_equal(rt.metrics().registrations, 0)
    _ = rt^

    # Deadlines on the wheel's clock, which starts at the monotonic time the
    # reactor was made; this reactor has no driver, so only the advances
    # below move the wheel.
    var small = SharedReactor(max_registrations=2)
    var base = Int64(now_ns())
    var timer = Timer(small, deadline_ns=base + _HOUR)
    var other = Timer(small, deadline_ns=base + 2 * _HOUR)
    assert_true(timer.op_id() != other.op_id())
    var io = StepIo()
    io._begin(UInt64(77))
    assert_true(timer.park(io))
    assert_false(timer.fired())
    var woken = List[UInt64]()
    _advance_timers(small, base + _HOUR + _MS, woken)
    assert_equal(len(woken), 1)
    assert_equal(woken[0], UInt64(77))
    assert_true(timer.fired())
    assert_false(other.fired())
    assert_false(timer.park(io))  # it has fired: the step goes on
    _advance_timers(small, base + _HOUR + 2 * _MS, woken)
    assert_equal(len(woken), 1)  # a timer fires once
    _ = timer^
    _ = other^


def test_driver_wait_rounds_up_to_the_next_millisecond() raises:
    """The driver waits in its poll until the next deadline, in whole
    milliseconds rounded up, as `epoll_wait` takes them: no timer is no
    limit, a deadline that has passed is no wait, and a wait too long for
    the poll's 32 bits is held at the most it takes."""
    assert_equal(_driver_timeout_ms(NO_TIMER, Int64(5)), Int32(-1))
    assert_equal(_driver_timeout_ms(Int64(5), Int64(5)), Int32(0))
    assert_equal(_driver_timeout_ms(Int64(4), Int64(5)), Int32(0))
    assert_equal(_driver_timeout_ms(Int64(6), Int64(5)), Int32(1))
    assert_equal(_driver_timeout_ms(_MS, Int64(0)), Int32(1))
    assert_equal(_driver_timeout_ms(_MS + 1, Int64(0)), Int32(2))
    assert_equal(_driver_timeout_ms(_HOUR, Int64(0)), Int32(3_600_000))
    assert_equal(_driver_timeout_ms(NO_TIMER - 1, Int64(0)), Int32.MAX)
    # A turn waits the shorter of its caller's limit and the timer's, where
    # a negative limit is none.
    assert_equal(_shorter_wait(Int32(-1), Int32(5)), Int32(5))
    assert_equal(_shorter_wait(Int32(3), Int32(-1)), Int32(3))
    assert_equal(_shorter_wait(Int32(-1), Int32(-1)), Int32(-1))
    assert_equal(_shorter_wait(Int32(3), Int32(5)), Int32(3))
    assert_equal(_shorter_wait(Int32(7), Int32(5)), Int32(5))


def test_next_deadline_skips_cancelled_entries_on_every_level() raises:
    """The wheel's next deadline is the earliest deadline of an entry not
    cancelled, on whichever of the wheel's six levels it sits; an empty
    wheel, or one whose entries are all cancelled, has none. An advance that
    fires the earliest moves the next deadline to the one after it."""
    var wheel = TimerWheel(Int64(0))
    assert_equal(wheel._next_deadline_ns(), NO_TIMER)
    var cb = TimerCallback(_fn=_never_called, _arg=UInt64(0))
    # One deadline per level, latest first: 30 days, 10 hours, 10 minutes,
    # 10 seconds, 100 ms, 5 ms.
    var deadlines: List[Int64] = [
        Int64(720) * _HOUR,
        Int64(10) * _HOUR,
        Int64(600_000) * _MS,
        Int64(10_000) * _MS,
        Int64(100) * _MS,
        Int64(5) * _MS,
    ]
    var handles = List[TimerHandle]()
    for i in range(len(deadlines)):
        handles.append(wheel.schedule(deadlines[i], cb))
        assert_equal(Int(handles[i]._level), 5 - i)
        assert_equal(wheel._next_deadline_ns(), deadlines[i])
    # Cancel the earliest, one at a time, down to the 10-minute entry.
    var i = len(deadlines) - 1
    while i > 2:
        wheel.cancel(handles[i])
        assert_equal(wheel._next_deadline_ns(), deadlines[i - 1])
        i -= 1
    # A purge drops the cancelled entries: the buckets of the three
    # earliest levels are empty now, the others keep their entries.
    wheel._purge_cancelled()
    for level in range(6):
        assert_equal(wheel._occupied[level] == UInt64(0), level < 3)
    assert_equal(wheel._next_deadline_ns(), deadlines[2])
    _ = wheel.advance(deadlines[2])  # the 10-minute entry fires
    assert_equal(wheel._next_deadline_ns(), deadlines[1])
    wheel.cancel(handles[1])
    assert_equal(wheel._next_deadline_ns(), deadlines[0])
    wheel.cancel(handles[0])
    assert_equal(wheel._next_deadline_ns(), NO_TIMER)


def test_dropped_timers_do_not_pile_up_in_the_wheel() raises:
    """The wheel only marks a cancelled entry, and an advance drops the
    marks. Timers dropped before they fire, with no advance between, leave
    at most `max_registrations` marks: the drop that makes that many drops
    them all, and the wheel is empty again. A timer that fired is off the
    wheel already, and its drop leaves no mark."""
    var reactor = SharedReactor(max_registrations=2)
    var base = Int64(now_ns())
    var woken = List[UInt64]()
    var fired = Timer(reactor, deadline_ns=base)
    _advance_timers(reactor, base + _MS, woken)
    assert_true(fired.fired())
    for i in range(10):
        var timer = Timer(reactor, deadline_ns=base + _HOUR)
        _ = timer^
        assert_equal(reactor._state[].cancelled, (i + 1) % 2)
        var empty = True
        for level in range(6):
            if reactor._state[].wheel._occupied[level] != UInt64(0):
                empty = False
        assert_equal(empty, i % 2 == 1)
    var last = Timer(reactor, deadline_ns=base + _HOUR)
    _ = last^
    assert_equal(reactor._state[].cancelled, 1)
    _ = fired^  # it fired: no mark
    assert_equal(reactor._state[].cancelled, 1)
    assert_equal(len(woken), 0)


def main() raises:
    test_timer_fires_while_every_worker_is_busy()
    test_timer_fires_when_every_worker_is_parked()
    test_earlier_timer_wakes_parked_driver()
    test_dropped_timer_never_fires()
    test_timer_takes_a_registration_entry_and_refuses_past_the_limit()
    test_driver_wait_rounds_up_to_the_next_millisecond()
    test_next_deadline_skips_cancelled_entries_on_every_level()
    test_dropped_timers_do_not_pile_up_in_the_wheel()
    print("PASS async_rt.work_stealing timers")
