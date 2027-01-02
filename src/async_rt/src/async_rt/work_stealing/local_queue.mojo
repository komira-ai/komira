# =============================================================================
# async_rt.work_stealing.local_queue — a worker's LIFO slot and local ring
# =============================================================================
# The per-worker queues of docs/design/work_stealing_runtime.md, "Queues and
# stealing":
#
#   LIFO slot   one task, touched only by its worker. A push into a full slot
#               moves the task already there to the back of the ring. It is
#               never stolen.
#   local ring  256 slots. Its worker pushes at the back and pops at the
#               front; other workers steal half of it from the front. A push
#               into a full ring moves the 128 oldest tasks and the new one to
#               the global queue in one batch.
#
# The ring is tokio's `runtime/scheduler/multi_thread/queue.rs`. Three
# positions count pushes and pops, and wrap at 2^32:
#
#   tail   the next slot the owner pushes to. Only the owner stores it.
#   real   the next slot a pop or a steal takes.
#   steal  the first slot a steal in progress still reads; equal to `real`
#          when no steal is in progress.
#
# `real` and `steal` share one atomic word, `head` (steal in the high half),
# so a pop or a steal claims slots with one compare-and-swap. A stealer first
# moves `real` past the slots it takes, then moves the tasks, then moves
# `steal` up to `real`. Until then the owner does not reuse those slots: a push
# counts the ring as full from `steal`, not from `real`. At most one steal is
# in progress at a time: a steal that finds `steal != real` gives up.
#
# Each `LocalQueue` and `Stealer` is a handle that one thread holds; the ring
# behind them is shared through `ArcPointer`.
#
# A slot is written by the owner before it publishes `tail`, and read only by
# the thread whose compare-and-swap on `head` claimed it, so no slot is touched
# by two threads at once. The atomics use the default (sequentially
# consistent) ordering, which is at least the acquire and release that tokio
# uses.
#
# Every size is fixed when the queue is made: the ring's 256 slots are made
# once and never grow.
# =============================================================================

from std.builtin.swap import swap
from std.memory import (
    ArcPointer,
    OwnedPointer,
)
from std.memory.alloc import unsafe_alloc

from atomic_alias import (
    AtomicU32,
    AtomicU64,
)

from async_rt.work_stealing.global_queue import GlobalQueue
from async_rt.work_stealing.task_cell import (
    Notified,
    StealableTask,
    _TaskList,
)


# The slots of a worker's ring.
comptime LOCAL_RING_CAPACITY: Int = 256

# The tasks a push into a full ring moves to the global queue, besides the
# new one. It is also the most tasks a pull from the global queue takes.
comptime LOCAL_RING_OVERFLOW: Int = LOCAL_RING_CAPACITY // 2

comptime _MASK: UInt32 = UInt32(LOCAL_RING_CAPACITY - 1)


def _unpack_real(head: UInt64) -> UInt32:
    return UInt32(head & UInt64(0xFFFF_FFFF))


def _unpack_steal(head: UInt64) -> UInt32:
    return UInt32(head >> 32)


def _pack(steal: UInt32, real: UInt32) -> UInt64:
    return (UInt64(steal) << 32) | UInt64(real)


def _new_u64() -> OwnedPointer[AtomicU64]:
    var raw = unsafe_alloc[AtomicU64](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicU64 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it.
    raw[] = AtomicU64(UInt64(0))
    return OwnedPointer[AtomicU64](unsafe_from_raw_pointer=raw)


def _new_u32() -> OwnedPointer[AtomicU32]:
    var raw = unsafe_alloc[AtomicU32](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicU32 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it.
    raw[] = AtomicU32(UInt32(0))
    return OwnedPointer[AtomicU32](unsafe_from_raw_pointer=raw)


struct _Ring[T: StealableTask](Movable, Deinitable):
    """The ring a worker shares with its stealers, through `ArcPointer`."""

    var head: OwnedPointer[AtomicU64]
    var tail: OwnedPointer[AtomicU32]
    var slots: List[Optional[Notified[Self.T]]]

    def __init__(out self):
        self.head = _new_u64()
        self.tail = _new_u32()
        self.slots = List[Optional[Notified[Self.T]]](
            capacity=LOCAL_RING_CAPACITY
        )
        for _ in range(LOCAL_RING_CAPACITY):
            self.slots.append(Optional[Notified[Self.T]]())


# The ring is reached through a handle's `ArcPointer`, never through a method
# of `_Ring` itself: a `mut` method on the shared value would tell the compiler
# that no other thread touches it during the call, and the ring's other slots
# and its positions change under it.


def _take_slot[
    T: StealableTask
](mut ring: ArcPointer[_Ring[T]], pos: UInt32) -> Notified[T]:
    """The task at `pos`. The caller has claimed the slot."""
    return ring[].slots[Int(pos & _MASK)].take()


def _put_slot[
    T: StealableTask
](mut ring: ArcPointer[_Ring[T]], pos: UInt32, var task: Notified[T]):
    """Store `task` at `pos`. The caller owns the free slot."""
    ring[].slots[Int(pos & _MASK)] = Optional[Notified[T]](task^)


def _ring_len[T: StealableTask](ring: ArcPointer[_Ring[T]]) -> Int:
    """Tasks in the ring that no pop or steal has claimed. `tail` is read
    after `head`, so it is never behind `real`."""
    var real = _unpack_real(ring[].head[].load())
    return Int(ring[].tail[].load() - real)


struct LocalQueue[T: StealableTask](Movable, Deinitable):
    """One worker's queues: its LIFO slot and its local ring.

    Only its worker calls these methods. Other workers reach the ring through
    a `Stealer` (`stealer()`), which shares it; the ring lives until the last
    of them is dropped. A push never fails: a full slot moves its task to the
    ring, and a full ring moves half of itself to the global queue."""

    var _ring: ArcPointer[_Ring[Self.T]]
    var _lifo: Optional[Notified[Self.T]]

    def __init__(out self):
        self._ring = ArcPointer[_Ring[Self.T]](_Ring[Self.T]())
        self._lifo = Optional[Notified[Self.T]]()

    def stealer(self) -> Stealer[Self.T]:
        """A handle other workers steal from this ring with."""
        return Stealer[Self.T](ArcPointer[_Ring[Self.T]](copy=self._ring))

    def len(self) -> Int:
        """The tasks in the ring; the LIFO slot is not counted."""
        return _ring_len(self._ring)

    def remaining_slots(self) -> Int:
        """The ring slots a push can fill before the ring overflows. A steal
        in progress still holds the slots it reads."""
        var steal = _unpack_steal(self._ring[].head[].load())
        return LOCAL_RING_CAPACITY - Int(self._ring[].tail[].load() - steal)

    # -- the LIFO slot --------------------------------------------------------

    def push_lifo(
        mut self, var task: Notified[Self.T], mut global_q: GlobalQueue[Self.T]
    ) -> Bool:
        """Put `task` in the LIFO slot, to run next. True when the slot held
        a task, which moved on as `push_back` moves a task: to the back of
        the ring, or with the overflow to the global queue when the ring is
        full (the runtime then wakes another worker). False when the slot
        was empty."""
        var earlier = Optional[Notified[Self.T]](task^)
        swap(earlier, self._lifo)
        if not earlier:
            return False
        self.push_back(earlier.take(), global_q)
        return True

    def pop_lifo(mut self) -> Optional[Notified[Self.T]]:
        """The task in the LIFO slot, which is left empty; nothing when it
        is empty."""
        var task = Optional[Notified[Self.T]]()
        swap(task, self._lifo)
        return task^

    # -- the ring -------------------------------------------------------------

    def push_back(
        mut self, var task: Notified[Self.T], mut global_q: GlobalQueue[Self.T]
    ):
        """Put `task` at the back of the ring. When the ring is full, the 128
        oldest tasks and `task` go to the back of the global queue in one
        batch, oldest first. When the ring is full because a steal is in
        progress, only `task` goes there: the steal frees half the ring."""
        while True:
            var head = self._ring[].head[].load()
            var steal = _unpack_steal(head)
            var real = _unpack_real(head)
            var tail = self._ring[].tail[].load()
            if Int(tail - steal) < LOCAL_RING_CAPACITY:
                _put_slot(self._ring, tail, task^)
                self._ring[].tail[].store(tail + 1)
                return
            if steal != real:
                global_q.push(task^)
                return
            # Claim the oldest half. A pop or a steal that moved `head` since
            # the load makes the claim fail; then the ring has room.
            var batch_end = real + UInt32(LOCAL_RING_OVERFLOW)
            var expected = head
            if self._ring[].head[].compare_exchange(
                expected, _pack(batch_end, batch_end)
            ):
                var batch = _TaskList[Self.T]()
                var pos = real
                while pos != batch_end:
                    batch.push_back(_take_slot(self._ring, pos))
                    pos += 1
                batch.push_back(task^)
                global_q._push_list(batch)
                return

    def pop(mut self) -> Optional[Notified[Self.T]]:
        """The task at the front of the ring; nothing when it is empty."""
        var head = self._ring[].head[].load()
        while True:
            var steal = _unpack_steal(head)
            var real = _unpack_real(head)
            var tail = self._ring[].tail[].load()
            if real == tail:
                return Optional[Notified[Self.T]]()
            var next_real = real + 1
            # With no steal in progress, `steal` moves with `real`.
            var next_steal = next_real if steal == real else steal
            var expected = head
            if self._ring[].head[].compare_exchange(
                expected, _pack(next_steal, next_real)
            ):
                var task = _take_slot(self._ring, real)
                return Optional[Notified[Self.T]](task^)
            head = expected

    # -- the global queue -----------------------------------------------------

    def pull_from(
        mut self, mut global_q: GlobalQueue[Self.T], max: Int
    ) -> Optional[Notified[Self.T]]:
        """Take `min(max, remaining_slots(), 128)` tasks from the front of the
        global queue under one lock: return the first, to run now, and put
        the others at the back of the ring, in order. Nothing when that
        number is 0 or the global queue is empty. The runtime passes the
        design's `len / workers + 1` as `max`."""
        var n = min(min(max, self.remaining_slots()), LOCAL_RING_OVERFLOW)
        if n <= 0:
            return Optional[Notified[Self.T]]()
        var batch = global_q._pop_list(n)
        var first = batch.pop_front()
        # The ring has room for each: only this thread pushes to it, and
        # pops and steals only free slots.
        var tail = self._ring[].tail[].load()
        while True:
            var next = batch.pop_front()
            if not next:
                break
            _put_slot(self._ring, tail, next.take())
            tail += 1
        self._ring[].tail[].store(tail)
        return first^


struct Stealer[T: StealableTask](Movable, Deinitable):
    """A handle to another worker's ring, to steal from it. Any thread may
    hold one; `LocalQueue.stealer` makes one for each thread that steals."""

    var _ring: ArcPointer[_Ring[Self.T]]

    def __init__(out self, var ring: ArcPointer[_Ring[Self.T]]):
        self._ring = ring^

    def len(self) -> Int:
        """The tasks in the ring that a pop or a steal can still take."""
        return _ring_len(self._ring)

    def steal_into(
        mut self, mut dst: LocalQueue[Self.T]
    ) -> Optional[Notified[Self.T]]:
        """Steal half of this ring into `dst`, the thief's own queue: of the
        `n` tasks in the ring, take the `n - n/2` oldest. Return the newest
        of those, to run now, and put the others at the back of `dst`'s ring
        in order. The LIFO slot of the victim is not stolen.

        Nothing is taken when the ring is empty, when another steal from it
        is in progress, or when `dst`'s ring holds more than half its
        capacity (a worker steals only when its own ring is empty)."""
        var dst_steal = _unpack_steal(dst._ring[].head[].load())
        var dst_tail = dst._ring[].tail[].load()
        if Int(dst_tail - dst_steal) > LOCAL_RING_OVERFLOW:
            return Optional[Notified[Self.T]]()

        # Claim: move `real` past the taken slots and leave `steal` behind.
        var head = self._ring[].head[].load()
        var first = UInt32(0)
        var n = UInt32(0)
        while True:
            var steal = _unpack_steal(head)
            var real = _unpack_real(head)
            if steal != real:
                return Optional[Notified[Self.T]]()
            var avail = self._ring[].tail[].load() - real
            n = avail - avail // 2
            if n == 0:
                return Optional[Notified[Self.T]]()
            var expected = head
            if self._ring[].head[].compare_exchange(
                expected, _pack(steal, real + n)
            ):
                first = real
                break
            head = expected

        # Move the claimed tasks; the last is returned, not pushed.
        var i = UInt32(0)
        while i + 1 < n:
            var task = _take_slot(self._ring, first + i)
            _put_slot(dst._ring, dst_tail + i, task^)
            i += 1
        var ret = _take_slot(self._ring, first + n - 1)
        if n > 1:
            dst._ring[].tail[].store(dst_tail + n - 1)

        # Release: move `steal` up to `real`. Only `real` can change here
        # (the owner's pops), so the loop ends.
        head = self._ring[].head[].load()
        while True:
            var real = _unpack_real(head)
            var expected = head
            if self._ring[].head[].compare_exchange(
                expected, _pack(real, real)
            ):
                return Optional[Notified[Self.T]](ret^)
            head = expected
