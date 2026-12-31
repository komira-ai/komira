# =============================================================================
# async_rt.work_stealing.worker — the worker loop of the work-stealing runtime
# =============================================================================
# One worker thread of `WorkStealingRuntime` (runtime.mojo), after tokio's
# `runtime/scheduler/multi_thread/worker.rs`. In each turn a worker takes the
# first of these that has a task (docs/design/work_stealing_runtime.md,
# "Queues and stealing"):
#
#   1. every `global_queue_interval` turns, the global queue first, so tasks
#      from outside are not starved by a busy ring. The interval tunes
#      itself: 200 µs over a moving average of step time (weight 0.1 per
#      step), kept between 2 and 127, starting at 61;
#   2. its own ring;
#   3. the global queue: `min(len / workers + 1, free ring slots, 128)`
#      tasks in one batch;
#   4. a steal, as a searcher, if fewer than half of the workers search: it
#      starts at a random worker, tries each other worker once, and takes
#      half of the first ring that is not empty; then the global queue once
#      more;
#   5. else it parks (idle.mojo), after this one round.
#
# The driver of the shared reactor (shared_reactor.mojo, docs/design/
# work_stealing_runtime.md "I/O: one shared reactor"):
#
#   - a worker that parks takes the driver if no one holds it, and waits in
#     the reactor's poll until the next timer's deadline (with no limit while
#     no timer is set); else it waits on its own word. So the last worker to
#     park always waits in the driver.
#   - the holder runs no task while it holds the driver. After a poll it
#     wakes the tasks whose waiters the events took, onto its own ring,
#     releases the driver, and only then runs them.
#   - eager hand-off: a worker that comes out of the driver with tasks wakes
#     one parked worker (`notify_one`) before it runs them, so that worker can
#     take the driver while this one runs a task that may be long.
#   - a busy worker polls with timeout 0 every `_EVENT_INTERVAL` (61) turns,
#     if no one holds the driver (tokio's maintenance step).
#   - each turn at the driver, a wait or a maintenance poll, first fires the
#     timers that are due (timers.mojo, `_driver_turn`). So a timer fires
#     while every worker is busy, at the next maintenance poll.
#
# Each step gets this worker's `StepIo` (step_io.mojo), refilled with the
# cooperative budget; a step that ran out of it counts one `budget_yields`.
#
# After each step the worker drains the shared reactor's posted list
# (waits.mojo): a step that signalled a wait on a completion entry (a send,
# a notify, an unlock, the completion of a task a join waits for) wakes the
# waiting task onto this worker's ring, and a parked worker is woken to
# steal it.
#
# A step that yields, or parks with a wake that came while it ran, puts its
# task at the back of this worker's ring and calls `notify_one`, so a parked
# worker can come and steal it. A searcher that finds a task stops searching;
# when it was the last searcher and a task is still waiting in some queue, it
# wakes another worker, so wake-ups chain one at a time.
#
# The LIFO slot of the design is filled by a spawn or a wake inside a step on
# this worker. Until a step is handed its worker (step 9 of the design), every
# spawn comes from outside the workers and goes to the global queue, so the
# loop does not look at the slot.
#
# The thread. A worker's state (`_WorkerCore`) lives in a slab the runtime
# owns, which it neither grows nor frees until it has joined every worker
# thread. The thread is started with the address of its own entry of that
# slab, the one raw pointer here, and it alone touches that entry until it is
# joined. Everything it shares with other threads it reaches through its own
# `ArcPointer` handles.
# =============================================================================

from std.ffi import external_call
from std.memory import (
    ArcPointer,
    OwnedPointer,
    Pointer,
)
from std.memory.alloc import unsafe_alloc

from atomic_alias import (
    AtomicI32,
    AtomicI64,
)
from clock.clock import now_ns
from containers.slab import Slab

from async_rt.runtime.nested_runtime import mark_thread_drives_runtime
from async_rt.runtime.wake_primitives import wake_all_by_address
from async_rt.work_stealing.global_queue import GlobalQueue
from async_rt.work_stealing.idle import (
    _Idle,
    _end_search,
    _is_shut_down,
    _notify_one,
    _park_worker,
    _try_start_search,
    _unpark_self,
    _wait_unparked,
)
from async_rt.work_stealing.local_queue import (
    LocalQueue,
    Stealer,
)
from async_rt.work_stealing.metrics import (
    _WorkerCounters,
    _add,
    ready_wait_bucket,
)
from async_rt.work_stealing.shared_reactor import SharedReactor
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    Notified,
    StealableTask,
)
from async_rt.work_stealing.task_slots import _TaskSlots
from async_rt.work_stealing.timers import _driver_turn
from async_rt.work_stealing.waits import _drain_posted


# -----------------------------------------------------------------------------
# The global queue interval.
# -----------------------------------------------------------------------------


comptime _GLOBAL_INTERVAL_TARGET_NS: Float64 = 200_000.0
comptime _GLOBAL_INTERVAL_START: Int = 61
comptime _GLOBAL_INTERVAL_MIN: Int = 2
comptime _GLOBAL_INTERVAL_MAX: Int = 127
comptime _STEP_TIME_WEIGHT: Float64 = 0.1

# The turns between two maintenance polls of the driver (tokio's
# `event_interval`).
comptime _EVENT_INTERVAL: UInt32 = 61

# The tokens one poll can hand back: two waiters for each of the 64 events a
# poll reads. A turn of the driver also hands back one for each timer that
# fired with a waiter, so the list grows past this only when more timers fire
# at once, and never past the `max_registrations` entries they hold.
comptime _TOKENS_PER_POLL: Int = 128


def _step_time_average(average_ns: Float64, step_ns: Float64) -> Float64:
    """The moving average of step time after a step of `step_ns`: it moves a
    tenth of the way to the new step."""
    return average_ns + _STEP_TIME_WEIGHT * (step_ns - average_ns)


def _tuned_global_queue_interval(average_ns: Float64) -> Int:
    """The turns between two looks at the global queue first: 200 µs over the
    average step time, kept between 2 and 127."""
    if average_ns * Float64(_GLOBAL_INTERVAL_MAX) <= _GLOBAL_INTERVAL_TARGET_NS:
        return _GLOBAL_INTERVAL_MAX
    var turns = Int(_GLOBAL_INTERVAL_TARGET_NS / average_ns)
    return max(_GLOBAL_INTERVAL_MIN, min(turns, _GLOBAL_INTERVAL_MAX))


# -----------------------------------------------------------------------------
# What every thread of the runtime shares.
# -----------------------------------------------------------------------------


def _new_i64() -> OwnedPointer[AtomicI64]:
    var raw = unsafe_alloc[AtomicI64](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI64 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it.
    raw[] = AtomicI64(Int64(0))
    return OwnedPointer[AtomicI64](unsafe_from_raw_pointer=raw)


def _new_i32() -> OwnedPointer[AtomicI32]:
    var raw = unsafe_alloc[AtomicI32](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI32 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it.
    raw[] = AtomicI32(Int32(0))
    return OwnedPointer[AtomicI32](unsafe_from_raw_pointer=raw)


struct _Shared[T: StealableTask](Movable, Deinitable):
    """The state of a runtime that its workers, its spawner and its join
    handles share, through `ArcPointer`. Every size is fixed when it is
    made."""

    var idle: ArcPointer[_Idle]
    # One handle per worker's ring, read only for its depth.
    var rings: Slab[Stealer[Self.T]]
    # A handle to the global queue, read only for its depth.
    var global_q: GlobalQueue[Self.T]
    var counters: List[ArcPointer[_WorkerCounters]]
    var max_tasks: Int
    # Tasks spawned and not complete; at most `max_tasks`.
    var live: OwnedPointer[AtomicI64]
    var spawn_refused: OwnedPointer[AtomicI64]
    # 1 once the runtime has stopped its workers and ended every queued
    # task: a task that is not complete then never will be.
    var closed: OwnedPointer[AtomicI32]
    # Raised at each completion; a join waits on it.
    var completions: OwnedPointer[AtomicI32]
    # The joins waiting on `completions`; a completion wakes them only when
    # there is one.
    var joiners: OwnedPointer[AtomicI32]
    # The live tasks by waiter token, `max_tasks` slots.
    var slots: _TaskSlots[Self.T]
    var reactor: SharedReactor

    def __init__(
        out self,
        max_tasks: Int,
        var idle: ArcPointer[_Idle],
        var rings: Slab[Stealer[Self.T]],
        var global_q: GlobalQueue[Self.T],
        var counters: List[ArcPointer[_WorkerCounters]],
        var reactor: SharedReactor,
    ):
        self.slots = _TaskSlots[Self.T](max_tasks)
        self.reactor = reactor^
        self.idle = idle^
        self.rings = rings^
        self.global_q = global_q^
        self.counters = counters^
        self.max_tasks = max_tasks
        self.live = _new_i64()
        self.spawn_refused = _new_i64()
        self.closed = _new_i32()
        self.completions = _new_i32()
        self.joiners = _new_i32()


def _task_completed[T: StealableTask](
    mut shared: ArcPointer[_Shared[T]], var task: Notified[T]
):
    """End a task whose outcome is stored: free its slot, count it gone,
    publish its COMPLETE, and wake the joins that wait. The slot is free
    before `live` drops, so a spawn the drop lets in finds one. `live` drops
    before COMPLETE, so a join that returns, and a spawn after it, never
    count the task alive. A join that reads `completions` before the raise
    here and then misses COMPLETE is woken by it. A task spawned with a
    `TaskJoin` hands its outcome to the join after `live` drops, for the
    same reason."""
    shared[].slots.release(task._waiter())
    _ = shared[].live[].fetch_sub(Int64(1))
    task._deliver_join()
    task^._publish_complete()
    _ = shared[].completions[].fetch_add(Int32(1))
    if shared[].joiners[].load() > Int32(0):
        _ = wake_all_by_address(shared[].completions[])


def _work_pending[T: StealableTask](shared: ArcPointer[_Shared[T]]) -> Bool:
    """Whether a task waits in any worker's ring or in the global queue."""
    for i in range(len(shared[].rings)):
        if shared[].rings[i].len() > 0:
            return True
    return shared[].global_q.len() > 0


# -----------------------------------------------------------------------------
# A worker.
# -----------------------------------------------------------------------------


struct _WorkerCore[T: StealableTask](Movable, Deinitable):
    """One worker's state. Only its thread touches it while the thread
    runs."""

    var index: Int
    var workers: Int
    var shared: ArcPointer[_Shared[Self.T]]
    var idle: ArcPointer[_Idle]
    var counters: ArcPointer[_WorkerCounters]
    var local: LocalQueue[Self.T]
    var global_q: GlobalQueue[Self.T]
    # One handle per worker's ring, in worker order; its own is not used.
    var stealers: Slab[Stealer[Self.T]]
    var searching: Bool
    var tick: UInt32
    var interval: UInt32
    var average_step_ns: Float64
    var random: UInt32
    var reactor: SharedReactor
    var io: StepIo
    # The tokens a turn of the driver hands back (`_TOKENS_PER_POLL`),
    # emptied after each turn.
    var tokens: List[UInt64]

    def __init__(
        out self,
        index: Int,
        var shared: ArcPointer[_Shared[Self.T]],
        var local: LocalQueue[Self.T],
        var global_q: GlobalQueue[Self.T],
        var stealers: Slab[Stealer[Self.T]],
    ):
        self.index = index
        self.workers = len(stealers)
        self.idle = ArcPointer[_Idle](copy=shared[].idle)
        self.counters = ArcPointer[_WorkerCounters](
            copy=shared[].counters[index]
        )
        self.reactor = shared[].reactor.clone()
        self.io = StepIo()
        self.tokens = List[UInt64](capacity=_TOKENS_PER_POLL)
        self.shared = shared^
        self.local = local^
        self.global_q = global_q^
        self.stealers = stealers^
        self.searching = False
        self.tick = UInt32(0)
        self.interval = UInt32(_GLOBAL_INTERVAL_START)
        self.average_step_ns = _GLOBAL_INTERVAL_TARGET_NS / Float64(
            _GLOBAL_INTERVAL_START
        )
        # xorshift32 needs a state that is not 0.
        self.random = UInt32(index) * UInt32(0x9E3779B9) + UInt32(1)

    def run(mut self):
        """The worker's loop, until the runtime shuts down."""
        while not _is_shut_down(self.idle):
            self.tick += 1
            if self.tick % _EVENT_INTERVAL == 0:
                self._maintain()
            var task = self._next_task()
            if not task:
                task = self._steal_work()
            if task:
                self._run_task(task.take())
                continue
            self._park()

    def _next_task(mut self) -> Optional[Notified[Self.T]]:
        if self.tick % self.interval == 0:
            self.interval = UInt32(
                _tuned_global_queue_interval(self.average_step_ns)
            )
            var from_global = self.global_q.pop()
            if from_global:
                return from_global^
            return self.local.pop()
        var mine = self.local.pop()
        if mine:
            return mine^
        var waiting = self.global_q.len()
        if waiting == 0:
            return Optional[Notified[Self.T]]()
        return self.local.pull_from(
            self.global_q, waiting // self.workers + 1
        )

    def _next_random(mut self) -> UInt32:
        var x = self.random
        x ^= x << 13
        x ^= x >> 17
        x ^= x << 5
        self.random = x
        return x

    def _steal_work(mut self) -> Optional[Notified[Self.T]]:
        """One round of stealing, as a searcher; then the global queue once
        more. Nothing when the worker may not search, or found nothing; each
        such pass counts one `steal_rounds`, here and nowhere else, so a
        worker that passed through here more than once before a park counts
        more rounds than parks."""
        if not self.searching:
            if not _try_start_search(self.idle):
                _add(self.counters[].steal_rounds[], 1)
                return Optional[Notified[Self.T]]()
            self.searching = True
        var start = Int(self._next_random() % UInt32(self.workers))
        for k in range(self.workers):
            var victim = (start + k) % self.workers
            if victim == self.index:
                continue
            # The count is the task run now plus the growth of this worker's
            # ring. Another searcher that steals from this ring between the
            # two reads makes it come out low; with no such steal it is the
            # batch.
            var before = self.local.len()
            var got = self.stealers[victim].steal_into(self.local)
            if got:
                _add(
                    self.counters[].steal_count[],
                    1 + self.local.len() - before,
                )
                _add(self.counters[].steal_operations[], 1)
                return got^
        var from_global = self.global_q.pop()
        if not from_global:
            _add(self.counters[].steal_rounds[], 1)
        return from_global^

    def _stop_searching(mut self):
        """A searcher found a task. The last searcher to stop wakes another
        worker when a task still waits, so the search goes on."""
        if not self.searching:
            return
        self.searching = False
        if _end_search(self.idle) and _work_pending(self.shared):
            _notify_one(self.idle)

    def _run_task(mut self, var task: Notified[Self.T]):
        self._stop_searching()
        var start = now_ns()
        var queued = task._queued_at()
        var wait = start - queued if start > queued else UInt64(0)
        _add(self.counters[].ready_wait[ready_wait_bucket(wait)][], 1)
        var ran = task^._run(self.io)
        var end = now_ns()
        if self.io._ran_out:
            _add(self.counters[].budget_yields[], 1)
        var took = end - start if end > start else UInt64(0)
        _add(self.counters[].steps[], 1)
        _add(self.counters[].busy_ns[], Int(took))
        self.average_step_ns = _step_time_average(
            self.average_step_ns, Float64(took)
        )
        var finished = ran.take_finished()
        if finished:
            _task_completed(self.shared, finished.take())
        var again = ran.take_again()
        if again:
            var requeued = again.take()
            requeued._mark_queued(end)
            self.local.push_back(requeued^, self.global_q)
            _notify_one(self.idle)
        if _drain_posted(self.reactor._state, self.tokens) > 0:
            if self._wake_tokens() > 0:
                _notify_one(self.idle)

    def _park(mut self):
        """Park until a wake, after the one round of stealing that found
        nothing. The last searcher to park looks at every queue once more
        first, and wakes a worker (perhaps itself) if one holds a task. A
        worker that takes the driver waits in it, and may come out with
        tasks of its own (module header)."""
        _add(self.counters[].park_count[], 1)
        var last = _park_worker(self.idle, self.index, self.searching)
        self.searching = False
        if last and _work_pending(self.shared):
            _notify_one(self.idle)
        if self.reactor._try_take_driver(self.index):
            var pushed = self._wait_in_driver()
            self.reactor._release_driver()
            if pushed > 0:
                if not _unpark_self(self.idle, self.index):
                    # A wake took this worker off `sleepers` first, and
                    # counted it a searcher (or the runtime shut down, and
                    # the loop ends).
                    self.searching = True
                _add(self.counters[].unpark_count[], 1)
                # Eager hand-off: a parked worker takes the driver while this
                # one runs the tasks.
                _notify_one(self.idle)
                return
        _wait_unparked(self.idle, self.index)
        if _is_shut_down(self.idle):
            return
        _add(self.counters[].unpark_count[], 1)
        # `notify_one` counted this worker as a searcher when it woke it.
        self.searching = True

    def _wait_in_driver(mut self) -> Int:
        """Take turns at the driver (timers.mojo), each waiting until the
        next timer's deadline (no limit while no timer is set), until a turn
        wakes a task onto this worker's ring, a wake clears this worker's
        word, or the runtime shuts down. Returns the tasks woken, or 0. A
        poll that fails (epoll_wait or kevent failing other than EINTR) ends
        the wait, with the tasks of the timers that fired before it, or 0;
        with 0 the worker then waits on its word, and the next worker to
        park takes the driver."""
        while True:
            # Read after the driver was taken: the handshake with
            # `notify_one` (idle.mojo).
            if self.idle[].words[self.index][].load() == Int32(0):
                return 0
            if _is_shut_down(self.idle):
                return 0
            try:
                _ = _driver_turn(self.reactor, Int32(-1), self.tokens)
            except:
                # The timers that fired before the poll failed still wake.
                return self._wake_tokens()
            var pushed = self._wake_tokens()
            if pushed > 0:
                return pushed

    def _maintain(mut self):
        """The maintenance poll: if no one holds the driver, take a turn at
        it with timeout 0 (the timers that are due fire), and wake a parked
        worker for the tasks it woke."""
        if not self.reactor._try_take_driver(self.index):
            return
        var pushed = 0
        try:
            _ = _driver_turn(self.reactor, Int32(0), self.tokens)
            pushed = self._wake_tokens()
        except:
            # The timers that fired before the poll failed still wake.
            pushed = self._wake_tokens()
        self.reactor._release_driver()
        if pushed > 0:
            _notify_one(self.idle)

    def _wake_tokens(mut self) -> Int:
        """Wake the tasks the tokens of the last turn name, onto this
        worker's ring (half of it to the global queue when it is full), and
        empty the tokens. Returns the tasks queued: a token of a task that
        completed, or a task already queued or running, queues none."""
        var pushed = 0
        var now = now_ns()
        for i in range(len(self.tokens)):
            var found = self.shared[].slots.task(self.tokens[i])
            if not found:
                continue
            var task = found.take()
            var woken = task.wake()
            if woken:
                var queued = woken.take()
                queued._mark_queued(now)
                self.local.push_back(queued^, self.global_q)
                pushed += 1
        self.tokens.clear()
        return pushed


# -----------------------------------------------------------------------------
# The worker threads.
# -----------------------------------------------------------------------------


# FFI-BOUNDARY: the worker threads. The runtime owns each thread from
# `_start_worker_thread` to `_join_worker_thread`; the C side holds the
# `_WorkerCore` address it is given (an entry of the runtime's `_cores` slab)
# for the thread's life and frees nothing. The pointers cross as opaque
# `void *` with a concrete origin.
# SAFETY: a `_ThreadArg` is only ever the address of one `_WorkerCore` entry
# of `WorkStealingRuntime._cores`, or NULL. Its origin is `ImmStaticOrigin`
# because the entry outlives the thread that holds the address: the slab is
# built at its final length before any thread starts and is neither grown,
# moved out of, nor freed until `_stop` has joined every thread. The only
# write through it is the worker's own, from its thread (`_worker_entry`).
comptime _ThreadArg = Pointer[NoneType, ImmStaticOrigin]

# The stack of every worker thread, as `pthread_worker.mojo` gives the
# per-core workers: 8 MiB on every platform (macOS would give 512 KiB).
comptime _WORKER_STACK_BYTES: Int = 8 * 1024 * 1024


@always_inline
def _null_arg() -> _ThreadArg:
    """A NULL opaque argument.

    # SAFETY: `Optional[UnsafePointer[...]]` is layout-compatible with the
    # bare pointer; `None` is the all-zero NULL bit pattern.
    """
    var none: Optional[_ThreadArg] = None
    return Pointer(to=none).unsafe_bitcast[_ThreadArg]()[]


def _worker_entry[T: StealableTask](arg: _ThreadArg) -> _ThreadArg:
    """The thread's start routine: mark the thread as one that drives a
    runtime (a task that starts a `BlockingRuntime` on it then gets
    `NestedRuntimeError`), and run the worker's loop.

    # SAFETY: FFI-BOUNDARY. `arg` is the address of this thread's
    # `_WorkerCore`, an entry of the runtime's `_cores` slab, which the
    # runtime neither grows nor frees until it has joined this thread. No
    # other thread touches that entry until then.
    """
    mark_thread_drives_runtime()
    var core = arg.unsafe_bitcast[_WorkerCore[T]]().unsafe_mut_cast[True]()
    core[].run()
    return _null_arg()


def _start_worker_thread[
    T: StealableTask
](mut thread_id: Int64, mut core: _WorkerCore[T]) -> Int32:
    """Start the thread of `core`; its handle goes to `thread_id`. Returns
    the code of `pthread_create` (0 on success)."""
    # SAFETY: `core` is an entry of the runtime's `_cores` slab, which has
    # its final length and is neither grown nor freed until the thread is
    # joined (`_stop` in runtime.mojo), so the address stays valid for the
    # thread's life.
    var arg = (
        Pointer(to=core)
        .unsafe_bitcast[NoneType]()
        .unsafe_mut_cast[False]()
        .unsafe_origin_cast[ImmStaticOrigin]()
    )
    return external_call["komira_pthread_create_sized", Int32](
        # SAFETY: `thread_id` is the caller's `_thread_ids` entry, borrowed
        # mutably for this call; `pthread_create` writes the handle there
        # before it returns and keeps no pointer to it.
        Pointer(to=thread_id).unsafe_bitcast[UInt8](),
        _worker_entry[T],
        arg,
        _WORKER_STACK_BYTES,
    )


def _join_worker_thread(thread_id: Int64) -> Int32:
    """Wait for a worker thread to exit; its return value is dropped."""
    return external_call["pthread_join", Int32](
        thread_id, _null_arg().unsafe_bitcast[UInt8]()
    )
