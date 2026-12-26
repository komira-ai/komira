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
#   var rt = WorkStealingRuntime[MyTask](WorkStealingConfig(max_tasks=1024))
#   var handle = rt.spawn(MyTask(...))   # raises TaskLimitError past max_tasks
#   var outcome = handle^.join()         # from a thread outside the runtime
#
# One runtime runs one body type `T: StealableTask`, the type of the queues
# it is built on. A service with several kinds of task gives them one body
# type (a struct that holds which kind it runs).
#
# What this step has, and what it has not yet (the design's "Order of work"):
#
#   - Tasks only yield or finish. There is no I/O: `poll_completions`
#     returns 0 and a parking worker has no driver to take (step 5), and
#     `timer_advance` and `timer_now_ns` are stubs, as on the other
#     conformers (step 6).
#   - Every spawn comes from outside the workers and goes to the global
#     queue. A spawn inside a step, to the LIFO slot of its worker, needs a
#     step that is handed its worker (step 9).
#   - A join blocks the thread that calls it, so it is for threads outside
#     the runtime. A step that waits for another task's result waits on a
#     completion entry (step 11).
#
# Bounds. The number of tasks alive is at most `max_tasks`: past it `spawn`
# raises `TaskLimitError` at once, and nothing is queued. That is the only
# place the runtime refuses a task; a push to a queue never fails ("Why a
# wake never fails"). The workers, the rings and the counters are made once,
# at start, and never grow.
#
# Shutdown (`signal_shutdown_all`, or dropping the runtime): every worker
# stops after its current step and its thread is joined; then every task
# still in a queue ends CANCELLED without another step. A task that parked
# with nothing to wake it never completes; its join gives CANCELLED once the
# runtime has shut down, and it stays counted in `live_tasks`. A spawn after
# shutdown ends its task CANCELLED at once, as tokio's does, once it has a
# slot: with `max_tasks` such parked tasks it raises `TaskLimitError`.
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
from async_rt.runtime.runtime_trait import (
    MODEL_WORK_STEALING,
    Runtime,
)
from async_rt.runtime.wake_primitives import (
    wait_on_address,
    wake_all_by_address,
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
from async_rt.work_stealing.task_cell import (
    OUTCOME_CANCELLED,
    Notified,
    StealableTask,
    TaskOutcome,
    TaskRef,
)
from async_rt.work_stealing.worker import (
    _Shared,
    _WorkerCore,
    _join_worker_thread,
    _start_worker_thread,
    _task_completed,
)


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

    `max_tasks` is the most tasks alive at once; it has no default (the
    design leaves the default open). `worker_threads` is the worker count;
    without it the count is `host_probe.service_worker_count()`: the logical
    CPUs of the process's affinity mask, capped by its cgroup quota."""

    var max_tasks: Int
    var worker_threads: Optional[Int]

    def __init__(
        out self, *, max_tasks: Int, worker_threads: Optional[Int] = None
    ):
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


def _claim_task_slot[T: StealableTask](mut shared: ArcPointer[_Shared[T]]) -> Bool:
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


def _stop[T: StealableTask](
    mut shared: ArcPointer[_Shared[T]],
    mut idle: ArcPointer[_Idle],
    mut global_q: GlobalQueue[T],
    mut cores: Slab[_WorkerCore[T]],
    thread_ids: List[Int64],
    started: Int,
    mut stopped: Bool,
):
    """Shut the runtime down, once: stop and join every worker thread, end
    every task still in a queue CANCELLED, and wake every join. A free
    function, so the destructor can run it over its fields."""
    if stopped:
        return
    stopped = True
    _shut_down_idle(idle)
    for i in range(started):
        _ = _join_worker_thread(thread_ids[i])
    # No worker thread runs now; this thread alone touches the queues.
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
    shared[].closed[].store(Int32(1))
    _ = shared[].completions[].fetch_add(Int32(1))
    _ = wake_all_by_address(shared[].completions[])


struct WorkStealingRuntime[T: StealableTask](Runtime):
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
    var _stopped: Bool

    def __init__(out self, config: WorkStealingConfig) raises:
        """Start the workers: `config.worker_threads` of them, or
        `host_probe.service_worker_count()`. Raises for a `max_tasks` below
        1, for a `worker_threads` below 1 (`host_probe`'s message), and when
        a worker thread cannot be started (after stopping the ones that
        did)."""
        if config.max_tasks < 1:
            raise Error(
                "work-stealing runtime: max_tasks must be at least 1"
                " (max_tasks="
                + String(config.max_tasks)
                + ")"
            )
        var n: Int
        try:
            n = service_worker_count(config.worker_threads)
        except e:
            raise Error(String(e))

        var idle = ArcPointer[_Idle](_Idle(n))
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

    def __deinit__(deinit self):
        """Shut down as `signal_shutdown_all` does, if it has not been."""
        _stop(
            self._shared,
            self._idle,
            self._global,
            self._cores,
            self._thread_ids,
            self._started,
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
        var woken = task.wake()
        var queued = woken.take()
        if self._stopped:
            _end_cancelled(self._shared, queued^)
            return handle^
        queued._mark_queued(now_ns())
        self._global.push(queued^)
        _notify_one(self._idle)
        return handle^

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
            workers=workers^,
            global_queue_depth=self._shared[].global_q.len(),
            live_tasks=Int(self._shared[].live[].load()),
            spawn_refused=Int(self._shared[].spawn_refused[].load()),
            parked_workers=_parked_workers(self._idle),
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
        """Runtime trait. The runtime has no reactor yet (step 5 of the
        design), so there is nothing to poll: returns 0. A `worker_idx`
        outside `[0, worker_count())` raises."""
        self._check_worker("poll_completions", worker_idx)
        _ = timeout_us
        return 0

    def timer_advance(
        mut self, worker_idx: Int, now_ns: Int64,
    ) raises:
        """Runtime trait. A stub until the timer wheel comes (step 6 of the
        design), as on the other conformers. A `worker_idx` outside
        `[0, worker_count())` raises."""
        self._check_worker("timer_advance", worker_idx)
        _ = now_ns

    def timer_now_ns(self, worker_idx: Int) -> Int64:
        """Runtime trait. A stub until the timer wheel comes (step 6 of the
        design): returns 0, as on the other conformers."""
        _ = worker_idx
        return Int64(0)

    def signal_shutdown_all(mut self):
        """Runtime trait: shut the runtime down (module header). Waits for
        every worker to finish its current step. A second call does
        nothing."""
        _stop(
            self._shared,
            self._idle,
            self._global,
            self._cores,
            self._thread_ids,
            self._started,
            self._stopped,
        )
