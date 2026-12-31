# =============================================================================
# test_local_ring.mojo — the local ring, the LIFO slot and the global queue
# =============================================================================
# The queues of docs/design/work_stealing_runtime.md, "Queues and stealing",
# driven by hand: there is no work-stealing runtime yet. Every task here is a
# `_Counted` whose one step adds one to its own tally word and finishes. A
# test that takes a task from a queue runs it, so "taken exactly once" is
# "its tally word is 1", and "none is lost" is "every tally word is 1".
#
# The stealing threads are the workers of a `PerCoreAsyncRuntime` on the
# platform's reactor; the test thread is the ring's owner. They start
# together on a word the test raises, and each stops on a word the owner
# raises after its last push. No test reads a clock or sleeps; a lost store
# shows as a hang that the build's time limit stops. Whatever order the
# threads take, every count the tests assert is the same.
# =============================================================================

from std.memory import (
    ArcPointer,
    OwnedPointer,
)
from std.memory.alloc import unsafe_alloc
from std.sys.info import CompilationTarget
from std.testing import (
    assert_equal,
    assert_false,
    assert_true,
)

from atomic_alias import AtomicI32

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import (
    BACKEND_EPOLL,
    BACKEND_KQUEUE,
)
from async_rt.runtime.runtime import (
    PLACEMENT_FIXED,
    PerCoreAsyncRuntime,
)
from async_rt.runtime.wake_primitives import (
    wait_on_address,
    wake_all_by_address,
)
from async_rt.spawner.spawner import SpawnableTask
from async_rt.work_stealing.global_queue import GlobalQueue
from async_rt.work_stealing.local_queue import (
    LOCAL_RING_CAPACITY,
    LOCAL_RING_OVERFLOW,
    LocalQueue,
    Stealer,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    Notified,
    StealableTask,
    TaskRef,
    TaskStep,
)


# -----------------------------------------------------------------------------
# Shared words.
# -----------------------------------------------------------------------------


def _new_word() -> OwnedPointer[AtomicI32]:
    var raw = unsafe_alloc[AtomicI32](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI32 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it.
    raw[] = AtomicI32(Int32(0))
    return OwnedPointer[AtomicI32](unsafe_from_raw_pointer=raw)


def _raise(mut word: AtomicI32):
    """Add one to `word` and wake every thread waiting on it."""
    _ = word.fetch_add(Int32(1))
    _ = wake_all_by_address(word)


def _wait_until(ref [_] word: AtomicI32, value: Int32):
    """Wait until `word` holds at least `value`, parked on the word between
    reads. No clock: a raise that never comes is a hang the build's time
    limit stops."""
    while True:
        var cur = word.load()
        if cur >= value:
            return
        _ = wait_on_address(word, expected=cur)


struct _Tally(Movable, Deinitable):
    """One run counter per task id; the id of the task that ran last; one
    drop counter for all bodies. `start` and `done` are the gate words of
    the threaded tests."""

    var runs: List[OwnedPointer[AtomicI32]]
    var last: OwnedPointer[AtomicI32]
    var dropped: OwnedPointer[AtomicI32]
    var start: OwnedPointer[AtomicI32]
    var done: OwnedPointer[AtomicI32]

    def __init__(out self, tasks: Int):
        self.runs = List[OwnedPointer[AtomicI32]](capacity=tasks)
        for _ in range(tasks):
            self.runs.append(_new_word())
        self.last = _new_word()
        self.dropped = _new_word()
        self.start = _new_word()
        self.done = _new_word()

    def runs_of(self, id: Int) -> Int32:
        return self.runs[id][].load()


# -----------------------------------------------------------------------------
# The task body.
# -----------------------------------------------------------------------------


struct _Counted(StealableTask):
    """A task whose one step adds one to `runs[id]`, stores `id` in `last`,
    and finishes with `id`."""

    comptime Output = Int

    var id: Int
    var tally: ArcPointer[_Tally]

    def __init__(out self, id: Int, tally: ArcPointer[_Tally]):
        self.id = id
        self.tally = ArcPointer[_Tally](copy=tally)

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        _ = self.tally[].runs[self.id][].fetch_add(Int32(1))
        self.tally[].last[].store(Int32(self.id))
        return TaskStep[Int].done(self.id)

    def __deinit__(deinit self):
        _ = self.tally[].dropped[].fetch_add(Int32(1))


def _task(id: Int, tally: ArcPointer[_Tally]) -> Notified[_Counted]:
    """A new task with `id`, woken: its queue reference, ready to push."""
    var t = TaskRef[_Counted].new(_Counted(id, tally))
    var queued = t.wake()
    return queued.take()


def _run(var task: Notified[_Counted]):
    """Take the task off the queue for good: run its one step."""
    _ = task^.run()


def _id_of(
    tally: ArcPointer[_Tally], var task: Optional[Notified[_Counted]]
) -> Int:
    """Run a task taken from a queue and return its id, as its step stored
    it. -1 when the queue gave no task. Single-threaded tests only."""
    if not task:
        return -1
    _run(task.take())
    return Int(tally[].last[].load())


def _drain_ring(mut q: LocalQueue[_Counted]) -> Int:
    """Run every task in `q`'s ring; how many there were."""
    var n = 0
    while True:
        var t = q.pop()
        if not t:
            return n
        _run(t.take())
        n += 1


def _drain_global(mut g: GlobalQueue[_Counted]) -> Int:
    var n = 0
    while True:
        var t = g.pop()
        if not t:
            return n
        _run(t.take())
        n += 1


def _assert_each_ran_once(tally: ArcPointer[_Tally], tasks: Int) raises:
    for id in range(tasks):
        assert_equal(tally[].runs_of(id), Int32(1), msg="task " + String(id))


def _fill(
    mut q: LocalQueue[_Counted],
    mut g: GlobalQueue[_Counted],
    tally: ArcPointer[_Tally],
    first: Int,
    count: Int,
):
    for id in range(first, first + count):
        q.push_back(_task(id, tally), g)


# -----------------------------------------------------------------------------
# The threads.
# -----------------------------------------------------------------------------


def _noop_sink() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


def _start_workers(mut rt: PerCoreAsyncRuntime[NoopSink], n: Int) raises:
    """Attach `n` worker threads on the platform's reactor and start them;
    a spawn goes to the workers in turn."""
    comptime backend = (
        BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    )
    rt.attach_workers(n, _noop_sink, backend)
    rt.start()


struct _StealLoop(SpawnableTask):
    """A stealing worker. It waits for `start`, then steals from the owner's
    ring into its own queue and runs every task it took, until `done` is
    raised and the owner's ring is empty. Returns how many tasks it ran."""

    comptime T = Int

    var victim: Stealer[_Counted]
    var mine: LocalQueue[_Counted]
    var tally: ArcPointer[_Tally]

    def __init__(
        out self, var victim: Stealer[_Counted], tally: ArcPointer[_Tally]
    ):
        self.victim = victim^
        self.mine = LocalQueue[_Counted]()
        self.tally = ArcPointer[_Tally](copy=tally)

    def run(mut self) raises -> Int:
        _wait_until(self.tally[].start[], Int32(1))
        var ran = 0
        while True:
            # Read `done` before the steal: a steal that then finds the
            # ring empty, after the owner's last push, ends the loop.
            var finished = self.tally[].done[].load() != Int32(0)
            var got = self.victim.steal_into(self.mine)
            if got:
                _run(got.take())
                ran += 1 + _drain_ring(self.mine)
            elif finished and self.victim.len() == 0:
                return ran


struct _PushGlobal(SpawnableTask):
    """Waits for `start`, then pushes ids `first .. first + count` to the
    global queue through its own handle."""

    comptime T = Int

    var global_q: GlobalQueue[_Counted]
    var tally: ArcPointer[_Tally]
    var first: Int
    var count: Int

    def __init__(
        out self,
        var global_q: GlobalQueue[_Counted],
        tally: ArcPointer[_Tally],
        first: Int,
        count: Int,
    ):
        self.global_q = global_q^
        self.tally = ArcPointer[_Tally](copy=tally)
        self.first = first
        self.count = count

    def run(mut self) raises -> Int:
        _wait_until(self.tally[].start[], Int32(1))
        for id in range(self.first, self.first + self.count):
            self.global_q.push(_task(id, self.tally))
        return self.count


# -----------------------------------------------------------------------------
# The tests of the design's table.
# -----------------------------------------------------------------------------


def _check_steal_half(n: Int) raises:
    """Steal once from a ring of `n` tasks into an empty ring."""
    var tally = ArcPointer[_Tally](_Tally(n))
    var g = GlobalQueue[_Counted]()
    var owner = LocalQueue[_Counted]()
    _fill(owner, g, tally, 0, n)
    var thief = LocalQueue[_Counted]()
    var stealer = owner.stealer()
    var taken = n - n // 2
    assert_equal(stealer.len(), n)
    var got = stealer.steal_into(thief)
    assert_equal(thief.len(), taken - 1)
    assert_equal(owner.len(), n // 2)
    assert_equal(stealer.len(), n // 2)
    assert_equal(_id_of(tally, got^), taken - 1)
    for id in range(taken - 1):
        assert_equal(_id_of(tally, thief.pop()), id)
    for id in range(taken, n):
        assert_equal(_id_of(tally, owner.pop()), id)
    assert_equal(g.len(), 0)
    _assert_each_ran_once(tally, n)


def test_local_ring_steal_half_conserves_tasks() raises:
    """A steal from a ring of `n` tasks takes the `n - n/2` oldest: it
    returns the newest of them to run and puts the others on the thief's
    ring, and the owner keeps the rest in order. A steal from an empty ring
    takes nothing. Then three threads steal while the owner pushes and pops:
    every task is taken exactly once."""
    _check_steal_half(1)
    _check_steal_half(2)
    _check_steal_half(3)
    _check_steal_half(7)
    _check_steal_half(LOCAL_RING_OVERFLOW)
    _check_steal_half(LOCAL_RING_CAPACITY - 1)
    _check_steal_half(LOCAL_RING_CAPACITY)

    var none = ArcPointer[_Tally](_Tally(0))
    var empty = LocalQueue[_Counted]()
    var empty_thief = LocalQueue[_Counted]()
    var from_empty = empty.stealer()
    assert_equal(_id_of(none, from_empty.steal_into(empty_thief)), -1)
    assert_equal(empty_thief.len(), 0)

    # The owner pushes `tasks` tasks and pops one after every third push;
    # three workers steal from its ring all the while. When the ring is
    # full a push moves half of it to the global queue, which the test
    # drains at the end.
    comptime tasks = 30000
    var tally = ArcPointer[_Tally](_Tally(tasks))
    var g = GlobalQueue[_Counted]()
    var owner = LocalQueue[_Counted]()
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    _start_workers(rt, 3)
    var h0 = rt.spawner().spawn[_StealLoop](_StealLoop(owner.stealer(), tally))
    var h1 = rt.spawner().spawn[_StealLoop](_StealLoop(owner.stealer(), tally))
    var h2 = rt.spawner().spawn[_StealLoop](_StealLoop(owner.stealer(), tally))
    _raise(tally[].start[])
    var owner_ran = 0
    for id in range(tasks):
        owner.push_back(_task(id, tally), g)
        if id % 3 == 2:
            var t = owner.pop()
            if t:
                _run(t.take())
                owner_ran += 1
    _raise(tally[].done[])
    owner_ran += _drain_ring(owner)
    var stolen = h0^.join() + h1^.join() + h2^.join()
    rt.shutdown()
    var global_ran = _drain_global(g)
    assert_equal(owner_ran + global_ran + stolen, tasks)
    _assert_each_ran_once(tally, tasks)
    assert_equal(owner.len(), 0)
    assert_equal(g.len(), 0)


def test_local_ring_full_overflows_half_to_global() raises:
    """A ring holds 256 tasks. The 257th push moves the 128 oldest and the
    new task to the global queue in one batch, oldest first, and keeps the
    other 128 in order; none is lost. After some pops and a refill, the next
    overflow takes a batch that crosses the ring's last slot to its first,
    and comes out in order too."""
    comptime cap = LOCAL_RING_CAPACITY
    comptime half = LOCAL_RING_OVERFLOW
    comptime popped = half // 2
    comptime refill = cap - (half - popped)
    comptime tasks = cap + 1 + refill + 1
    var tally = ArcPointer[_Tally](_Tally(tasks))
    var g = GlobalQueue[_Counted]()
    var q = LocalQueue[_Counted]()
    _fill(q, g, tally, 0, cap)
    assert_equal(q.len(), cap)
    assert_equal(q.remaining_slots(), 0)
    assert_equal(g.len(), 0)

    q.push_back(_task(cap, tally), g)
    assert_equal(q.len(), cap - half)
    assert_equal(g.len(), half + 1)

    # Pop 64 (ids 128..191): the ring's front is now slot 192. Fill it
    # again (ids 257..448); the next overflow takes slots 192..255 and then
    # 0..63.
    for id in range(half, half + popped):
        assert_equal(_id_of(tally, q.pop()), id)
    _fill(q, g, tally, cap + 1, refill)
    assert_equal(q.len(), cap)
    q.push_back(_task(tasks - 1, tally), g)
    assert_equal(q.len(), cap - half)
    assert_equal(g.len(), 2 * (half + 1))

    # The first batch: ids 0..127, then 256.
    for id in range(half):
        assert_equal(_id_of(tally, g.pop()), id)
    assert_equal(_id_of(tally, g.pop()), cap)
    # The second: ids 192..255, then 257..320, then the last id.
    for id in range(half + popped, cap):
        assert_equal(_id_of(tally, g.pop()), id)
    for id in range(cap + 1, cap + 1 + half - popped):
        assert_equal(_id_of(tally, g.pop()), id)
    assert_equal(_id_of(tally, g.pop()), tasks - 1)
    assert_equal(g.len(), 0)
    # The ring keeps the rest of the refill, in order.
    for id in range(cap + 1 + half - popped, tasks - 1):
        assert_equal(_id_of(tally, q.pop()), id)
    assert_equal(_id_of(tally, q.pop()), -1)
    _assert_each_ran_once(tally, tasks)


# -----------------------------------------------------------------------------
# The LIFO slot.
# -----------------------------------------------------------------------------


def test_lifo_slot_holds_one_task_and_moves_the_earlier_to_the_ring() raises:
    """Filling an empty LIFO slot moves nothing (False); a second push moves
    the task already there to the back of the ring (True). The slot gives
    back the newest task, and a steal never takes it."""
    var tally = ArcPointer[_Tally](_Tally(3))
    var g = GlobalQueue[_Counted]()
    var q = LocalQueue[_Counted]()
    var stealer = q.stealer()
    var thief = LocalQueue[_Counted]()
    assert_false(q.push_lifo(_task(0, tally), g))
    assert_equal(q.len(), 0)
    # Only the LIFO slot holds a task: there is nothing to steal.
    assert_equal(stealer.len(), 0)
    assert_equal(_id_of(tally, stealer.steal_into(thief)), -1)

    assert_true(q.push_lifo(_task(1, tally), g))
    assert_equal(q.len(), 1)
    assert_true(q.push_lifo(_task(2, tally), g))
    assert_equal(q.len(), 2)
    assert_equal(_id_of(tally, q.pop_lifo()), 2)
    assert_equal(_id_of(tally, q.pop_lifo()), -1)
    assert_equal(_id_of(tally, q.pop()), 0)
    assert_equal(_id_of(tally, q.pop()), 1)
    assert_equal(_id_of(tally, q.pop()), -1)
    assert_equal(g.len(), 0)
    _assert_each_ran_once(tally, 3)


def test_lifo_push_into_full_ring_overflows_to_global() raises:
    """With the ring full, a second LIFO push moves the slot's task to the
    ring, and that push overflows: the 128 oldest and the slot's old task go
    to the global queue, and the new task sits in the slot."""
    comptime tasks = LOCAL_RING_CAPACITY + 2
    var tally = ArcPointer[_Tally](_Tally(tasks))
    var g = GlobalQueue[_Counted]()
    var q = LocalQueue[_Counted]()
    _fill(q, g, tally, 0, LOCAL_RING_CAPACITY)
    assert_false(q.push_lifo(_task(LOCAL_RING_CAPACITY, tally), g))
    assert_true(q.push_lifo(_task(LOCAL_RING_CAPACITY + 1, tally), g))
    assert_equal(q.len(), LOCAL_RING_CAPACITY - LOCAL_RING_OVERFLOW)
    assert_equal(g.len(), LOCAL_RING_OVERFLOW + 1)
    assert_equal(_id_of(tally, q.pop_lifo()), LOCAL_RING_CAPACITY + 1)
    for id in range(LOCAL_RING_OVERFLOW):
        assert_equal(_id_of(tally, g.pop()), id)
    assert_equal(_id_of(tally, g.pop()), LOCAL_RING_CAPACITY)
    assert_equal(_drain_ring(q), LOCAL_RING_CAPACITY - LOCAL_RING_OVERFLOW)
    _assert_each_ran_once(tally, tasks)


# -----------------------------------------------------------------------------
# The global queue.
# -----------------------------------------------------------------------------


def test_global_queue_is_fifo_and_counts_its_length() raises:
    """Tasks leave the global queue in the order they came; its length
    follows every push and pop; an empty queue gives nothing. Three threads
    pushing at once, each through its own handle, lose no task."""
    var tally = ArcPointer[_Tally](_Tally(3))
    var g = GlobalQueue[_Counted]()
    assert_equal(_id_of(tally, g.pop()), -1)
    for id in range(3):
        g.push(_task(id, tally))
        assert_equal(g.len(), id + 1)
    assert_equal(_id_of(tally, g.pop()), 0)
    assert_equal(g.len(), 2)
    assert_equal(_id_of(tally, g.pop()), 1)
    assert_equal(_id_of(tally, g.pop()), 2)
    assert_equal(g.len(), 0)
    assert_equal(_id_of(tally, g.pop()), -1)
    # A push after the queue emptied starts a new list.
    var again = ArcPointer[_Tally](_Tally(1))
    g.push(_task(0, again))
    assert_equal(_id_of(again, g.pop()), 0)
    _assert_each_ran_once(tally, 3)
    _assert_each_ran_once(again, 1)

    comptime each = 5000
    comptime pushers = 3
    var shared_tally = ArcPointer[_Tally](_Tally(each * pushers))
    var shared = GlobalQueue[_Counted]()
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    _start_workers(rt, pushers)
    var h0 = rt.spawner().spawn[_PushGlobal](
        _PushGlobal(shared.clone(), shared_tally, 0, each)
    )
    var h1 = rt.spawner().spawn[_PushGlobal](
        _PushGlobal(shared.clone(), shared_tally, each, each)
    )
    var h2 = rt.spawner().spawn[_PushGlobal](
        _PushGlobal(shared.clone(), shared_tally, 2 * each, each)
    )
    _raise(shared_tally[].start[])
    var pushed = h0^.join() + h1^.join() + h2^.join()
    rt.shutdown()
    assert_equal(pushed, each * pushers)
    assert_equal(shared.len(), each * pushers)
    assert_equal(_drain_global(shared), each * pushers)
    _assert_each_ran_once(shared_tally, each * pushers)


def test_pull_from_global_takes_at_most_max_free_slots_and_128() raises:
    """A pull from the global queue takes `min(max, free ring slots, 128)`
    tasks in one batch, oldest first: it returns the first to run and puts
    the others on the ring. It takes nothing when the global queue is
    empty, when `max` is 0, or when the ring is full."""
    comptime tasks = 3 * LOCAL_RING_CAPACITY
    var tally = ArcPointer[_Tally](_Tally(tasks))
    var g = GlobalQueue[_Counted]()
    var q = LocalQueue[_Counted]()
    assert_equal(_id_of(tally, q.pull_from(g, 10)), -1)
    for id in range(LOCAL_RING_CAPACITY):
        g.push(_task(id, tally))

    # `max` is the smallest.
    assert_equal(_id_of(tally, q.pull_from(g, 3)), 0)
    assert_equal(q.len(), 2)
    assert_equal(g.len(), LOCAL_RING_CAPACITY - 3)
    assert_equal(_id_of(tally, q.pull_from(g, 0)), -1)
    assert_equal(g.len(), LOCAL_RING_CAPACITY - 3)
    # 128 is the smallest: ids 3..130.
    assert_equal(_id_of(tally, q.pull_from(g, 1000)), 3)
    assert_equal(q.len(), 2 + LOCAL_RING_OVERFLOW - 1)
    assert_equal(g.len(), LOCAL_RING_CAPACITY - 3 - LOCAL_RING_OVERFLOW)
    assert_equal(_id_of(tally, q.pop()), 1)
    assert_equal(_id_of(tally, q.pop()), 2)
    for id in range(4, 3 + LOCAL_RING_OVERFLOW):
        assert_equal(_id_of(tally, q.pop()), id)
    assert_equal(
        _drain_global(g), LOCAL_RING_CAPACITY - 3 - LOCAL_RING_OVERFLOW
    )

    # The free ring slots are the smallest: 56 of them.
    comptime held = LOCAL_RING_CAPACITY - 56
    var base = LOCAL_RING_CAPACITY
    _fill(q, g, tally, base, held)
    for id in range(base + held, tasks):
        g.push(_task(id, tally))
    assert_equal(_id_of(tally, q.pull_from(g, 1000)), base + held)
    assert_equal(q.len(), LOCAL_RING_CAPACITY - 1)
    assert_equal(g.len(), tasks - base - held - 56)
    # A full ring takes nothing.
    var top = g.pop()
    q.push_back(top.take(), g)
    assert_equal(q.len(), LOCAL_RING_CAPACITY)
    var before = g.len()
    assert_equal(_id_of(tally, q.pull_from(g, 1000)), -1)
    assert_equal(g.len(), before)
    assert_equal(
        _drain_ring(q) + _drain_global(g), LOCAL_RING_CAPACITY + before
    )
    _assert_each_ran_once(tally, tasks)


def test_steal_refused_when_thief_ring_is_more_than_half_full() raises:
    """A thief whose own ring holds more than half its capacity takes
    nothing, and the victim keeps every task; at exactly half it steals."""
    comptime half = LOCAL_RING_CAPACITY // 2
    comptime tasks = 4 + 2 * half + 1
    var tally = ArcPointer[_Tally](_Tally(tasks))
    var g = GlobalQueue[_Counted]()
    var victim = LocalQueue[_Counted]()
    _fill(victim, g, tally, 0, 4)
    var thief = LocalQueue[_Counted]()
    _fill(thief, g, tally, 4, half + 1)
    var stealer = victim.stealer()
    assert_equal(_id_of(tally, stealer.steal_into(thief)), -1)
    assert_equal(victim.len(), 4)
    assert_equal(thief.len(), half + 1)

    var other = LocalQueue[_Counted]()
    _fill(other, g, tally, 4 + half + 1, half)
    assert_equal(_id_of(tally, stealer.steal_into(other)), 1)
    assert_equal(other.len(), half + 1)
    assert_equal(victim.len(), 2)
    assert_equal(
        _drain_ring(victim) + _drain_ring(thief) + _drain_ring(other),
        2 + (half + 1) + (half + 1),
    )
    assert_equal(g.len(), 0)
    _assert_each_ran_once(tally, tasks)


def test_dropped_queues_drop_their_tasks() raises:
    """Dropping a queue that still holds tasks drops each task's body once:
    the global queue's list, a ring and a LIFO slot. A long global queue
    drops one link at a time, so its length does not reach the stack."""
    comptime long = 100000
    var tally = ArcPointer[_Tally](_Tally(long))
    var g = GlobalQueue[_Counted]()
    for id in range(long):
        g.push(_task(id, tally))
    _ = g^
    assert_equal(tally[].dropped[].load(), Int32(long))

    var small = ArcPointer[_Tally](_Tally(5))
    var g2 = GlobalQueue[_Counted]()
    var q = LocalQueue[_Counted]()
    var stealer = q.stealer()
    _fill(q, g2, small, 0, 4)
    _ = q.push_lifo(_task(4, small), g2)
    _ = q^
    # The LIFO slot went with the queue; the stealer still holds the ring,
    # and its four tasks live on.
    assert_equal(small[].dropped[].load(), Int32(1))
    assert_equal(stealer.len(), 4)
    _ = stealer^
    assert_equal(small[].dropped[].load(), Int32(5))
    for id in range(5):
        assert_equal(small[].runs_of(id), Int32(0))


def main() raises:
    test_local_ring_steal_half_conserves_tasks()
    test_local_ring_full_overflows_half_to_global()
    test_lifo_slot_holds_one_task_and_moves_the_earlier_to_the_ring()
    test_lifo_push_into_full_ring_overflows_to_global()
    test_global_queue_is_fifo_and_counts_its_length()
    test_pull_from_global_takes_at_most_max_free_slots_and_128()
    test_steal_refused_when_thief_ring_is_more_than_half_full()
    test_dropped_queues_drop_their_tasks()
    print("PASS async_rt.work_stealing local ring and global queue")
