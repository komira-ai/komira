# =============================================================================
# test_buffer_pool_threads.mojo: one BufferPool leased and returned by threads
# =============================================================================
#
# More threads than buffers lease from one pool over and over. A thread that
# gets a buffer stamps its id at both ends, shares it and drops the share,
# and checks the stamps are still its own before it returns the buffer. A
# pool that handed one buffer to two threads at once, or lost a return
# under contention, fails: a stamp is overwritten, or after the threads
# join fewer than `count` buffers can be leased.
#
# A buffer leased on one thread and dropped on another comes back: the main
# thread leases and fills every buffer and hands each to a worker, which
# reads the main thread's bytes, writes its own and drops the last share;
# the main thread then leases every buffer again and finds the workers'
# bytes.
# =============================================================================

from std.memory import Pointer
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from byte_buffer.buffer_pool import BufferPool, PooledRegion
from byte_buffer.shared_aligned_buffer import SharedAlignedBuffer
from fork_join import ForkJoinBody, fork_join

comptime _THREADS = 8
comptime _BUFFERS = 4
comptime _ROUNDS = 2000
comptime _SIZE = 128


struct _Tally(Movable):
    """Per-thread counts: each thread writes only its own index."""

    var leased: List[Int]
    var violations: List[Int]

    def __init__(out self):
        self.leased = List[Int](length=_THREADS, fill=0)
        self.violations = List[Int](length=_THREADS, fill=0)


struct _Body[po: MutOrigin, to: MutOrigin](ForkJoinBody):
    var pool: Pointer[BufferPool, Self.po]
    var tally: Pointer[_Tally, Self.to]

    def __init__(
        out self, pool: Pointer[BufferPool, Self.po], tally: Pointer[_Tally, Self.to]
    ):
        self.pool = pool
        self.tally = tally

    def run(self, tid: Int) raises:
        var stamp = UInt64(tid + 1)
        for _ in range(_ROUNDS):
            var leased = self.pool[].lease()
            if not leased:
                continue
            var buf = leased.take()
            buf.write_u64_le_at(0, stamp)
            buf.write_u64_le_at(_SIZE - 8, stamp)
            var share = buf.share()
            _ = share^
            if (
                buf.read_u64_le_at(0) != stamp
                or buf.read_u64_le_at(_SIZE - 8) != stamp
            ):
                self.tally[].violations[tid] += 1
            self.tally[].leased[tid] += 1


def _hold_all(pool: BufferPool, left: Int) raises -> Int:
    """Lease up to `left` buffers, each held for the rest of the recursion,
    then ask once more; give how many leases the pool granted in all."""
    if left == 0:
        return 1 if pool.lease() else 0
    var held = pool.lease()
    if not held:
        return 0
    var granted = 1 + _hold_all(pool, left - 1)
    _ = held^
    return granted


def test_threads_never_hold_one_buffer_at_once() raises:
    var pool = BufferPool(buffer_size=_SIZE, count=_BUFFERS)
    var tally = _Tally()
    var body = _Body(Pointer(to=pool), Pointer(to=tally))
    fork_join(body, _THREADS)

    var leased = 0
    var violations = 0
    for t in range(_THREADS):
        leased += tally.leased[t]
        violations += tally.violations[t]
    assert_equal(violations, 0, "two threads held one buffer at once")
    assert_true(leased > 0, "no thread ever got a buffer")
    # Every buffer came back, once: all of them lease again, and one more
    # ask is refused.
    assert_equal(
        _hold_all(pool, _BUFFERS),
        _BUFFERS,
        "after the threads joined, the pool did not hold every buffer once",
    )


def _must_lease(pool: BufferPool) raises -> SharedAlignedBuffer[PooledRegion]:
    var leased = pool.lease()
    if not leased:
        raise Error("the pool had no free buffer")
    return leased.take()


def _fill(mut buf: SharedAlignedBuffer[PooledRegion], value: UInt8):
    for i in range(buf.len()):
        buf.write_u8_at(i, value)


def _uniform(buf: SharedAlignedBuffer[PooledRegion]) -> Int:
    """The byte every position holds, or -1 when they differ."""
    var first = buf.read_u8_at(0)
    for i in range(buf.len()):
        if buf.read_u8_at(i) != first:
            return -1
    return Int(first)


struct _Handoff(Movable):
    """Two leases made on the main thread; worker `t` takes lease `t`, and
    writes in `seen[t]` the byte it found there."""

    var first: Optional[SharedAlignedBuffer[PooledRegion]]
    var second: Optional[SharedAlignedBuffer[PooledRegion]]
    var seen: List[Int]

    def __init__(
        out self,
        var first: SharedAlignedBuffer[PooledRegion],
        var second: SharedAlignedBuffer[PooledRegion],
    ):
        self.first = first^
        self.second = second^
        self.seen = List[Int](length=2, fill=-1)


struct _Dropper[o: MutOrigin](ForkJoinBody):
    var handoff: Pointer[_Handoff, Self.o]

    def __init__(out self, handoff: Pointer[_Handoff, Self.o]):
        self.handoff = handoff

    def run(self, tid: Int) raises:
        ref h = self.handoff[]
        var buf: SharedAlignedBuffer[PooledRegion]
        if tid == 0:
            buf = h.first.take()
        else:
            buf = h.second.take()
        h.seen[tid] = _uniform(buf)
        _fill(buf, UInt8(0xB0 + tid))
        _ = buf^  # the last share, dropped on this thread


def test_a_lease_dropped_on_another_thread_comes_back() raises:
    var pool = BufferPool(buffer_size=_SIZE, count=2)
    var a = _must_lease(pool)
    var b = _must_lease(pool)
    _fill(a, 0xA0)
    _fill(b, 0xA1)
    var handoff = _Handoff(a^, b^)
    assert_false(Bool(pool.lease()), "a pool with both buffers handed off leased one")
    var body = _Dropper(Pointer(to=handoff))
    fork_join(body, 2)

    assert_equal(handoff.seen[0], 0xA0, "a worker did not see the leasing thread's bytes")
    assert_equal(handoff.seen[1], 0xA1, "a worker did not see the leasing thread's bytes")
    assert_false(Bool(handoff.first) or Bool(handoff.second))
    # Both buffers came back from the workers' threads, with their bytes.
    var c = _must_lease(pool)
    var d = _must_lease(pool)
    var uc = _uniform(c)
    var ud = _uniform(d)
    assert_true(
        (uc == 0xB0 and ud == 0xB1) or (uc == 0xB1 and ud == 0xB0),
        "the buffers that came back do not hold the workers' bytes",
    )
    assert_false(Bool(pool.lease()), "a two-buffer pool leased three")
    _ = c^
    _ = d^


def main() raises:
    var suite = TestSuite()
    suite.test[test_threads_never_hold_one_buffer_at_once]()
    suite.test[test_a_lease_dropped_on_another_thread_comes_back]()
    suite^.run()
