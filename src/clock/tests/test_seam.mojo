# =============================================================================
# test_seam.mojo -- the `Clock` trait, `MonotonicClock` and `ManualClock`
# =============================================================================
#
# Runs on Linux and macOS.
#
# Verifies:
#   1. A manual clock reads its start (0 by default) and stands still: reading
#      it does not move it, and the machine's clock moving does not move it.
#   2. It moves by exactly what `advance_ns` asks, an advance of 0 included.
#   3. Its copies share one time, in both directions; a clock made apart from
#      it does not.
#   4. Code that holds it as a `Clock` sees the test's advances.
#   5. An advance past `UInt64.MAX` stops at `UInt64.MAX` and never wraps.
#   6. Advances from several threads at once all land.
#   7. An advance whose first swap loses to another advance tries again from
#      the time as it now is, and adds its amount once.
#   8. `MonotonicClock` reads the machine's monotonic clock, through the trait
#      too, and never goes backwards.
# =============================================================================

from std.testing import assert_equal, assert_true

from fork_join import ForkJoinBody, fork_join

from clock import Clock, ManualClock, MonotonicClock, now_ns


def _read[C: Clock](clock: C) -> UInt64:
    """A reading taken through the trait, as code under test takes it."""
    return clock.now_ns()


struct _Deadline[C: Clock](Movable):
    """Code under test: owns its clock and judges a deadline by it."""

    var clock: Self.C
    var at_ns: UInt64

    def __init__(out self, var clock: Self.C, after_ns: UInt64):
        self.at_ns = clock.now_ns() + after_ns
        self.clock = clock^

    def passed(self) -> Bool:
        return self.clock.now_ns() >= self.at_ns


def test_manual_clock_reads_its_start() raises:
    assert_equal(ManualClock().now_ns(), UInt64(0), "starts at 0 by default")
    assert_equal(
        ManualClock(start_ns=UInt64(42)).now_ns(),
        UInt64(42),
        "starts where it is told",
    )
    print("  test_manual_clock_reads_its_start PASS")


def test_manual_clock_stands_still_until_moved() raises:
    var clock = ManualClock(start_ns=UInt64(1000))
    for _ in range(1000):
        assert_equal(clock.now_ns(), UInt64(1000), "a read does not move it")
    # Wait for the machine's clock to tick; the loop ends on the machine
    # clock's own progress, so no duration is asserted.
    var machine = now_ns()
    while now_ns() == machine:
        pass
    assert_equal(
        clock.now_ns(), UInt64(1000), "the machine's clock does not move it"
    )
    print("  test_manual_clock_stands_still_until_moved PASS")


def test_manual_clock_moves_by_exactly_the_advance() raises:
    var clock = ManualClock(start_ns=UInt64(5))
    clock.advance_ns(UInt64(7))
    assert_equal(clock.now_ns(), UInt64(12), "moved by 7")
    clock.advance_ns(UInt64(0))
    assert_equal(clock.now_ns(), UInt64(12), "an advance of 0 moves nothing")
    clock.advance_ns(UInt64(1_000_000_000))
    assert_equal(clock.now_ns(), UInt64(1_000_000_012), "moved by a second")
    print("  test_manual_clock_moves_by_exactly_the_advance PASS")


def test_manual_clock_copies_share_one_time() raises:
    var clock = ManualClock()
    var copy = clock.copy()
    clock.advance_ns(UInt64(3))
    assert_equal(copy.now_ns(), UInt64(3), "the copy sees the original's advance")
    copy.advance_ns(UInt64(4))
    assert_equal(clock.now_ns(), UInt64(7), "the original sees the copy's advance")
    var apart = ManualClock()
    apart.advance_ns(UInt64(100))
    assert_equal(clock.now_ns(), UInt64(7), "a clock made apart has its own time")
    assert_equal(apart.now_ns(), UInt64(100), "and moves on its own")
    print("  test_manual_clock_copies_share_one_time PASS")


def test_manual_clock_held_as_a_clock_by_code_under_test() raises:
    var clock = ManualClock()
    var deadline = _Deadline(clock.copy(), UInt64(50))
    assert_equal(_read(clock), UInt64(0), "read through the trait")
    assert_true(not deadline.passed(), "not passed before the test moves time")
    clock.advance_ns(UInt64(49))
    assert_true(not deadline.passed(), "not passed one nanosecond short")
    clock.advance_ns(UInt64(1))
    assert_true(deadline.passed(), "passed once the test moved time to it")
    assert_equal(_read(deadline.clock), UInt64(50), "the held clock reads 50")
    print("  test_manual_clock_held_as_a_clock_by_code_under_test PASS")


def test_manual_clock_advance_stops_at_max() raises:
    var clock = ManualClock(start_ns=UInt64.MAX - UInt64(5))
    clock.advance_ns(UInt64(5))
    assert_equal(clock.now_ns(), UInt64.MAX, "an advance to exactly MAX lands")
    clock.advance_ns(UInt64(1))
    assert_equal(clock.now_ns(), UInt64.MAX, "an advance past MAX stops at MAX")
    var near = ManualClock(start_ns=UInt64(10))
    near.advance_ns(UInt64.MAX)
    assert_equal(near.now_ns(), UInt64.MAX, "MAX itself does not wrap round")
    print("  test_manual_clock_advance_stops_at_max PASS")


comptime _THREADS = 4
comptime _ADVANCES_PER_THREAD = 10_000


struct _Advancer(ForkJoinBody):
    """Each thread advances its copy of one clock by 1, many times."""

    var clock: ManualClock

    def __init__(out self, clock: ManualClock):
        self.clock = clock.copy()

    def run(self, tid: Int) raises:
        for _ in range(_ADVANCES_PER_THREAD):
            self.clock.advance_ns(UInt64(1))


def test_manual_clock_concurrent_advances_all_land() raises:
    var clock = ManualClock()
    var body = _Advancer(clock)
    fork_join(body, _THREADS)
    assert_equal(
        clock.now_ns(),
        UInt64(_THREADS * _ADVANCES_PER_THREAD),
        "every advance of every thread landed",
    )
    print("  test_manual_clock_concurrent_advances_all_land PASS")


def test_manual_clock_advance_retries_from_the_current_time() raises:
    # The guess 0 is stale: the time is 20. The first swap fails, and the
    # advance is taken again from 20, once.
    var clock = ManualClock(start_ns=UInt64(20))
    clock._advance_from(UInt64(0), UInt64(3))
    assert_equal(clock.now_ns(), UInt64(23), "3 added once, to the current time")
    print("  test_manual_clock_advance_retries_from_the_current_time PASS")


def test_monotonic_clock_reads_the_machine_clock() raises:
    var clock = MonotonicClock()
    var before = now_ns()
    var reading = clock.now_ns()
    var after = now_ns()
    assert_true(before > UInt64(0), "the machine's clock answers")
    assert_true(reading >= before, "not below the machine's clock")
    assert_true(reading <= after, "not above the machine's clock")
    var through_trait = _read(clock)
    assert_true(through_trait >= after, "read through the trait, in order")
    assert_true(_read(clock.copy()) >= through_trait, "a copy reads the same clock")
    var prev = clock.now_ns()
    for _ in range(1000):
        var cur = clock.now_ns()
        assert_true(cur >= prev, "never goes backwards")
        prev = cur
    print("  test_monotonic_clock_reads_the_machine_clock PASS")


def main() raises:
    print("test_seam")
    print("=========")
    test_manual_clock_reads_its_start()
    test_manual_clock_stands_still_until_moved()
    test_manual_clock_moves_by_exactly_the_advance()
    test_manual_clock_copies_share_one_time()
    test_manual_clock_held_as_a_clock_by_code_under_test()
    test_manual_clock_advance_stops_at_max()
    test_manual_clock_concurrent_advances_all_land()
    test_manual_clock_advance_retries_from_the_current_time()
    test_monotonic_clock_reads_the_machine_clock()
    print()
    print("ALL TESTS PASS")
