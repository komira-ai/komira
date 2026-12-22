# =============================================================================
# test_wheel_sleeper.mojo
# =============================================================================
#
# `SleepWheel` and `WheelSleeper` (timer/wheel_sleeper.mojo): retry's
# `Sleeper` parked on the timer wheel, on whichever `Clock` the wheel was made
# with. With a `ManualClock` nothing wakes a sleeper but the test moving the
# clock, so no case sleeps for real or reads the time.
#
# A sleeper parks the thread that calls it, so each sleep runs as a job on an
# I/O lane thread (`submit_blocking`) while the test thread moves the clock.
# The cases:
#   * the sleeper wakes on the manual clock: it is still parked one
#     millisecond before its deadline and returns once the clock reaches it;
#   * two sleepers with different deadlines: moving the clock to the first
#     wakes that one only;
#   * a zero or negative wait returns at once and schedules nothing;
#   * the wheel holds a fixed number of sleepers: one more is refused by
#     name, and a dropped sleeper's place is free again;
#   * fewer than one sleeper is refused when the wheel is made;
#   * `fire_due` with nothing scheduled fires nothing;
#   * a park is never shorter than one microsecond (a shorter one is
#     "forever" on macOS) nor longer than a second;
#   * on the machine's monotonic clock a sleep returns by itself: the parked
#     sleeper moves the wheel when its own wait runs out (the case asserts
#     only that it returns, never how long it took).
# =============================================================================

from std.memory import ArcPointer
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from clock.seam import ManualClock, MonotonicClock

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK
from async_rt.runtime.io_lane import IO_SUBMIT_OK, IoWork, submit_blocking
from async_rt.runtime.runtime import PLACEMENT_FIXED, PerCoreAsyncRuntime
from async_rt.timer.wheel_sleeper import SleepWheel, WheelSleeper, _park_ns


comptime _MS: UInt64 = 1_000_000


def _noop_sink_factory() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


def _lane(io_threads: Int) raises -> PerCoreAsyncRuntime[NoopSink]:
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    rt.attach_workers(1, _noop_sink_factory, BACKEND_MOCK)
    rt.attach_io_workers(io_threads, _noop_sink_factory, BACKEND_MOCK)
    rt.start()
    return rt^


struct _Sleep(IoWork):
    """Sleeps `ms` on its sleeper."""

    var sleeper: WheelSleeper[ManualClock]
    var ms: Int64

    def __init__(out self, var sleeper: WheelSleeper[ManualClock], ms: Int64):
        self.sleeper = sleeper^
        self.ms = ms

    def run(mut self) raises:
        self.sleeper.sleep_ms(self.ms)


struct _SleepOnMachineClock(IoWork):
    """Sleeps `ms` on a sleeper of the machine's monotonic clock."""

    var sleeper: WheelSleeper[MonotonicClock]
    var ms: Int64

    def __init__(
        out self, var sleeper: WheelSleeper[MonotonicClock], ms: Int64
    ):
        self.sleeper = sleeper^
        self.ms = ms

    def run(mut self) raises:
        self.sleeper.sleep_ms(self.ms)


def _wait_for_pending(mut wheel: SleepWheel[ManualClock], want: Int):
    """Spins until `want` sleeps are scheduled on the wheel."""
    while wheel.pending() < want:
        pass


def test_sleeper_wakes_on_the_manual_clock() raises:
    """A 50 ms sleep: one millisecond short of the deadline the sleeper is
    still parked and `fire_due` fires nothing; once the clock reaches the
    deadline the sleep returns."""
    var clock = ManualClock(start_ns=UInt64(7) * _MS)
    var wheel = SleepWheel[ManualClock](clock.copy(), sleepers=1)
    var rt = _lane(1)

    var sub = submit_blocking(rt.dispatcher(), _Sleep(wheel.sleeper(), 50))
    assert_equal(sub.status, IO_SUBMIT_OK)
    var ticket = sub.take_ticket()
    _wait_for_pending(wheel, 1)

    clock.advance_ns(UInt64(49) * _MS)
    assert_equal(wheel.fire_due(), 0)
    assert_false(ticket.is_done())
    assert_equal(wheel.pending(), 1)

    clock.advance_ns(_MS)
    _ = wheel.fire_due()
    _ = ticket^.wait()
    assert_equal(wheel.pending(), 0)
    rt.shutdown()


def test_moving_to_the_first_deadline_wakes_only_that_sleeper() raises:
    """Sleeps of 10 ms and 30 ms from the same moment: at 10 ms the first
    returns and the second stays parked; at 30 ms the second returns."""
    var clock = ManualClock()
    var wheel = SleepWheel[ManualClock](clock.copy(), sleepers=2)
    var rt = _lane(2)

    var short = submit_blocking(rt.dispatcher(), _Sleep(wheel.sleeper(), 10))
    var long = submit_blocking(rt.dispatcher(), _Sleep(wheel.sleeper(), 30))
    var short_ticket = short.take_ticket()
    var long_ticket = long.take_ticket()
    _wait_for_pending(wheel, 2)

    clock.advance_ns(UInt64(10) * _MS)
    _ = wheel.fire_due()
    _ = short_ticket^.wait()
    assert_false(long_ticket.is_done())
    assert_equal(wheel.pending(), 1)

    clock.advance_ns(UInt64(20) * _MS)
    _ = wheel.fire_due()
    _ = long_ticket^.wait()
    assert_equal(wheel.pending(), 0)
    rt.shutdown()


def test_zero_or_negative_wait_returns_at_once() raises:
    """`sleep_ms(0)` and `sleep_ms(-5)` return on the calling thread with
    the clock unmoved, and schedule nothing."""
    var wheel = SleepWheel[ManualClock](ManualClock(), sleepers=1)
    var sleeper = wheel.sleeper()
    sleeper.sleep_ms(0)
    sleeper.sleep_ms(-5)
    assert_equal(wheel.pending(), 0)
    _ = sleeper^


def test_one_sleeper_past_the_fixed_count_is_refused() raises:
    """A wheel made for two sleepers hands out two; the third is refused
    with a message naming the count. Dropping one frees its place."""
    var wheel = SleepWheel[ManualClock](ManualClock(), sleepers=2)
    var first = wheel.sleeper()
    var second = wheel.sleeper()
    var message = String()
    try:
        _ = wheel.sleeper()
    except e:
        message = String(e)
    assert_equal(message, "SleepWheel: all 2 sleepers are in use")

    _ = first^
    var third = wheel.sleeper()
    _ = second^
    _ = third^


def test_fewer_than_one_sleeper_is_refused() raises:
    """A wheel for no sleepers is a configuration mistake, refused when the
    wheel is made."""
    var message = String()
    try:
        _ = SleepWheel[ManualClock](ManualClock(), sleepers=0)
    except e:
        message = String(e)
    assert_equal(message, "SleepWheel: sleepers must be at least 1, got 0")


def test_fire_due_with_nothing_scheduled_fires_nothing() raises:
    """With no sleeper parked, moving the clock and firing changes nothing."""
    var clock = ManualClock()
    var wheel = SleepWheel[ManualClock](clock.copy(), sleepers=1)
    clock.advance_ns(UInt64(1000) * _MS)
    assert_equal(wheel.fire_due(), 0)
    assert_equal(wheel.pending(), 0)


def test_sleep_on_the_machine_clock_returns_by_itself() raises:
    """With `MonotonicClock` and no one calling `fire_due`, a 1 ms sleep
    returns: the parked sleeper moves the wheel itself when its own wait
    runs out."""
    var wheel = SleepWheel[MonotonicClock](MonotonicClock(), sleepers=1)
    var rt = _lane(1)
    var sub = submit_blocking(
        rt.dispatcher(), _SleepOnMachineClock(wheel.sleeper(), 1)
    )
    _ = sub.take_ticket().wait()
    assert_equal(wheel.pending(), 0)
    rt.shutdown()


def test_a_park_is_never_shorter_than_a_microsecond_nor_longer_than_a_second() raises:
    """The park of a sleeper close to its deadline is 1000 ns, never less:
    macOS waits in whole microseconds and takes 0 for "forever", so a shorter
    timeout would park a sleeper for good. A far deadline parks one second at
    most, and anything between parks the time left."""
    assert_equal(_park_ns(Int64(1)), Int64(1_000))
    assert_equal(_park_ns(Int64(999)), Int64(1_000))
    assert_equal(_park_ns(Int64(0)), Int64(1_000))
    assert_equal(_park_ns(Int64(-5)), Int64(1_000))
    assert_equal(_park_ns(Int64(1_000)), Int64(1_000))
    assert_equal(_park_ns(Int64(250_000)), Int64(250_000))
    assert_equal(_park_ns(Int64(1_000_000_000)), Int64(1_000_000_000))
    assert_equal(_park_ns(Int64.MAX), Int64(1_000_000_000))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
