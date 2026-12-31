# =============================================================================
# async_rt.work_stealing.blocking_pool — the blocking pool of the
# work-stealing runtime
# =============================================================================
# docs/design/work_stealing_runtime.md, "Blocking work: a fixed pool with a
# bounded queue". The runtime owns `blocking_threads` threads and a queue of
# `blocking_queue` places, both from config. The threads start with the
# runtime and stop with it; the pool never adds a thread, and the queue never
# grows.
#
# A job is a value of the runtime's job type `J: BlockingJob`; its `run`
# gives the result. One runtime runs one job type, as it runs one task body
# type: a service with several kinds of job gives them one type that holds
# which kind it runs.
#
#   var pool = rt.blocking_pool()             # a handle, for a task to hold
#   var call = pool.spawn_blocking(io, job^)  # in a step
#   var got = call.poll(io)                   # BLOCKING_PENDING: return PARKED
#
# spawn   `spawn_blocking` takes a completion entry of the shared reactor
#         (shared_reactor.mojo, `_Completion`), puts the job, the entry's
#         index and generation, and the waiter token of the task that asks
#         (its `StepIo`) on the queue, and returns the `BlockingCall` that
#         owns the entry. A full queue raises `BlockingQueueFullError`'s
#         message at once, and frees the entry again; a full registration
#         table raises `RegistrationLimitError`'s. Neither queues anything.
# run     an idle pool thread waits on a word with no timeout. A thread that
#         takes a job whose task is cancelled, or has completed, drops it
#         without running it. Else it runs the job, then writes the result
#         through the entry (`_fill_begin`, `_fill_end`): if the entry was
#         freed, and perhaps taken again, the result is dropped. A job that
#         has started runs to its end.
# wake    the token the fill took names the task that waits; the pool thread
#         is not a worker, so the task goes on the global queue and one
#         parked worker is woken.
# poll    `BlockingCall.poll` reports BLOCKING_DONE with the result once it
#         is written (spending one unit of the step's budget), BLOCKING_YIELD
#         when the budget is spent, and else BLOCKING_PENDING, leaving the
#         task's token in the entry's waiter field: the step returns PARKED.
#
# A job must not wait for another blocking job or for a task: in a pool of
# fixed size such a wait can hold every thread. The pool's threads are not
# marked as threads that drive a runtime (runtime/nested_runtime.mojo), so a
# job may start a private `BlockingRuntime`.
#
# The result of each call goes to a slot of its own, which the call and its
# queued job share; the entry's state says when it holds the result. The
# queue is a fixed ring under a lock, reached through an `ArcPointer`, as the
# task table is (task_slots.mojo): a method that changed it through its own
# `mut self` would let the compiler move the change across the lock.
#
# Shutdown. The runtime stops the pool before its workers: each thread ends
# the job it runs and stops; the jobs still queued are dropped without
# running, and a task that waits for one stays parked, so its join gives
# CANCELLED once the workers have stopped.
# =============================================================================

from std.builtin.swap import swap
from std.memory import (
    ArcPointer,
    OwnedPointer,
)
from std.memory.alloc import unsafe_alloc

from atomic_alias import (
    AtomicI32,
    AtomicI64,
)
from clock.clock import now_ns
from containers.slab import Slab
from sync import SpinMutex

from async_rt.runtime.named_thread import ThreadBody
from async_rt.runtime.wake_primitives import (
    wait_on_address,
    wake_all_by_address,
    wake_one_by_address,
)
from async_rt.work_stealing.global_queue import GlobalQueue
from async_rt.work_stealing.idle import (
    _Idle,
    _notify_one,
)
from async_rt.work_stealing.shared_reactor import (
    SharedReactor,
    _Completion,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import StealableTask
from async_rt.work_stealing.worker import _Shared


# -----------------------------------------------------------------------------
# Jobs, and what a poll reports.
# -----------------------------------------------------------------------------


trait BlockingJob(Movable, Deinitable):
    """Work for the blocking pool: file reads and writes, file-system
    requests, hashing a large buffer, a call that parks its thread on its own
    reactor. `run` is called once, on a pool thread, and gives the result.
    It must not wait for another blocking job or for a task."""

    comptime Output: Movable & Deinitable

    def run(mut self) -> Self.Output:
        ...


struct NoBlockingJob(BlockingJob):
    """The job type of a runtime that names none: it gives 0."""

    comptime Output = Int

    def run(mut self) -> Int:
        return 0


struct BlockingQueueFullError(Copyable, Movable, Writable):
    """A job refused because the blocking queue's `blocking_queue` places
    were taken. `BlockingPool.spawn_blocking` raises with this error's
    message."""

    var blocking_queue: Int

    def __init__(out self, blocking_queue: Int):
        self.blocking_queue = blocking_queue

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            "work-stealing runtime: blocking queue full (blocking_queue=",
            self.blocking_queue,
            ")",
        )


comptime BLOCKING_PENDING: UInt8 = 0
"""No result yet; the task's token is in the entry's waiter field: return
PARKED, and the result wakes the task."""
comptime BLOCKING_DONE: UInt8 = 1
"""The result is there: `take_value` gives it."""
comptime BLOCKING_YIELD: UInt8 = 2
"""The step's budget is spent and the poll did not look: return YIELDED."""


struct BlockingPoll[T: Movable & Deinitable](Movable):
    """What one `BlockingCall.poll` reported."""

    var _kind: UInt8
    var _value: Optional[Self.T]

    def __init__(out self, kind: UInt8, var value: Optional[Self.T]):
        self._kind = kind
        self._value = value^

    def kind(self) -> UInt8:
        """One of the `BLOCKING_*` values."""
        return self._kind

    def take_value(mut self) -> Self.T:
        """The job's result. Only for the kind BLOCKING_DONE, and only
        once."""
        return self._value.take()


# -----------------------------------------------------------------------------
# The pool's state.
# -----------------------------------------------------------------------------


def _new_i32() -> OwnedPointer[AtomicI32]:
    var raw = unsafe_alloc[AtomicI32](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI32 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it. The cell is zeroed through its Int32 storage, as
    # AtomicI32 is not movable.
    raw.unsafe_bitcast[Scalar[DType.int32]]().unsafe_write(Scalar[DType.int32](0))
    return OwnedPointer[AtomicI32](unsafe_from_raw_pointer=raw)


def _new_i64() -> OwnedPointer[AtomicI64]:
    var raw = unsafe_alloc[AtomicI64](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI64 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it. The cell is zeroed through its Int64 storage, as
    # AtomicI64 is not movable.
    raw.unsafe_bitcast[Scalar[DType.int64]]().unsafe_write(Scalar[DType.int64](0))
    return OwnedPointer[AtomicI64](unsafe_from_raw_pointer=raw)


struct _ResultSlot[T: Movable & Deinitable](Movable, Deinitable):
    """Where a job's result goes. Written once, by the pool thread, while the
    call's entry is FILLING; taken only after the entry says it is ready."""

    var value: Optional[Self.T]

    def __init__(out self):
        self.value = Optional[Self.T]()


struct _Queued[J: BlockingJob](Movable, Deinitable):
    """A job on the queue, with where its result goes and whom it wakes."""

    var job: Self.J
    var slot: ArcPointer[_ResultSlot[Self.J.Output]]
    var index: Int
    var generation: UInt64
    # The waiter token of the task that asked (task_slots.mojo); 0 for a
    # call made outside a task.
    var waiter: UInt64

    def __init__(
        out self,
        var job: Self.J,
        var slot: ArcPointer[_ResultSlot[Self.J.Output]],
        index: Int,
        generation: UInt64,
        waiter: UInt64,
    ):
        self.job = job^
        self.slot = slot^
        self.index = index
        self.generation = generation
        self.waiter = waiter


struct _PoolState[J: BlockingJob](Movable, Deinitable):
    """What the pool's threads and every `BlockingPool` handle share. Every
    size is fixed when it is made."""

    var capacity: Int
    var lock: SpinMutex
    # Touched only under `lock`: the ring of queued jobs, its first place and
    # the jobs in it.
    var jobs: Slab[Optional[_Queued[Self.J]]]
    var head: Int
    var count: Int
    # Raised at each push and at shutdown; an idle thread waits on it.
    var work: OwnedPointer[AtomicI32]
    # 1 once the pool stops.
    var stopping: OwnedPointer[AtomicI32]
    # The counters of the metrics snapshot: jobs queued, threads running a
    # job, jobs refused because the queue was full.
    var depth: OwnedPointer[AtomicI64]
    var busy: OwnedPointer[AtomicI64]
    var refused: OwnedPointer[AtomicI64]

    def __init__(out self, capacity: Int):
        self.capacity = capacity
        self.lock = SpinMutex()
        self.jobs = Slab[Optional[_Queued[Self.J]]].with_capacity(capacity)
        for _ in range(capacity):
            self.jobs.append(Optional[_Queued[Self.J]]())
        self.head = 0
        self.count = 0
        self.work = _new_i32()
        self.stopping = _new_i32()
        self.depth = _new_i64()
        self.busy = _new_i64()
        self.refused = _new_i64()


def _push_job[J: BlockingJob](
    mut state: ArcPointer[_PoolState[J]], var job: _Queued[J]
) -> Bool:
    """Queue `job` and wake one idle thread. False, with `job` dropped and the
    refusal counted, when every place is taken."""
    state[].lock.lock()
    if state[].count == state[].capacity:
        state[].lock.unlock()
        _ = state[].refused[].fetch_add(Int64(1))
        _ = job^
        return False
    var place = (state[].head + state[].count) % state[].capacity
    state[].jobs[place] = Optional[_Queued[J]](job^)
    state[].count += 1
    _ = state[].depth[].fetch_add(Int64(1))
    state[].lock.unlock()
    _ = state[].work[].fetch_add(Int32(1))
    _ = wake_one_by_address(state[].work[])
    return True


def _pop_job[J: BlockingJob](
    mut state: ArcPointer[_PoolState[J]],
) -> Optional[_Queued[J]]:
    """The first queued job, if any."""
    var out = Optional[_Queued[J]]()
    state[].lock.lock()
    if state[].count > 0:
        swap(out, state[].jobs[state[].head])
        state[].head = (state[].head + 1) % state[].capacity
        state[].count -= 1
        _ = state[].depth[].fetch_sub(Int64(1))
    state[].lock.unlock()
    return out^


def _stop_pool[J: BlockingJob](mut state: ArcPointer[_PoolState[J]]):
    """Tell every pool thread to stop after the job it runs, and wake the
    idle ones."""
    state[].stopping[].store(Int32(1))
    _ = state[].work[].fetch_add(Int32(1))
    _ = wake_all_by_address(state[].work[])


def _drop_queued[J: BlockingJob](mut state: ArcPointer[_PoolState[J]]):
    """Drop every job still queued, without running it; for a pool whose
    threads have stopped."""
    while True:
        var job = _pop_job(state)
        if not job:
            return
        _ = job^


# -----------------------------------------------------------------------------
# BlockingPool and BlockingCall
# -----------------------------------------------------------------------------


struct BlockingCall[J: BlockingJob](Movable):
    """One job handed to the pool, from `spawn_blocking` until it is dropped:
    it owns the completion entry the job's result comes through. A task holds
    it in its body across the steps it waits. Dropping it frees the entry; a
    result that comes after that is dropped."""

    var _entry: _Completion
    var _slot: ArcPointer[_ResultSlot[Self.J.Output]]

    def __init__(
        out self,
        var entry: _Completion,
        var slot: ArcPointer[_ResultSlot[Self.J.Output]],
    ):
        self._entry = entry^
        self._slot = slot^

    def op_id(self) -> Int64:
        """The op id of the call's completion entry."""
        return self._entry.op_id()

    def poll(mut self, mut io: StepIo) -> BlockingPoll[Self.J.Output]:
        """BLOCKING_DONE with the job's result once it is written, spending
        one unit of the step's budget; the result is given once. BLOCKING_YIELD,
        without a look, when the budget is spent. Else BLOCKING_PENDING: the
        task `io` names waits in the entry, and the result wakes it."""
        if not io._may_proceed():
            return BlockingPoll[Self.J.Output](
                BLOCKING_YIELD, Optional[Self.J.Output]()
            )
        if not self._entry.is_ready() and self._entry.park(io._waiter):
            return BlockingPoll[Self.J.Output](
                BLOCKING_PENDING, Optional[Self.J.Output]()
            )
        io._spend()
        var value = Optional[Self.J.Output]()
        swap(value, self._slot[].value)
        return BlockingPoll[Self.J.Output](BLOCKING_DONE, value^)


struct BlockingPool[J: BlockingJob](Movable):
    """A handle to the blocking pool of a work-stealing runtime
    (`WorkStealingRuntime.blocking_pool()`). `clone` makes another; a task
    holds one in its body to hand jobs to the pool from its steps."""

    var _state: ArcPointer[_PoolState[Self.J]]
    var _reactor: SharedReactor

    def __init__(
        out self,
        var state: ArcPointer[_PoolState[Self.J]],
        var reactor: SharedReactor,
    ):
        self._state = state^
        self._reactor = reactor^

    def clone(self) -> Self:
        return Self(
            ArcPointer[_PoolState[Self.J]](copy=self._state),
            self._reactor.clone(),
        )

    def spawn_blocking(
        mut self, mut io: StepIo, var job: Self.J
    ) raises -> BlockingCall[Self.J]:
        """Queue `job` for a pool thread, for the task `io` names (a `StepIo`
        made outside a runtime names none, and its job is never dropped for
        a cancellation). Poll the returned call for the result.

        Raises with `BlockingQueueFullError`'s message when the queue's
        places are all taken, and with `RegistrationLimitError`'s when every
        registration entry is in use. Either way `job` is dropped and nothing
        is queued."""
        var entry = self._reactor._take_completion()
        var slot = ArcPointer[_ResultSlot[Self.J.Output]](
            _ResultSlot[Self.J.Output]()
        )
        var queued = _Queued[Self.J](
            job^,
            ArcPointer[_ResultSlot[Self.J.Output]](copy=slot),
            entry.index(),
            entry.generation(),
            io._waiter,
        )
        if not _push_job(self._state, queued^):
            raise Error(String(BlockingQueueFullError(self._state[].capacity)))
        return BlockingCall[Self.J](entry^, slot^)


# -----------------------------------------------------------------------------
# A pool thread.
# -----------------------------------------------------------------------------


struct _BlockingThread[T: StealableTask, J: BlockingJob](ThreadBody):
    """The body of one pool thread (`NamedThread` in runtime.mojo): it takes
    jobs until the pool stops. Everything it shares it reaches through its
    own handles."""

    var pool: ArcPointer[_PoolState[Self.J]]
    var shared: ArcPointer[_Shared[Self.T]]
    var reactor: SharedReactor
    var global_q: GlobalQueue[Self.T]
    var idle: ArcPointer[_Idle]
    # The token a fill takes; at most one, emptied after each job.
    var woken: List[UInt64]

    def __init__(
        out self,
        var pool: ArcPointer[_PoolState[Self.J]],
        var shared: ArcPointer[_Shared[Self.T]],
    ):
        self.reactor = shared[].reactor.clone()
        self.global_q = shared[].global_q.clone()
        self.idle = ArcPointer[_Idle](copy=shared[].idle)
        self.pool = pool^
        self.shared = shared^
        self.woken = List[UInt64](capacity=1)

    def run(mut self) raises:
        """Take and run jobs until the pool stops; the jobs queued then are
        left for the runtime to drop."""
        while True:
            # Read the word before the queue: a push after this read changes
            # it, and the wait below returns at once.
            var seen = self.pool[].work[].load()
            if self.pool[].stopping[].load() != Int32(0):
                return
            var next = _pop_job(self.pool)
            if not next:
                _ = wait_on_address(self.pool[].work[], seen)
                continue
            var job = next.take()
            if not self._task_waits(job.waiter):
                _ = job^
                continue
            _ = self.pool[].busy[].fetch_add(Int64(1))
            self._run_job(job^)
            _ = self.pool[].busy[].fetch_sub(Int64(1))

    def _task_waits(mut self, waiter: UInt64) -> Bool:
        """Whether the job of `waiter`'s task should run: a call made outside
        a task (token 0) always runs; a task that is cancelled, or has
        completed (its token names nothing now), does not want its job."""
        if waiter == UInt64(0):
            return True
        var found = self.shared[].slots.task(waiter)
        if not found:
            return False
        return not found.value().state().is_cancelled()

    def _run_job(mut self, var job: _Queued[Self.J]):
        """Run the job, write its result through its entry if the entry is
        still the one it was queued with, and wake the task that waits."""
        var result = job.job.run()
        if not self.reactor._fill_begin(job.index, job.generation):
            _ = result^
            return
        job.slot[].value = Optional[Self.J.Output](result^)
        self.reactor._fill_end(job.index, self.woken)
        for i in range(len(self.woken)):
            var found = self.shared[].slots.task(self.woken[i])
            if not found:
                continue
            var task = found.take()
            var queued = task.wake()
            if queued:
                var ready = queued.take()
                ready._mark_queued(now_ns())
                self.global_q.push(ready^)
                _notify_one(self.idle)
        self.woken.clear()
