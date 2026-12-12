# =============================================================================
# test_condvar.mojo -- Condvar: a signal or the time limit ends a wait, judged
# by the clock the wait is given
# =============================================================================
#
# Runs on Linux and macOS.
#
# Verifies:
#   1. A signal wakes a waiter whose time limit is never reached: the manual
#      clock is never moved, so only the signal can end the wait.
#   2. The time limit wakes a waiter that is never signalled, and only once
#      the manual clock reaches it: the waiter reads the clock again and
#      again while the machine's time passes, and is still waiting until the
#      test moves the clock to exactly the limit.
#   3. A signal given before the wait is not lost: the wait returns at once,
#      signalled, whether its limit has passed or lies an hour ahead.
#   4. One wait takes the signal: two signals before a wait end one wait.
#   5. A limit at or before the clock's reading ends the wait at once, not
#      signalled.
#   6. On the machine's monotonic clock a wait ends by its limit, and the
#      clock has reached the limit when it does.
#
# No test asserts how long anything took: the threaded tests wait on the
# waiter's own progress (how often it read the clock, whether it returned).
# =============================================================================

from std.ffi import external_call
from std.memory import ArcPointer, Pointer
from std.testing import assert_equal, assert_false, assert_true

from atomic_alias import AtomicI32, AtomicI64
from clock import Clock, ManualClock, MonotonicClock, now_ns
from fork_join import ForkJoinBody, fork_join
from sync import Condvar


comptime _HOUR_NS = UInt64(3_600_000_000_000)


struct _Reads(Movable):
    """How many times a `_CountingClock` and its copies were read."""

    var n: AtomicI64

    def __init__(out self):
        self.n = AtomicI64(Int64(0))


struct _CountingClock(Clock, Copyable, Movable, Deinitable):
    """A manual clock that counts its readings, so a test can tell that a
    waiter is inside its wait and how often it looked at the time."""

    var manual: ManualClock
    var reads: ArcPointer[_Reads]

    def __init__(out self, start_ns: UInt64):
        self.manual = ManualClock(start_ns=start_ns)
        self.reads = ArcPointer(_Reads())

    def now_ns(self) -> UInt64:
        # Counted after the reading is taken: a count of n means n readings
        # whose values are already fixed.
        var now = self.manual.now_ns()
        _ = self.reads[].n.fetch_add(Int64(1))
        return now

    def read_count(self) -> Int64:
        return self.reads[].n.load()


struct _Cells(Movable):
    """What the waiter and the driver share."""

    var cv: Condvar
    var clock: _CountingClock
    var deadline_ns: UInt64
    var returned: AtomicI32  # 1 once the waiter's wait has returned
    var signalled: AtomicI32  # 1 when that wait said it was signalled
    var early: AtomicI32  # 1 when the driver saw the wait end too soon

    def __init__(out self, start_ns: UInt64, deadline_ns: UInt64):
        self.cv = Condvar()
        self.clock = _CountingClock(start_ns)
        self.deadline_ns = deadline_ns
        self.returned = AtomicI32(Int32(0))
        self.signalled = AtomicI32(Int32(0))
        self.early = AtomicI32(Int32(0))


def _yield():
    _ = external_call["sched_yield", Int32]()


def _wait_as_the_waiter(mut c: _Cells):
    """tid 0 of both threaded tests: one wait, its answer recorded."""
    if c.cv.wait_until(c.clock, c.deadline_ns):
        c.signalled.store(Int32(1))
    c.returned.store(Int32(1))


struct _SignalDriver[o: MutOrigin](ForkJoinBody):
    var cells: Pointer[_Cells, Self.o]

    def __init__(out self, cells: Pointer[_Cells, Self.o]):
        self.cells = cells

    def run(self, tid: Int) raises:
        ref c = self.cells[]
        if tid == 0:
            _wait_as_the_waiter(c)
            return
        # The waiter has read the clock: it is inside its wait. What the
        # driver sees is recorded and checked after the join, so a wait that
        # ended too soon fails the test instead of leaving the waiter alone.
        while c.clock.read_count() == Int64(0):
            _yield()
        c.early.store(c.returned.load())
        c.cv.notify()


def test_signal_wakes_a_waiter() raises:
    # The limit is UInt64.MAX on a clock that never moves: no time limit can
    # end this wait, only the signal.
    var cells = _Cells(start_ns=UInt64(1_000), deadline_ns=UInt64.MAX)
    var body = _SignalDriver(Pointer(to=cells))
    fork_join(body, 2)
    assert_equal(cells.early.load(), Int32(0), "the wait ended before any signal")
    assert_equal(cells.returned.load(), Int32(1), "the waiter did not return")
    assert_equal(
        cells.signalled.load(), Int32(1), "the wait did not say it was signalled"
    )
    assert_equal(
        cells.clock.manual.now_ns(), UInt64(1_000), "the clock was moved"
    )
    print("  test_signal_wakes_a_waiter PASS")


struct _TimeDriver[o: MutOrigin](ForkJoinBody):
    var cells: Pointer[_Cells, Self.o]

    def __init__(out self, cells: Pointer[_Cells, Self.o]):
        self.cells = cells

    def run(self, tid: Int) raises:
        ref c = self.cells[]
        if tid == 0:
            _wait_as_the_waiter(c)
            return
        # Let the waiter read the unmoved clock several times: each reading
        # after the first follows a wait of the machine's time that ended
        # with the manual clock still short of the limit.
        while c.clock.read_count() < Int64(4) and c.returned.load() == Int32(0):
            _yield()
        c.early.store(c.returned.load())
        # Exactly to the limit: a limit that has been reached has passed.
        c.clock.manual.advance_ns(c.deadline_ns - c.clock.manual.now_ns())


def test_time_limit_wakes_a_waiter() raises:
    var cells = _Cells(start_ns=UInt64(5_000), deadline_ns=UInt64(6_000))
    var body = _TimeDriver(Pointer(to=cells))
    fork_join(body, 2)
    assert_equal(
        cells.early.load(),
        Int32(0),
        "the wait ended before the clock reached its limit",
    )
    assert_equal(cells.returned.load(), Int32(1), "the waiter did not return")
    assert_equal(
        cells.signalled.load(), Int32(0), "a wait nobody signalled said it was"
    )
    assert_true(
        cells.clock.read_count() > Int64(4),
        "the waiter did not read the clock after it was moved",
    )
    print("  test_time_limit_wakes_a_waiter PASS")


def test_signal_before_the_wait_is_not_lost() raises:
    var cv = Condvar()
    var clock = ManualClock(start_ns=UInt64(10_000))
    cv.notify()
    assert_true(
        cv.wait_until(clock, clock.now_ns() + _HOUR_NS),
        "a signal given before the wait was lost",
    )
    cv.notify()
    assert_true(
        cv.wait_until(clock, clock.now_ns()),
        "a signal given before the wait lost to a limit that had passed",
    )
    print("  test_signal_before_the_wait_is_not_lost PASS")


def test_one_wait_takes_the_signal() raises:
    var cv = Condvar()
    var clock = ManualClock(start_ns=UInt64(10_000))
    cv.notify()
    cv.notify()
    assert_true(cv.wait_until(clock, clock.now_ns()), "the first wait")
    assert_false(
        cv.wait_until(clock, clock.now_ns()),
        "a signal ended two waits",
    )
    print("  test_one_wait_takes_the_signal PASS")


def test_a_passed_limit_ends_the_wait() raises:
    var cv = Condvar()
    var clock = ManualClock(start_ns=UInt64(500))
    assert_false(cv.wait_until(clock, UInt64(500)), "a limit equal to now")
    assert_false(cv.wait_until(clock, UInt64(499)), "a limit before now")
    assert_false(cv.wait_until(clock, UInt64(0)), "a limit of 0")
    assert_equal(clock.now_ns(), UInt64(500), "the wait moved the clock")
    print("  test_a_passed_limit_ends_the_wait PASS")


def test_monotonic_clock_wait_ends_by_its_limit() raises:
    # The one test of the production clock: the wait's time limit read from
    # `MonotonicClock`, one millisecond ahead of the machine's clock.
    var cv = Condvar()
    var clock = MonotonicClock()
    var deadline = clock.now_ns() + UInt64(1_000_000)
    assert_false(cv.wait_until(clock, deadline), "nobody signalled this wait")
    assert_true(
        now_ns() >= deadline, "the wait ended before the clock reached its limit"
    )
    print("  test_monotonic_clock_wait_ends_by_its_limit PASS")


def main() raises:
    test_signal_wakes_a_waiter()
    test_time_limit_wakes_a_waiter()
    test_signal_before_the_wait_is_not_lost()
    test_one_wait_takes_the_signal()
    test_a_passed_limit_ends_the_wait()
    test_monotonic_clock_wait_ends_by_its_limit()
    print("OK")
