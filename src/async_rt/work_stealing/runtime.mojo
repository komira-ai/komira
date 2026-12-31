# =============================================================================
# async_rt.work_stealing.runtime — WorkStealingRuntime
# =============================================================================
# The runtime of docs/design/work_stealing_runtime.md for a service that
# shares its host with other processes: unpinned workers, one per logical CPU
# the process may use (`host_probe.service_worker_count`), that take tasks
# from their own rings and a global queue, steal half of another worker's
# ring when they have none, and park after one round of stealing that found
# nothing. tokio's multi-thread scheduler is the model; the worker loop is
# worker.mojo, the parking idle.mojo.
#
#   var rt = WorkStealingRuntime[MyTask, MyJob](
#       WorkStealingConfig(
#           blocking_queue=256,
#           blocking_threads=8,
#           max_registrations=4096,
#           max_tasks=1024,
#       )
#   )
#   var reactor = rt.reactor()
#   var reg = reactor.register(fd)             # a descriptor, for a task to own
#   var timer = Timer(reactor, deadline_ns=d)  # a deadline (timers.mojo)
#   var pool = rt.blocking_pool()              # for a task to hand jobs to
#   var handle = rt.spawn(MyTask(...))  # raises TaskLimitError past max_tasks
#   var outcome = handle^.join()        # from a thread outside the runtime
#   var join = rt.spawn_with_task_join(MyTask(...))  # for a task to wait on
#
# One runtime runs one body type `T: StealableTask`, the type of the queues
# it is built on, and one job type `J: BlockingJob` for its blocking pool
# (`NoBlockingJob` when it names none). A service with several kinds of task
# gives them one body type (a struct that holds which kind it runs), and the
# same for its jobs.
#
# What this step has, and what it has not yet (the design's "Order of work"):
#
#   - I/O goes through the shared reactor (shared_reactor.mojo): a task
#     reads and writes through a `Registration` and parks in its waiter
#     field; the workers take turns at the driver (worker.mojo). A
#     `Registration` is made from `reactor()`, by any thread. A step is
#     handed the worker's `StepIo`, with the cooperative budget.
#   - Timers are on the shared reactor's one timer wheel (timers.mojo): a
#     task parks on a `Timer`, and whoever holds the driver fires it. A
#     `Timer` takes an entry of the registration table. `timer_advance`
#     moves the wheel's time by hand and `timer_now_ns` reads it.
#   - Blocking work goes to the blocking pool (blocking_pool.mojo): a task
#     hands a job to it with `BlockingPool.spawn_blocking` and parks on the
#     completion entry the job's result comes through.
#   - Every spawn comes from outside the workers and goes to the global
#     queue. A spawn inside a step, to the LIFO slot of its worker, needs a
#     step that is handed its worker (step 9).
#   - A join blocks the thread that calls it, so it is for threads outside
#     the runtime. A task that waits for another task's outcome holds the
#     `TaskJoin` that `spawn_with_task_join` gives (task_join.mojo) and waits
#     on its completion entry. A task waits on a channel receive, a notify
#     or a lock the same way (task_channel.mojo, task_notify.mojo,
#     task_mutex.mojo); a signal from any thread wakes it (waits.mojo).
#
# Bounds. The number of tasks alive is at most `max_tasks`: past it `spawn`
# raises `TaskLimitError` at once, and nothing is queued. That is the only
# place the runtime refuses a task; a push to a queue never fails ("Why a
# wake never fails"). The registrations, timers and completion entries (of
# the blocking pool and of the waits) in use are at most `max_registrations`
# together: past it `register`, making a `Timer`, `spawn_blocking`, or
# making a wait raises with `RegistrationLimitError`'s message. The blocking
# queue holds at most `blocking_queue` jobs: past it `spawn_blocking` raises
# with `BlockingQueueFullError`'s message. The workers, the rings, the task
# slots, the registration table, the pool's threads and queue, and the
# counters are made once, at start, and never grow.
#
# Shutdown (`signal_shutdown_all`, or dropping the runtime): every pool
# thread stops after the job it runs and is joined, and the jobs still
# queued are dropped without running; then every worker stops after its
# current step and its thread is joined; then every task
# still in a queue ends CANCELLED without another step. A task that parked
# with nothing to wake it never completes; its join gives CANCELLED once the
# runtime has shut down, and it stays counted in `live_tasks`; the runtime
# drops its own reference to it. A spawn after shutdown ends its task
# CANCELLED at once, as tokio's does, once it has a slot: with `max_tasks`
# such parked tasks it raises `TaskLimitError`. A cancel after shutdown
# ends a task that is not complete CANCELLED at once.
# =============================================================================

from std.memory import ArcPointer

from atomic_alias import (
    AtomicI32,
    AtomicI64,
)
from clock.clock import now_ns
from containers.slab import Slab
from host_probe.service_workers import service_worker_count

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.named_thread import NamedThread
from async_rt.runtime.runtime_trait import (
    MODEL_WORK_STEALING,
    Runtime,
)
from async_rt.runtime.wake_primitives import (
    wait_on_address,
    wake_all_by_address,
)
from async_rt.work_stealing.blocking_pool import (
    BlockingJob,
    BlockingPool,
    NoBlockingJob,
    _BlockingThread,
    _PoolState,
    _drop_queued,
    _stop_pool,
)
from async_rt.work_stealing.global_queue import GlobalQueue
from async_rt.work_stealing.idle import (
    _Idle,
    _notify_one,
    _parked_workers,
    _searching_peak,
    _shut_down_idle,
)
from async_rt.work_stealing.local_queue import (
    LocalQueue,
    Stealer,
)
from async_rt.work_stealing.metrics import (
    WorkStealingMetrics,
    WorkerMetrics,
    _WorkerCounters,
)
from async_rt.work_stealing.shared_reactor import SharedReactor
from async_rt.work_stealing.task_cell import (
    OUTCOME_CANCELLED,
    Notified,
    StealableTask,
    TaskOutcome,
    TaskRef,
)
from async_rt.work_stealing.task_join import TaskJoin
from async_rt.work_stealing.timers import (
    _advance_timers,
    _driver_turn,
    _timer_now_ns,
)
from async_rt.work_stealing.waits import (
    _JoinRoute,
    _ValueSlot,
    _signal_of,
)
from async_rt.work_stealing.worker import (
    _Shared,
    _TOKENS_PER_POLL,
    _WorkerCore,
    _join_worker_thread,
    _start_worker_thread,
    _task_completed,
)


# Who holds the driver while a thread outside the workers polls it
# (`poll_completions`); the workers hold it as their index.
comptime _DRIVER_OUTSIDE: Int = -2


def _timeout_ms(timeout_us: Int32) -> Int32:
    """`timeout_us` in whole milliseconds, rounded up, as the poll takes
    them; -1 (no limit) for any negative value."""
    if timeout_us < 0:
        return Int32(-1)
    return Int32((Int(timeout_us) + 999) // 1000)


struct TaskLimitError(Copyable, Movable, Writable):
    """A spawn refused because `max_tasks` tasks were alive; `max_tasks` is
    the runtime's limit."""

    var max_tasks: Int

    def __init__(out self, max_tasks: Int):
        self.max_tasks = max_tasks

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            "work-stealing runtime: task limit reached (max_tasks=",
            self.max_tasks,
            ")",
        )


struct WorkStealingConfig(Copyable, Movable):
    """The sizes a `WorkStealingRuntime` starts with, from the service's
    config.

    `blocking_queue` is the most jobs the blocking pool holds queued, and
    `blocking_threads` the number of its threads (blocking_pool.mojo).
    `max_registrations` is the size of the shared reactor's registration
    table, at most `MAX_REGISTRATIONS` (shared_reactor.mojo); it counts the
    pool's completion entries too. `max_tasks` is the most tasks alive at
    once. None of these has a default (the design leaves the defaults open).
    `worker_threads` is the worker count; without it the count is
    `host_probe.service_worker_count()`: the logical CPUs of the process's
    affinity mask, capped by its cgroup quota."""

    var blocking_queue: Int
    var blocking_threads: Int
    var max_registrations: Int
    var max_tasks: Int
    var worker_threads: Optional[Int]

    def __init__(
        out self,
        *,
        blocking_queue: Int,
        blocking_threads: Int,
        max_registrations: Int,
        max_tasks: Int,
        worker_threads: Optional[Int] = None,
    ):
        self.blocking_queue = blocking_queue
        self.blocking_threads = blocking_threads
        self.max_registrations = max_registrations
        self.max_tasks = max_tasks
        self.worker_threads = worker_threads


struct WorkStealingJoinHandle[T: StealableTask](Movable, Deinitable):
    """The handle `WorkStealingRuntime.spawn` returns: one holder waits for
    the task's outcome. Dropping it without a join detaches the task, which
    runs on to its end."""

    var _task: TaskRef[Self.T]
    var _shared: ArcPointer[_Shared[Self.T]]

    def __init__(
        out self,
        var task: TaskRef[Self.T],
        var shared: ArcPointer[_Shared[Self.T]],
    ):
        self._task = task^
        self._shared = shared^

    def is_finished(self) -> Bool:
        """Whether the task is complete; `join` then returns at once."""
        return self._task.state().is_complete()

    def cancel(mut self):
        """Cancel the task, from any thread: its next run ends it with the
        outcome CANCELLED and runs no step, and the task is woken so that
        run comes, even when it is parked. A task that is complete keeps its
        outcome. After the runtime has shut down, a task that is not
        complete ends CANCELLED here."""
        var woken = self._task.cancel()
        if not woken:
            return
        var task = woken.take()
        if self._shared[].closed[].load() != Int32(0):
            _end_cancelled(self._shared, task^)
            return
        task._mark_queued(now_ns())
        var global_q = self._shared[].global_q.clone()
        global_q.push(task^)
        var idle = ArcPointer[_Idle](copy=self._shared[].idle)
        _notify_one(idle)

    def join(var self) -> TaskOutcome[Self.T.Output]:
        """Wait for the task's outcome: DONE with its value, ERR with its
        step's message, or CANCELLED when the runtime ended it at shutdown
        (or shut down while it was parked with nothing to wake it).

        The calling thread waits on a word with no timeout, so join from a
        thread outside the runtime: a join inside a step would hold the
        worker that runs it."""
        _ = self._shared[].joiners[].fetch_add(Int32(1))
        while True:
            # Read the completion count before the state: a completion after
            # this read changes the count, and the wait below returns.
            var seen = self._shared[].completions[].load()
            if self._task.state().is_complete():
                break
            if self._shared[].closed[].load() != Int32(0):
                # `closed` is set after every worker has stopped, so a task
                # that finished in a last step is complete by now.
                if self._task.state().is_complete():
                    break
                _ = self._shared[].joiners[].fetch_sub(Int32(1))
                return TaskOutcome[Self.T.Output](
                    OUTCOME_CANCELLED,
                    Optional[Self.T.Output](),
                    String(),
                )
            _ = wait_on_address(self._shared[].completions[], seen)
        _ = self._shared[].joiners[].fetch_sub(Int32(1))
        var outcome = self._task.take_outcome()
        return outcome.take()


def _queue_woken[T: StealableTask](
    mut shared: ArcPointer[_Shared[T]],
    mut global_q: GlobalQueue[T],
    tokens: List[UInt64],
) -> Int:
    """Wake the tasks `tokens` name onto the global queue, from a thread
    outside the workers. Returns the tasks queued: a token of a task that
    completed, or a task already queued or running, queues none."""
    var queued = 0
    for i in range(len(tokens)):
        var found = shared[].slots.task(tokens[i])
        if not found:
            continue
        var task = found.take()
        var woken = task.wake()
        if woken:
            var ready = woken.take()
            ready._mark_queued(now_ns())
            global_q.push(ready^)
            queued += 1
    return queued


def _claim_task_slot[
    T: StealableTask
](mut shared: ArcPointer[_Shared[T]]) -> Bool:
    """Count one more task alive if fewer than `max_tasks` are; else count
    the refusal. True when the slot was taken."""
    var limit = Int64(shared[].max_tasks)
    while True:
        var alive = shared[].live[].load()
        if alive >= limit:
            _ = shared[].spawn_refused[].fetch_add(Int64(1))
            return False
        var expected = alive
        if shared[].live[].compare_exchange(expected, alive + 1):
            return True


def _end_cancelled[T: StealableTask](
    mut shared: ArcPointer[_Shared[T]], var task: Notified[T]
):
    """End a queued task CANCELLED without a step, and count its
    completion."""
    var ran = task^._cancel_queued()
    var finished = ran.take_finished()
    if finished:
        _task_completed(shared, finished.take())


def _stop[T: StealableTask, J: BlockingJob](
    mut shared: ArcPointer[_Shared[T]],
    mut idle: ArcPointer[_Idle],
    mut global_q: GlobalQueue[T],
    mut cores: Slab[_WorkerCore[T]],
    thread_ids: List[Int64],
    started: Int,
    mut pool: ArcPointer[_PoolState[J]],
    mut pool_threads: Slab[NamedThread[_BlockingThread[T, J]]],
    mut stopped: Bool,
):
    """Shut the runtime down, once: stop and join every pool thread and drop
    the jobs still queued, then stop and join every worker thread, end every
    task still in a queue CANCELLED, and wake every join. A free function, so
    the destructor can run it over its fields."""
    if stopped:
        return
    stopped = True
    # The pool goes first: a result it writes after the workers stop would
    # queue its task where no worker takes it.
    _stop_pool(pool)
    for i in range(len(pool_threads)):
        try:
            _ = pool_threads[i].join()
        except:
            # `run` never raises, and each thread is joined once, here.
            pass
    _drop_queued(pool)
    _shut_down_idle(idle)
    for i in range(started):
        _ = _join_worker_thread(thread_ids[i])
    # No worker thread runs now; this thread alone touches the queues. A
    # cancel from a join handle can still push to the global queue until
    # `closed` is set below; its task waits there, and its join gives
    # CANCELLED.
    for i in range(len(cores)):
        while True:
            var task = cores[i].local.pop()
            if not task:
                break
            _end_cancelled(shared, task.take())
    while True:
        var task = global_q.pop()
        if not task:
            break
        _end_cancelled(shared, task.take())
    # A task still parked never runs again; drop the runtime's reference to
    # it, so it lives only as long as its join handle.
    shared[].slots.retire_all()
    shared[].closed[].store(Int32(1))
    _ = shared[].completions[].fetch_add(Int32(1))
    _ = wake_all_by_address(shared[].completions[])


struct WorkStealingRuntime[
    T: StealableTask, J: BlockingJob = NoBlockingJob
](Runtime):
    """A work-stealing runtime of unpinned worker threads, for a service
    that shares its host (module header). It conforms to `Runtime` with
    `RUNTIME_MODEL == MODEL_WORK_STEALING` and `TASKS_ARE_THREAD_PINNED ==
    False`: a task may resume on any worker.

    Dropping the runtime shuts it down, and Mojo drops a value after its
    last use: keep the runtime alive (use it, or `_ = rt^`) until the joins
    that wait for its tasks have returned, or those tasks end CANCELLED."""

    comptime Sink = NoopSink
    comptime RUNTIME_MODEL: UInt8 = MODEL_WORK_STEALING
    comptime TASKS_ARE_THREAD_PINNED: Bool = False

    var _shared: ArcPointer[_Shared[Self.T]]
    var _idle: ArcPointer[_Idle]
    # This thread's handle to the global queue, for spawns.
    var _global: GlobalQueue[Self.T]
    # The workers' state, one entry per worker thread. Neither grown nor
    # freed, and not touched by this thread, until every thread is joined.
    var _cores: Slab[_WorkerCore[Self.T]]
    var _thread_ids: List[Int64]
    var _started: Int
    # The blocking pool: its queue, which `BlockingPool` handles share, and
    # its threads, started after the workers.
    var _pool: ArcPointer[_PoolState[Self.J]]
    var _pool_threads: Slab[NamedThread[_BlockingThread[Self.T, Self.J]]]
    var _stopped: Bool

    def __init__(out self, config: WorkStealingConfig) raises:
        """Make the shared reactor and start the workers:
        `config.worker_threads` of them, or
        `host_probe.service_worker_count()`; then the `blocking_threads`
        threads of the blocking pool. Raises for a `max_tasks`, a
        `blocking_threads` or a `blocking_queue` below 1, for a
        `worker_threads` below 1 (`host_probe`'s message), for a
        `max_registrations` outside `[1, MAX_REGISTRATIONS]`, when the
        reactor's epoll set (kqueue) cannot be made, and when a worker or
        pool thread cannot be started (after stopping the ones that did)."""
        if config.max_tasks < 1:
            raise Error(
                "work-stealing runtime: max_tasks must be at least 1"
                " (max_tasks="
                + String(config.max_tasks)
                + ")"
            )
        if config.blocking_threads < 1:
            raise Error(
                "work-stealing runtime: blocking_threads must be at least 1"
                " (blocking_threads="
                + String(config.blocking_threads)
                + ")"
            )
        if config.blocking_queue < 1:
            raise Error(
                "work-stealing runtime: blocking_queue must be at least 1"
                " (blocking_queue="
                + String(config.blocking_queue)
                + ")"
            )
        var n: Int
        try:
            n = service_worker_count(config.worker_threads)
        except e:
            raise Error(String(e))
        var reactor: SharedReactor
        try:
            reactor = SharedReactor(max_registrations=config.max_registrations)
        except e:
            raise Error(String(e))

        var idle = ArcPointer[_Idle](_Idle(n, reactor.clone()))
        var global_q = GlobalQueue[Self.T]()
        var locals = Slab[LocalQueue[Self.T]].with_capacity(n)
        for _ in range(n):
            locals.append(LocalQueue[Self.T]())
        var rings = Slab[Stealer[Self.T]].with_capacity(n)
        var counters = List[ArcPointer[_WorkerCounters]](capacity=n)
        var stealers = Slab[Slab[Stealer[Self.T]]].with_capacity(n)
        for i in range(n):
            rings.append(locals[i].stealer())
            counters.append(ArcPointer[_WorkerCounters](_WorkerCounters()))
            var mine = Slab[Stealer[Self.T]].with_capacity(n)
            for j in range(n):
                mine.append(locals[j].stealer())
            stealers.append(mine^)
        var shared = ArcPointer[_Shared[Self.T]](
            _Shared[Self.T](
                config.max_tasks,
                ArcPointer[_Idle](copy=idle),
                rings^,
                global_q.clone(),
                counters^,
                reactor^,
            )
        )
        var cores = Slab[_WorkerCore[Self.T]].with_capacity(n)
        for i in range(n):
            cores.append(
                _WorkerCore[Self.T](
                    i,
                    ArcPointer[_Shared[Self.T]](copy=shared),
                    locals.take_at(0),
                    global_q.clone(),
                    stealers.take_at(0),
                )
            )

        self._shared = shared^
        self._idle = idle^
        self._global = global_q^
        self._cores = cores^
        self._thread_ids = List[Int64](length=n, fill=Int64(0))
        self._started = 0
        self._pool = ArcPointer[_PoolState[Self.J]](
            _PoolState[Self.J](config.blocking_queue)
        )
        self._pool_threads = Slab[
            NamedThread[_BlockingThread[Self.T, Self.J]]
        ].with_capacity(config.blocking_threads)
        self._stopped = False

        for i in range(n):
            var rc = _start_worker_thread(self._thread_ids[i], self._cores[i])
            if rc != Int32(0):
                _stop(
                    self._shared,
                    self._idle,
                    self._global,
                    self._cores,
                    self._thread_ids,
                    self._started,
                    self._pool,
                    self._pool_threads,
                    self._stopped,
                )
                raise Error(
                    "work-stealing runtime: starting worker "
                    + String(i)
                    + " of "
                    + String(n)
                    + " failed (rc="
                    + String(rc)
                    + ")"
                )
            self._started += 1

        for i in range(config.blocking_threads):
            var body = _BlockingThread[Self.T, Self.J](
                ArcPointer[_PoolState[Self.J]](copy=self._pool),
                ArcPointer[_Shared[Self.T]](copy=self._shared),
            )
            try:
                self._pool_threads.append(
                    NamedThread[_BlockingThread[Self.T, Self.J]](
                        "ws-blk-" + String(i), body^
                    )
                )
            except e:
                _stop(
                    self._shared,
                    self._idle,
                    self._global,
                    self._cores,
                    self._thread_ids,
                    self._started,
                    self._pool,
                    self._pool_threads,
                    self._stopped,
                )
                raise Error(
                    "work-stealing runtime: starting blocking thread "
                    + String(i)
                    + " of "
                    + String(config.blocking_threads)
                    + " failed: "
                    + String(e)
                )

    def __deinit__(deinit self):
        """Shut down as `signal_shutdown_all` does, if it has not been."""
        _stop(
            self._shared,
            self._idle,
            self._global,
            self._cores,
            self._thread_ids,
            self._started,
            self._pool,
            self._pool_threads,
            self._stopped,
        )

    def spawn(
        mut self, var body: Self.T
    ) raises TaskLimitError -> WorkStealingJoinHandle[Self.T]:
        """Run `body` as a new task. It goes to the global queue and one
        parked worker is woken, if no worker is searching already.

        Raises:
            TaskLimitError: `max_tasks` tasks are alive; `body` is dropped and
                nothing is queued.
        """
        if not _claim_task_slot(self._shared):
            raise TaskLimitError(self._shared[].max_tasks)
        var task = TaskRef[Self.T].new(body^)
        var handle = WorkStealingJoinHandle[Self.T](
            task.clone(), ArcPointer[_Shared[Self.T]](copy=self._shared)
        )
        self._launch(task^)
        return handle^

    def spawn_with_task_join(
        mut self, var body: Self.T
    ) raises -> TaskJoin[Self.T.Output]:
        """Run `body` as a new task, as `spawn` does, and give the
        `TaskJoin` a task holds to wait for its outcome (task_join.mojo).
        There is no `WorkStealingJoinHandle` for it. The join takes a
        completion entry of the shared reactor.

        Raises with `RegistrationLimitError`'s message when every entry of
        the registration table is in use, and with `TaskLimitError`'s when
        `max_tasks` tasks are alive; either way `body` is dropped, no entry
        is kept and nothing is queued."""
        var reactor = self._shared[].reactor.clone()
        var entry = reactor._take_completion()
        if not _claim_task_slot(self._shared):
            raise Error(String(TaskLimitError(self._shared[].max_tasks)))
        var slot = ArcPointer[_ValueSlot[TaskOutcome[Self.T.Output]]](
            _ValueSlot[TaskOutcome[Self.T.Output]]()
        )
        var task = TaskRef[Self.T].new(body^)
        task._set_join_route(
            _JoinRoute[TaskOutcome[Self.T.Output]](
                ArcPointer[_ValueSlot[TaskOutcome[Self.T.Output]]](copy=slot),
                _signal_of(entry),
            )
        )
        var join = TaskJoin[Self.T.Output](entry^, slot^)
        self._launch(task^)
        return join^

    def _launch(mut self, var task: TaskRef[Self.T]):
        """Give a new task, counted alive, its slot and queue it: on the
        global queue, waking one parked worker; or, after shutdown, end it
        CANCELLED at once."""
        task._set_waiter(self._shared[].slots.claim(task.clone()))
        var woken = task.wake()
        var queued = woken.take()
        if self._stopped:
            _end_cancelled(self._shared, queued^)
            return
        queued._mark_queued(now_ns())
        self._global.push(queued^)
        _notify_one(self._idle)

    def reactor(self) -> SharedReactor:
        """A handle to the runtime's shared reactor, to register descriptors
        with (`SharedReactor.register`). It may outlive the runtime."""
        return self._shared[].reactor.clone()

    def blocking_pool(self) -> BlockingPool[Self.J]:
        """A handle to the runtime's blocking pool, to hand jobs to
        (`BlockingPool.spawn_blocking`). It may outlive the runtime; a job
        queued after the runtime has shut down never runs."""
        return BlockingPool[Self.J](
            ArcPointer[_PoolState[Self.J]](copy=self._pool),
            self._shared[].reactor.clone(),
        )

    def metrics(self) -> WorkStealingMetrics:
        """A snapshot of the counters (metrics.mojo), read with atomic
        loads."""
        var n = len(self._shared[].rings)
        var workers = List[WorkerMetrics](capacity=n)
        for i in range(n):
            workers.append(
                self._shared[].counters[i][].snapshot(
                    self._shared[].rings[i].len()
                )
            )
        return WorkStealingMetrics(
            blocking_busy=Int(self._pool[].busy[].load()),
            blocking_queue_depth=Int(self._pool[].depth[].load()),
            blocking_refused=Int(self._pool[].refused[].load()),
            driver_events=self._shared[].reactor._events(),
            driver_polls=self._shared[].reactor._polls(),
            workers=workers^,
            global_queue_depth=self._shared[].global_q.len(),
            live_tasks=Int(self._shared[].live[].load()),
            spawn_refused=Int(self._shared[].spawn_refused[].load()),
            parked_workers=_parked_workers(self._idle),
            registration_refused=self._shared[].reactor._refused(),
            registrations=self._shared[].reactor._registrations(),
            searching_peak=_searching_peak(self._idle),
        )

    def _check_worker(self, call: String, worker_idx: Int) raises:
        var n = self.worker_count()
        if worker_idx < 0 or worker_idx >= n:
            raise Error(
                "WorkStealingRuntime."
                + call
                + ": worker_idx must be in [0, "
                + String(n)
                + "); got "
                + String(worker_idx)
            )

    # -- Runtime --------------------------------------------------------------

    def worker_count(self) -> Int:
        """Runtime trait: the number of worker threads, fixed at start."""
        return self._idle[].workers

    def poll_completions(
        mut self, worker_idx: Int, timeout_us: Int32,
    ) raises -> Int:
        """Runtime trait. One turn of the shared reactor's driver from this
        thread, if no one holds it: fire the timers that are due, wait up to
        `timeout_us` (rounded up to milliseconds; negative: no limit) and no
        longer than the next timer's deadline for events, wake the tasks
        they free onto the global queue, and return the events (a timer that
        fired is not one). Returns 0 at once when a worker holds the driver,
        or the runtime has shut down. Every worker shares the one reactor,
        so `worker_idx` only has to be in `[0, worker_count())`; outside it,
        this raises. Raises when the poll fails."""
        self._check_worker("poll_completions", worker_idx)
        if self._stopped:
            return 0
        var reactor = self._shared[].reactor.clone()
        if not reactor._try_take_driver(_DRIVER_OUTSIDE):
            return 0
        var tokens = List[UInt64](capacity=_TOKENS_PER_POLL)
        var events = 0
        try:
            events = _driver_turn(reactor, _timeout_ms(timeout_us), tokens)
        except e:
            reactor._release_driver()
            # The timers that fired before the poll failed still wake.
            if _queue_woken(self._shared, self._global, tokens) > 0:
                _notify_one(self._idle)
            raise Error(String(e))
        reactor._release_driver()
        _ = _queue_woken(self._shared, self._global, tokens)
        # Wake a parked worker even when no task was queued: while this
        # thread held the driver a worker that parked could not take it, so
        # perhaps no one waits in it now. The woken worker finds no task,
        # parks again and takes the driver.
        _notify_one(self._idle)
        return events

    def timer_advance(
        mut self, worker_idx: Int, now_ns: Int64,
    ) raises:
        """Runtime trait. Advance the runtime's one timer wheel to `now_ns`
        now, whoever holds the driver: the wheel never moves back, the
        timers whose deadlines it reaches fire, and the tasks parked on them
        are woken onto the global queue before this returns. A test moves
        the wheel's time with it. Every worker shares the one wheel, so
        `worker_idx` only has to be in `[0, worker_count())`; outside it,
        this raises. After shutdown it does nothing."""
        self._check_worker("timer_advance", worker_idx)
        if self._stopped:
            return
        var reactor = self._shared[].reactor.clone()
        var tokens = List[UInt64](capacity=_TOKENS_PER_POLL)
        _advance_timers(reactor, now_ns, tokens)
        if _queue_woken(self._shared, self._global, tokens) > 0:
            _notify_one(self._idle)

    def timer_now_ns(self, worker_idx: Int) -> Int64:
        """Runtime trait. The time of the runtime's one timer wheel, in
        monotonic nanoseconds: the time of its last advance, by the driver
        or by `timer_advance`. It starts at the time the runtime started.
        Every worker shares the one wheel, so `worker_idx` names none."""
        _ = worker_idx
        var reactor = self._shared[].reactor.clone()
        return _timer_now_ns(reactor)

    def signal_shutdown_all(mut self):
        """Runtime trait: shut the runtime down (module header). Waits for
        every pool thread to end the job it runs and every worker to finish
        its current step. A second call does nothing."""
        _stop(
            self._shared,
            self._idle,
            self._global,
            self._cores,
            self._thread_ids,
            self._started,
            self._pool,
            self._pool_threads,
            self._stopped,
        )
