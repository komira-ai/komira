# =============================================================================
# seam.mojo -- the `Clock` trait, the machine's monotonic clock behind it, and a
# manual clock a test moves by hand
# =============================================================================
#
# Code that decides by the time (a deadline, a timeout, the age of a thing)
# takes a `Clock` instead of calling `now_ns()`. Production hands it
# `MonotonicClock`; a test hands it a `ManualClock` and moves the time with
# `advance_ns`, so no test sleeps and none asserts on how long something took.
#
# The unit is the package's: nanoseconds as `UInt64`, on a clock that never goes
# backwards. Only differences between two readings of one clock mean anything.
#
# `ManualClock` is a handle: its copies share one time, so a test keeps a copy
# and moves the time of the copy it handed to the code under test. The time is
# one atomic cell, so the clock may be read and advanced from any thread.
# =============================================================================

from std.atomic import Atomic
from std.memory import ArcPointer

from .clock import now_ns as _machine_now_ns


trait Clock(Movable, Deinitable):
    """A monotonic source of nanoseconds. The origin is the clock's own: only
    the difference of two readings of one clock means anything."""

    def now_ns(self) -> UInt64:
        """The time, in nanoseconds since the clock's origin. Never less than
        an earlier reading of the same clock."""
        ...


struct MonotonicClock(Clock, Copyable, Movable, Deinitable):
    """The machine's monotonic clock: each reading is `now_ns()`. Its copies,
    and every `MonotonicClock`, read the same time."""

    def __init__(out self):
        pass

    def now_ns(self) -> UInt64:
        return _machine_now_ns()


struct _ManualTime(Movable):
    """The time every copy of one `ManualClock` reads."""

    var ns: Atomic[UInt64]

    def __init__(out self, start_ns: UInt64):
        self.ns = Atomic[UInt64](start_ns)


@always_inline
def _saturating_add(a: UInt64, b: UInt64) -> UInt64:
    """`a + b`, or `UInt64.MAX` where the sum would wrap."""
    if b > UInt64.MAX - a:
        return UInt64.MAX
    return a + b


struct ManualClock(Clock, Copyable, Movable, Deinitable):
    """A clock that moves only when `advance_ns` moves it.

    It reads `start_ns` (0 by default) when made. Reading it never moves it,
    and nothing else does: it does not follow the machine's clock, and there is
    no way to set it, so it never goes backwards. Its copies share one time:
    `copy()` hands the code under test a clock the test still moves. An advance
    that would pass `UInt64.MAX` stops there instead of wrapping round.
    """

    var _time: ArcPointer[_ManualTime]

    def __init__(out self, start_ns: UInt64 = 0):
        self._time = ArcPointer(_ManualTime(start_ns))

    def now_ns(self) -> UInt64:
        return self._time[].ns.load()

    def advance_ns(self, by_ns: UInt64):
        """Move the time of this clock and of every copy of it forward by
        `by_ns`. Advances from several threads at once all land."""
        self._advance_from(self._time[].ns.load(), by_ns)

    def _advance_from(self, seen_ns: UInt64, by_ns: UInt64):
        """Add `by_ns` to the time, starting from the guess `seen_ns`: when
        another advance moved the time since the guess was read, the swap
        fails, and the sum is taken again from the time as it now is."""
        var expected = seen_ns
        while True:
            var moved = _saturating_add(expected, by_ns)
            if self._time[].ns.compare_exchange(expected, moved):
                return
            expected = self._time[].ns.load()
