# =============================================================================
# async_rt.work_stealing.idle — parking and waking the workers
# =============================================================================
# The idle protocol of docs/design/work_stealing_runtime.md, "Idle: park after
# one failed steal", after tokio's `runtime/scheduler/multi_thread/idle.rs`:
#
#   state     one atomic word: the workers searching for work (low 32 bits)
#             and the workers not parked (high 32 bits)
#   sleepers  the parked workers, in the order they parked, under `lock`
#   words     one wait word per worker: 1 while it is parked, 0 when a wake
#             took it off `sleepers`. A parked worker waits on its word
#             through `wait_on_address` with no timeout, and never spins.
#
# `notify_one` wakes exactly one worker, and only when no worker is searching
# and some worker is parked; the worker it wakes starts as a searcher. It
# wakes the worker that parked last, unless that one waits in the driver of
# the shared reactor (shared_reactor.mojo) and another is parked: then it
# wakes the one that parked before it, so that while any worker is parked,
# one waits in the driver. A worker that waits in the driver is woken through
# the driver's wake channel, one that waits on its word through the word.
# A worker may start searching only while fewer than half of the workers
# search. Both checks are one compare-and-swap with the change, so the count
# of searchers never passes half the workers (rounded up), even when two
# workers race.
#
# The handshake. A producer pushes its task, then reads `state` with a
# read-modify-write (`notify_one`). A worker that parks changes `state` under
# the lock; if it was the last searcher, it then looks at every queue once
# more (the caller does that, `_work_pending` in worker.mojo). The two
# read-modify-writes are ordered: either the producer sees the parked worker
# and wakes one, or the worker's look comes after the push and sees the task.
#
# The driver handshake. A worker that took the driver reads its word before
# each wait in the driver; `notify_one` stores the word, then reads who holds
# the driver. Both are sequentially consistent, so either the worker sees
# its word cleared and does not wait, or `notify_one` sees it in the driver
# and writes the wake channel.
#
# A worker that comes out of the driver with tasks it took from events, its
# word still 1, takes itself off `sleepers` (`_unpark_self`).
#
# Every lock here is held only to change `state`, `sleepers` and the words
# together; never across a system call. The wakes (`wake_one_by_address`, the
# driver's wake channel) run after the lock is released.
#
# The idle state is reached through an `ArcPointer` that each thread holds
# for itself; a function here takes that handle, never a `mut` reference to
# the shared value, which other threads change during the call.
# =============================================================================

from std.memory import (
    ArcPointer,
    OwnedPointer,
)
from std.memory.alloc import unsafe_alloc

from atomic_alias import (
    AtomicI32,
    AtomicI64,
    AtomicU64,
)
from sync import SpinMutex

from async_rt.runtime.wake_primitives import (
    wait_on_address,
    wake_one_by_address,
)
from async_rt.work_stealing.shared_reactor import SharedReactor


comptime _SEARCH_MASK: UInt64 = 0xFFFF_FFFF
comptime _UNPARK_ONE: UInt64 = UInt64(1) << 32


def _searching(state: UInt64) -> Int:
    return Int(state & _SEARCH_MASK)


def _unparked(state: UInt64) -> Int:
    return Int(state >> 32)


def _new_i32(value: Int32) -> OwnedPointer[AtomicI32]:
    var raw = unsafe_alloc[AtomicI32](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI32 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it.
    raw[] = AtomicI32(value)
    return OwnedPointer[AtomicI32](unsafe_from_raw_pointer=raw)


struct _Idle(Movable, Deinitable):
    """The idle state of one runtime's workers. Every size is fixed when it
    is made: `sleepers` holds at most one entry per worker, and its capacity
    is the worker count."""

    var workers: Int
    var state: OwnedPointer[AtomicU64]
    var lock: SpinMutex
    # Touched only under `lock`.
    var sleepers: List[Int]
    var words: List[OwnedPointer[AtomicI32]]
    # 1 once the runtime shuts down; a parked worker then stops waiting.
    var shutdown: OwnedPointer[AtomicI32]
    var searching_peak: OwnedPointer[AtomicI64]
    # The runtime's shared reactor: who holds its driver, and its wake
    # channel.
    var reactor: SharedReactor

    def __init__(out self, workers: Int, var reactor: SharedReactor):
        """`workers` workers, none parked and none searching."""
        self.workers = workers
        self.reactor = reactor^
        var raw = unsafe_alloc[AtomicU64](1)
        # SAFETY: `raw` is a fresh allocation of one AtomicU64 that only this
        # constructor holds; it is initialised once and handed to the
        # OwnedPointer, which frees it with the idle state.
        raw[] = AtomicU64(UInt64(workers) << 32)
        self.state = OwnedPointer[AtomicU64](unsafe_from_raw_pointer=raw)
        self.lock = SpinMutex()
        self.sleepers = List[Int](capacity=workers)
        self.words = List[OwnedPointer[AtomicI32]](capacity=workers)
        for _ in range(workers):
            self.words.append(_new_i32(Int32(0)))
        self.shutdown = _new_i32(Int32(0))
        var peak = unsafe_alloc[AtomicI64](1)
        # SAFETY: as `raw` above: a fresh allocation of one AtomicI64 that
        # only this constructor holds, handed to the OwnedPointer.
        peak[] = AtomicI64(Int64(0))
        self.searching_peak = OwnedPointer[AtomicI64](
            unsafe_from_raw_pointer=peak
        )


def _notify_one(mut idle: ArcPointer[_Idle]):
    """Wake one parked worker (`_take_sleeper` says which), unless a worker
    is searching (it will find the work) or no worker is parked. The woken
    worker counts as unparked and searching from here on."""
    var n = idle[].workers
    var seen = idle[].state[].fetch_add(UInt64(0))
    if _searching(seen) != 0 or _unparked(seen) >= n:
        return
    idle[].lock.lock()
    var woken = -1
    while True:
        var cur = idle[].state[].load()
        if _searching(cur) != 0 or _unparked(cur) >= n:
            break
        var expected = cur
        if idle[].state[].compare_exchange(expected, cur + _UNPARK_ONE + 1):
            woken = _take_sleeper(idle)
            idle[].words[woken][].store(Int32(0))
            break
    idle[].lock.unlock()
    if woken >= 0:
        _raise_searching_peak(idle, 1)
        _ = wake_one_by_address(idle[].words[woken][])
        if idle[].reactor._driver_holder() == woken:
            idle[].reactor._wake_driver()


def _take_sleeper(mut idle: ArcPointer[_Idle]) -> Int:
    """Take the worker to wake off `sleepers`: the one that parked last,
    or the one before it when the last waits in the driver. The caller
    holds the lock, and `sleepers` is not empty."""
    var last = len(idle[].sleepers) - 1
    var k = last
    if k > 0 and idle[].sleepers[k] == idle[].reactor._driver_holder():
        k -= 1
    var worker = idle[].sleepers[k]
    for j in range(k, last):
        idle[].sleepers[j] = idle[].sleepers[j + 1]
    _ = idle[].sleepers.pop()
    return worker


def _unpark_self(mut idle: ArcPointer[_Idle], worker: Int) -> Bool:
    """`worker`, back from the driver with tasks, takes itself off
    `sleepers` and counts as unparked, not searching. False when a wake
    took it off already (it is then counted searching), or the runtime has
    shut down."""
    idle[].lock.lock()
    if idle[].words[worker][].load() != Int32(1):
        idle[].lock.unlock()
        return False
    var last = len(idle[].sleepers) - 1
    for k in range(last + 1):
        if idle[].sleepers[k] == worker:
            for j in range(k, last):
                idle[].sleepers[j] = idle[].sleepers[j + 1]
            _ = idle[].sleepers.pop()
            break
    idle[].words[worker][].store(Int32(0))
    _ = idle[].state[].fetch_add(_UNPARK_ONE)
    idle[].lock.unlock()
    return True


def _raise_searching_peak(mut idle: ArcPointer[_Idle], searching: Int):
    while True:
        var peak = idle[].searching_peak[].load()
        if Int64(searching) <= peak:
            return
        var expected = peak
        if idle[].searching_peak[].compare_exchange(
            expected, Int64(searching)
        ):
            return


def _try_start_search(mut idle: ArcPointer[_Idle]) -> Bool:
    """Become a searcher if fewer than half of the workers search: True when
    the caller is one now."""
    var n = idle[].workers
    while True:
        var cur = idle[].state[].load()
        var searching = _searching(cur)
        if 2 * searching >= n:
            return False
        var expected = cur
        if idle[].state[].compare_exchange(expected, cur + 1):
            _raise_searching_peak(idle, searching + 1)
            return True


def _end_search(mut idle: ArcPointer[_Idle]) -> Bool:
    """Stop searching; True when the caller was the last searcher."""
    var before = idle[].state[].fetch_sub(UInt64(1))
    return _searching(before) == 1


def _park_worker(
    mut idle: ArcPointer[_Idle], worker: Int, searching: Bool
) -> Bool:
    """Record that `worker` parks: it is no longer unparked (nor searching,
    when it was), it goes on `sleepers`, and its wait word is 1. True when it
    was the last searcher; the caller then looks at every queue once more
    and calls `notify_one` if any holds a task.

    After shutdown (checked under the lock that `_shut_down_idle` takes) the
    worker stays counted unparked and off `sleepers`, since nothing will
    take it off again: `parked_workers` reads 0 once the runtime is down."""
    var searcher = UInt64(1) if searching else UInt64(0)
    idle[].lock.lock()
    if idle[].shutdown[].load() != Int32(0):
        _ = idle[].state[].fetch_sub(searcher)
        idle[].lock.unlock()
        return False
    var before = idle[].state[].fetch_sub(_UNPARK_ONE + searcher)
    idle[].sleepers.append(worker)
    idle[].words[worker][].store(Int32(1))
    idle[].lock.unlock()
    return searching and _searching(before) == 1


def _wait_unparked(mut idle: ArcPointer[_Idle], worker: Int):
    """Wait on `worker`'s word until a wake takes it off `sleepers` or the
    runtime shuts down. A return of the wait with the word still 1 (a signal,
    or a wake meant for an earlier park) waits again."""
    while True:
        if idle[].words[worker][].load() == Int32(0):
            return
        if idle[].shutdown[].load() != Int32(0):
            return
        _ = wait_on_address(idle[].words[worker][], Int32(1))


def _shut_down_idle(mut idle: ArcPointer[_Idle]):
    """Mark the runtime shut down and wake every parked worker. The flag is
    stored before the lock is taken, so a worker that parks after this
    section sees it before it waits."""
    idle[].shutdown[].store(Int32(1))
    idle[].lock.lock()
    var count = len(idle[].sleepers)
    for i in range(count):
        idle[].words[idle[].sleepers[i]][].store(Int32(0))
    idle[].sleepers.clear()
    _ = idle[].state[].fetch_add(UInt64(count) << 32)
    idle[].lock.unlock()
    for w in range(idle[].workers):
        _ = wake_one_by_address(idle[].words[w][])
    idle[].reactor._wake_driver()


def _is_shut_down(idle: ArcPointer[_Idle]) -> Bool:
    return idle[].shutdown[].load() != Int32(0)


def _parked_workers(idle: ArcPointer[_Idle]) -> Int:
    return idle[].workers - _unparked(idle[].state[].load())


def _searching_peak(idle: ArcPointer[_Idle]) -> Int:
    return Int(idle[].searching_peak[].load())
