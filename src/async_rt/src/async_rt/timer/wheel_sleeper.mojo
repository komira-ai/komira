# =============================================================================
# timer/wheel_sleeper.mojo -- retry's `Sleeper` parked on the timer wheel, on
# whichever `Clock` the wheel reads
# =============================================================================
#
# `SleepWheel[C]` is one `TimerWheel` that reads the time from a `Clock` `C`,
# with a fixed number of sleeper places set when it is made. `sleeper()` takes
# a place and returns a `WheelSleeper[C]`, which conforms to retry's
# `Sleeper`. Its `sleep_ms(ms)` schedules a timer at the clock's time plus
# `ms`, then parks the calling thread on a futex word of its own until the
# wheel fires that timer. Dropping the sleeper gives its place back.
#
# Mojo code on this runtime has no `await`: a task runs on a thread, and
# retry's `Sleeper` is a call that returns when the wait is over. So the
# sleeper parks the thread it runs on, as every synchronous wait in async_rt
# does (`Notify.notified`, `AsyncMutex.lock`), but the wake comes from the
# timer wheel and the time from the injected clock, never from the thread's
# own `sleep`.
#
# WHO MOVES THE WHEEL. `fire_due()` reads the clock, advances the wheel to
# that time, and wakes every sleeper whose timer fired. Anyone may call it:
# a test calls it after moving a `ManualClock`. A parked sleeper also calls
# it whenever its own wait runs out, and it waits at most the time left to
# its deadline on the clock (and at most `_MAX_PARK_NS`), so with the
# machine's `MonotonicClock` a sleep ends by itself with nobody else calling
# `fire_due`. With a `ManualClock` a sleeper returns only after the clock has
# reached its deadline, however long it has been parked.
#
# BOUNDED BY CONSTRUCTION. The places are made with the wheel and never grow:
# one more `sleeper()` than there are places is refused by name. A sleeper
# has at most one timer on the wheel, because `sleep_ms` returns only after
# it fired (the park loop's one raising call, `TimerWheel.advance`, raises on
# no path today; if it did, the timer would stay scheduled).
#
# The wheel has no synchronization of its own, so every schedule and advance
# holds `SpinMutex`. A fired timer carries its sleeper's place number in the
# callback's argument; `fire_due` wakes that place. The callback's function
# is never called.
# =============================================================================

from std.memory import ArcPointer

from atomic_alias import AtomicI32
from clock.seam import Clock
from retry.seams import Sleeper
from sync.spin_mutex import SpinMutex

from async_rt.runtime.wake_primitives import wait_on_address, wake_all_by_address
from async_rt.timer.timer_wheel import TimerCallback, TimerWheel


comptime _NS_PER_MS: Int64 = 1_000_000

# The longest one park lasts before the sleeper reads the clock again. It
# bounds the wait of a sleeper whose clock moved forward with nobody calling
# `fire_due`; a clock that only moves when a test moves it is the case.
comptime _MAX_PARK_NS: Int64 = 1_000_000_000

# The shortest park. `wait_on_address` takes 0 to mean "wait forever", and on
# macOS it waits in whole microseconds, so any timeout under 1000 ns would
# become 0 there: a sleeper a few hundred nanoseconds short of its deadline
# would park for good. One microsecond is the least that stays a bound on
# both systems.
comptime _MIN_PARK_NS: Int64 = 1_000


def _never_called(place: UInt64):
    """The function of a sleeper's timer callback: `fire_due` routes a fired
    timer by its argument and never calls this."""
    pass


struct _Place(Movable):
    """One sleeper place: `taken` while a `WheelSleeper` holds it, and the
    futex word its sleeper parks on (`fired` turns 1 when its timer fires)."""

    var taken: AtomicI32
    var fired: AtomicI32

    def __init__(out self):
        self.taken = AtomicI32(Int32(0))
        self.fired = AtomicI32(Int32(0))


struct _WheelState[C: Clock](Movable):
    """What every copy of one `SleepWheel` and its sleepers share."""

    var clock: Self.C
    var lock: SpinMutex
    var wheel: TimerWheel
    var pending: Int
    var places: List[ArcPointer[_Place]]

    def __init__(out self, var clock: Self.C, var places: List[ArcPointer[_Place]]):
        var start = _wheel_time(clock.now_ns())
        self.clock = clock^
        self.lock = SpinMutex()
        self.wheel = TimerWheel(start)
        self.pending = 0
        self.places = places^


def _wheel_time(ns: UInt64) -> Int64:
    """The clock's `UInt64` nanoseconds as the wheel's `Int64`, held at
    `Int64.MAX`."""
    if ns > UInt64(Int64.MAX):
        return Int64.MAX
    return Int64(ns)


def _deadline(now: Int64, ms: Int64) -> Int64:
    """`now` plus `ms` milliseconds (`ms` > 0), held at `Int64.MAX`."""
    if ms > (Int64.MAX - now) // _NS_PER_MS:
        return Int64.MAX
    return now + ms * _NS_PER_MS


def _park_ns(left_ns: Int64) -> Int64:
    """How long a sleeper with `left_ns` to its deadline parks: `left_ns`,
    held between `_MIN_PARK_NS` and `_MAX_PARK_NS`, so never 0."""
    if left_ns > _MAX_PARK_NS:
        return _MAX_PARK_NS
    if left_ns < _MIN_PARK_NS:
        return _MIN_PARK_NS
    return left_ns


def _fire_due[C: Clock](mut state: ArcPointer[_WheelState[C]]) raises -> Int:
    """Advances the wheel to the clock's time and wakes the sleeper of each
    timer that fired. Returns how many fired."""
    var now = _wheel_time(state[].clock.now_ns())
    var fired = List[TimerCallback]()
    state[].lock.lock()
    try:
        fired = state[].wheel.advance(now)
    except e:
        state[].lock.unlock()
        raise e^
    state[].pending -= len(fired)
    state[].lock.unlock()
    for cb in fired:
        ref place = state[].places[Int(cb._arg)]
        place[].fired.store(Int32(1))
        _ = wake_all_by_address(place[].fired)
    return len(fired)


struct SleepWheel[C: Clock](Copyable, Movable):
    """A timer wheel on the clock `C`, with a fixed number of sleeper places.
    Its copies share one wheel."""

    var _state: ArcPointer[_WheelState[Self.C]]

    def __init__(out self, var clock: Self.C, sleepers: Int) raises:
        """A wheel reading `clock`, with room for `sleepers` sleepers at once.
        Raises when `sleepers` is less than 1."""
        if sleepers < 1:
            raise Error(
                "SleepWheel: sleepers must be at least 1, got " + String(sleepers)
            )
        var places = List[ArcPointer[_Place]](capacity=sleepers)
        for _ in range(sleepers):
            places.append(ArcPointer[_Place](_Place()))
        self._state = ArcPointer[_WheelState[Self.C]](
            _WheelState[Self.C](clock^, places^)
        )

    def sleeper(self) raises -> WheelSleeper[Self.C]:
        """A sleeper on this wheel, holding one place until it is dropped.
        Raises when every place is taken."""
        var count = len(self._state[].places)
        for i in range(count):
            var free = Int32(0)
            if self._state[].places[i][].taken.compare_exchange(free, Int32(1)):
                return WheelSleeper[Self.C](self._state, i)
        raise Error("SleepWheel: all " + String(count) + " sleepers are in use")

    def fire_due(mut self) raises -> Int:
        """Advances the wheel to the clock's time and wakes each sleeper whose
        deadline it reached. Returns how many woke."""
        return _fire_due(self._state)

    def pending(mut self) -> Int:
        """How many sleeps are scheduled and not yet fired."""
        self._state[].lock.lock()
        var n = self._state[].pending
        self._state[].lock.unlock()
        return n


struct WheelSleeper[C: Clock](Sleeper):
    """retry's `Sleeper` on a `SleepWheel`: `sleep_ms` parks the calling
    thread until the wheel fires its timer. Holds one place of the wheel
    until it is dropped."""

    var _state: ArcPointer[_WheelState[Self.C]]
    var _place: Int

    def __init__(out self, state: ArcPointer[_WheelState[Self.C]], place: Int):
        self._state = ArcPointer[_WheelState[Self.C]](copy=state)
        self._place = place

    def __deinit__(deinit self):
        self._state[].places[self._place][].taken.store(Int32(0))

    def sleep_ms(mut self, ms: Int64) raises:
        """Returns once the wheel's clock has moved `ms` milliseconds past the
        time of the call. A zero or negative `ms` returns at once."""
        if ms <= 0:
            return
        var place = ArcPointer[_Place](copy=self._state[].places[self._place])
        place[].fired.store(Int32(0))
        var deadline = _deadline(
            _wheel_time(self._state[].clock.now_ns()), ms
        )
        var cb = TimerCallback(_fn=_never_called, _arg=UInt64(self._place))
        self._state[].lock.lock()
        try:
            _ = self._state[].wheel.schedule(deadline, cb)
        except e:
            self._state[].lock.unlock()
            raise e^
        self._state[].pending += 1
        self._state[].lock.unlock()

        while place[].fired.load() == Int32(0):
            _ = _fire_due(self._state)
            if place[].fired.load() != Int32(0):
                break
            var left = deadline - _wheel_time(self._state[].clock.now_ns())
            _ = wait_on_address(
                place[].fired, expected=Int32(0), timeout_ns=_park_ns(left)
            )
