# =============================================================================
# sync/condvar.mojo -- Condvar
# =============================================================================
#
# A signal one thread gives and another waits for, with a time limit read
# from a `Clock`. It is meant for threads that are not reactor tasks, such as
# a worker thread that waits for an order or for its next step.
#
# STATE. A pthread mutex, a pthread condition variable and one flag, `pending`,
# read and written only while the mutex is held. `notify` sets the flag and
# wakes a waiter; a wait that finds the flag set clears it and returns True.
# So a signal given while nobody waits is kept for the next wait, and several
# signals before one wait end that one wait only.
#
# TIME. `wait_until(clock, deadline_ns)` reads `clock`, and while the reading
# is short of `deadline_ns` it waits on the condition variable for the
# difference (at most an hour at a time), measured on the machine's monotonic
# clock, then reads `clock` again. On `MonotonicClock` that is an ordinary timed wait. On a
# `ManualClock` the machine's time passing does not end the wait: only the
# clock that the test moves to the limit does, at the waiter's next reading,
# which comes at most (limit - previous reading) nanoseconds of machine time
# later: moving the clock does not wake the waiter. A test therefore keeps its
# limits a few microseconds ahead.
#
# PLATFORMS. Linux: the condition variable is set to `CLOCK_MONOTONIC` and
# waits until an absolute time on it (`clock`'s `now_ns()` reads the same
# clock). macOS: `pthread_cond_timedwait_relative_np`, a wait for a relative
# time that a change of the wall clock does not stretch.
#
# FFI-BOUNDARY: this file calls libc's pthread mutex and condition-variable
# functions, and nothing outside it does. Their objects live in one heap
# block, `_Pthread`, which the `Condvar` owns through an `OwnedPointer`: the
# block never moves while the `Condvar` lives (moving the `Condvar` moves the
# pointer, not the block), it is initialised in `__init__`, destroyed by
# `__del__` and freed by the `OwnedPointer` after that. Every pointer passed
# to libc points into that block or at a stack-local timespec; libc keeps no
# pointer after a call returns.
# =============================================================================

from std.ffi import external_call
from std.memory import OwnedPointer, UnsafePointer
from std.sys.info import CompilationTarget

from clock import Clock
from clock import now_ns as _machine_now_ns


# `CLOCK_MONOTONIC` of Linux <time.h> (x86_64 and aarch64 alike), the clock
# `clock`'s `now_ns()` reads on Linux.
comptime _CLOCK_MONOTONIC_LINUX: Int32 = 1
comptime _NS_PER_S = UInt64(1_000_000_000)
# The longest single wait on the condition variable: an hour. A longer time
# left is waited for in several waits, each followed by a reading of the
# clock, so no deadline, however far, overflows a `timespec`.
comptime _LONGEST_WAIT_NS = UInt64(3_600) * _NS_PER_S


struct _Opaque(Movable):
    """64 bytes, 8-aligned: room for any of `pthread_mutex_t` (40 bytes on
    Linux x86_64, 48 on Linux aarch64, 64 on macOS), `pthread_cond_t` (48
    on each) and `pthread_condattr_t` (4 on Linux, 16 on macOS)."""

    var words: SIMD[DType.uint64, 8]

    def __init__(out self):
        self.words = SIMD[DType.uint64, 8](0)


struct _Pthread(Movable):
    """The block libc's objects live in. Never moved once initialised."""

    var mutex: _Opaque
    var cond: _Opaque
    var pending: Bool  # read and written only while `mutex` is held

    def __init__(out self):
        self.mutex = _Opaque()
        self.cond = _Opaque()
        self.pending = False


struct _Timespec:
    """`struct timespec`: two 8-byte integers on x86_64, aarch64 and Darwin."""

    var tv_sec: Int64
    var tv_nsec: Int64

    def __init__(out self, ns: UInt64):
        self.tv_sec = Int64(ns // _NS_PER_S)
        self.tv_nsec = Int64(ns % _NS_PER_S)


struct Condvar(Movable, Deinitable):
    """A signal one thread gives (`notify`) and another waits for
    (`wait_until`), with a time limit read from a `Clock`.

    A signal given while no thread waits is kept for the next wait, and the
    wait that takes it returns at once. One wait takes a signal: signals
    given before a wait end that wait only. To share it between threads,
    reach it through one shared handle (an `ArcPointer`), as `SpinMutex`.
    """

    var _p: OwnedPointer[_Pthread]

    def __init__(out self):
        self._p = OwnedPointer(_Pthread())
        # SAFETY: each pointer is to a field of the block `self._p` owns,
        # with `self`'s origin; the block outlives every call below, and
        # libc keeps neither pointer. A default mutex and a condition
        # variable with no attributes, or with only a clock set, are what
        # glibc and macOS document these calls to accept.
        _ = external_call["pthread_mutex_init", Int32](
            UnsafePointer(to=self._p[].mutex), Int(0)
        )
        comptime if CompilationTarget.is_macos():
            _ = external_call["pthread_cond_init", Int32](
                UnsafePointer(to=self._p[].cond), Int(0)
            )
        else:
            var attr = _Opaque()
            # SAFETY: `attr` is stack-local and outlives these synchronous
            # calls; `pthread_cond_init` copies what it needs from it.
            _ = external_call["pthread_condattr_init", Int32](
                UnsafePointer(to=attr)
            )
            _ = external_call["pthread_condattr_setclock", Int32](
                UnsafePointer(to=attr), _CLOCK_MONOTONIC_LINUX
            )
            _ = external_call["pthread_cond_init", Int32](
                UnsafePointer(to=self._p[].cond), UnsafePointer(to=attr)
            )
            _ = external_call["pthread_condattr_destroy", Int32](
                UnsafePointer(to=attr)
            )

    def __del__(deinit self):
        # SAFETY: as in `__init__`. No thread waits on a `Condvar` that is
        # being destroyed: the waiters reach it through the handle that keeps
        # it alive.
        _ = external_call["pthread_cond_destroy", Int32](
            UnsafePointer(to=self._p[].cond)
        )
        _ = external_call["pthread_mutex_destroy", Int32](
            UnsafePointer(to=self._p[].mutex)
        )

    def notify(mut self):
        """Gives the signal: it ends the current wait, or the next one if no
        thread waits now."""
        self._lock()
        self._p[].pending = True
        # SAFETY: as in `__init__`.
        _ = external_call["pthread_cond_signal", Int32](
            UnsafePointer(to=self._p[].cond)
        )
        self._unlock()

    def wait_until[C: Clock](mut self, clock: C, deadline_ns: UInt64) -> Bool:
        """Waits until the signal is given or `clock` reaches `deadline_ns`.

        True when a signal ended the wait (a signal given before the call
        included), False when `clock` read `deadline_ns` or later first. A
        signal that is waiting when the limit has already passed still ends
        the wait with True. The machine's time passing does not end the wait
        by itself: only a reading of `clock` does.
        """
        while True:
            var now = clock.now_ns()
            if now >= deadline_ns:
                return self._take(UInt64(0))
            if self._take(deadline_ns - now):
                return True

    def _take(mut self, wait_ns: UInt64) -> Bool:
        """Takes the signal: at once if it is waiting, otherwise after one
        wait of at most `wait_ns` nanoseconds of the machine's monotonic time
        (none for 0). True when the signal was taken. A wait that ends
        without the signal (its time is up, or a spurious wake) returns
        False, and the caller reads its clock again."""
        self._lock()
        if not self._p[].pending and wait_ns > 0:
            self._wait_ns(wait_ns)
        var taken = self._p[].pending
        self._p[].pending = False
        self._unlock()
        return taken

    def _wait_ns(mut self, wait_ns: UInt64):
        """One wait on the condition variable, with the mutex held, of
        `wait_ns` nanoseconds or `_LONGEST_WAIT_NS`, whichever is less."""
        var for_ns = wait_ns
        if for_ns > _LONGEST_WAIT_NS:
            for_ns = _LONGEST_WAIT_NS
        comptime if CompilationTarget.is_macos():
            var relative = _Timespec(for_ns)
            # SAFETY: as in `__init__`; `relative` is stack-local and
            # outlives the call.
            _ = external_call["pthread_cond_timedwait_relative_np", Int32](
                UnsafePointer(to=self._p[].cond),
                UnsafePointer(to=self._p[].mutex),
                UnsafePointer(to=relative),
            )
        else:
            var until = _Timespec(_machine_now_ns() + for_ns)
            # SAFETY: as in `__init__`; `until` is stack-local and outlives
            # the call.
            _ = external_call["pthread_cond_timedwait", Int32](
                UnsafePointer(to=self._p[].cond),
                UnsafePointer(to=self._p[].mutex),
                UnsafePointer(to=until),
            )

    def _lock(mut self):
        # SAFETY: as in `__init__`.
        _ = external_call["pthread_mutex_lock", Int32](
            UnsafePointer(to=self._p[].mutex)
        )

    def _unlock(mut self):
        # SAFETY: as in `__init__`.
        _ = external_call["pthread_mutex_unlock", Int32](
            UnsafePointer(to=self._p[].mutex)
        )
