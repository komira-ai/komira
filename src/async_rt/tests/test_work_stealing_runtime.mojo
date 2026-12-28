# =============================================================================
# test_work_stealing_runtime.mojo — WorkStealingRuntime: workers, spawn, join,
# the idle protocol, the metrics snapshot and the Runtime conformance
# =============================================================================
# Step 4 of docs/design/work_stealing_runtime.md, "Order of work". Every task
# is a `_Probe`; what its steps do is set by its kind. There is no I/O yet:
# a step yields, finishes, fails, parks for good, or blocks its thread on a
# word the test controls. A blocked step is how a test holds a worker off its
# CPU, as the design's "Tests that fail first" says: it is what the OS does
# to the thread when it gives the core to another process.
#
# No test reads a clock or sleeps. A test waits for an explicit event: a word
# a step raises, a join, or a counter of the metrics snapshot, read again
# after a `sched_yield` until it holds the value. A lost wake shows as a hang
# that the build's time limit stops.
# =============================================================================

from std.memory import (
    ArcPointer,
    OwnedPointer,
)
from std.memory.alloc import unsafe_alloc
from std.testing import (
    assert_equal,
    assert_false,
    assert_true,
)

from atomic_alias import AtomicI32
from containers.slab import Slab

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.nested_runtime import thread_drives_runtime
from async_rt.runtime.runtime_trait import (
    MODEL_WORK_STEALING,
    Runtime,
)
from async_rt.runtime.wake_primitives import (
    cpu_pause,
    wait_on_address,
    wake_all_by_address,
)
from async_rt.work_stealing.metrics import (
    READY_WAIT_BUCKETS,
    WorkStealingMetrics,
    ready_wait_bucket,
)
from async_rt.work_stealing.runtime import (
    TaskLimitError,
    WorkStealingConfig,
    WorkStealingJoinHandle,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_CANCELLED,
    OUTCOME_DONE,
    OUTCOME_ERR,
    StealableTask,
    TaskStep,
)
from async_rt.work_stealing.worker import (
    _GLOBAL_INTERVAL_MAX,
    _GLOBAL_INTERVAL_MIN,
    _step_time_average,
    _tuned_global_queue_interval,
)


# -----------------------------------------------------------------------------
# Words the test and the steps share.
# -----------------------------------------------------------------------------


comptime _WORDS: Int = 8


def _new_word() -> OwnedPointer[AtomicI32]:
    var raw = unsafe_alloc[AtomicI32](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI32 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it.
    raw[] = AtomicI32(Int32(0))
    return OwnedPointer[AtomicI32](unsafe_from_raw_pointer=raw)


struct _Board(Movable, Deinitable):
    """The words of one test, and a count of dropped task bodies."""

    var words: List[OwnedPointer[AtomicI32]]
    var dropped: OwnedPointer[AtomicI32]

    def __init__(out self):
        self.words = List[OwnedPointer[AtomicI32]](capacity=_WORDS)
        for _ in range(_WORDS):
            self.words.append(_new_word())
        self.dropped = _new_word()


def _raise(mut board: ArcPointer[_Board], w: Int):
    """Add one to word `w` and wake every thread waiting on it."""
    _ = board[].words[w][].fetch_add(Int32(1))
    _ = wake_all_by_address(board[].words[w][])


def _wait_until(mut board: ArcPointer[_Board], w: Int, value: Int32):
    """Wait until word `w` holds at least `value`, parked on the word between
    reads. No clock: a raise that never comes is a hang the build's time
    limit stops."""
    while True:
        var cur = board[].words[w][].load()
        if cur >= value:
            return
        _ = wait_on_address(board[].words[w][], expected=cur)


def _word(board: ArcPointer[_Board], w: Int) -> Int32:
    return board[].words[w][].load()


# -----------------------------------------------------------------------------
# The task body.
# -----------------------------------------------------------------------------


comptime _DONE: Int = 0  # finish with `a`
comptime _FAIL: Int = 1  # fail with "probe failed"
comptime _YIELD: Int = 2  # yield `left` times, then finish with `a`
comptime _PARK: Int = 3  # park, and nothing wakes it
comptime _GATE: Int = 4  # raise word `w1`, wait until it holds `a`, finish
comptime _HOLD: Int = 5  # raise word `w1`, wait until word `w2` holds `a`
comptime _YIELD_UNTIL: Int = 6  # yield until word `w1` holds `a`; then raise
# word `w2` and finish
comptime _NESTED: Int = 7  # start a BlockingRuntime; fail with its error


struct _Probe(StealableTask):
    """A task whose steps follow its kind (above)."""

    comptime Output = Int

    var kind: Int
    var a: Int
    var w1: Int
    var w2: Int
    var left: Int
    var board: ArcPointer[_Board]

    def __init__(
        out self,
        kind: Int,
        board: ArcPointer[_Board],
        a: Int = 0,
        w1: Int = 0,
        w2: Int = 0,
        left: Int = 0,
    ):
        self.kind = kind
        self.a = a
        self.w1 = w1
        self.w2 = w2
        self.left = left
        self.board = ArcPointer[_Board](copy=board)

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        if self.kind == _FAIL:
            return TaskStep[Int].error(String("probe failed"))
        if self.kind == _YIELD:
            if self.left > 0:
                self.left -= 1
                return TaskStep[Int].yielded()
            return TaskStep[Int].done(self.a)
        if self.kind == _PARK:
            return TaskStep[Int].parked()
        if self.kind == _GATE:
            _raise(self.board, self.w1)
            _wait_until(self.board, self.w1, Int32(self.a))
            return TaskStep[Int].done(self.a)
        if self.kind == _HOLD:
            _raise(self.board, self.w1)
            _wait_until(self.board, self.w2, Int32(self.a))
            return TaskStep[Int].done(self.a)
        if self.kind == _YIELD_UNTIL:
            if _word(self.board, self.w1) < Int32(self.a):
                return TaskStep[Int].yielded()
            _raise(self.board, self.w2)
            return TaskStep[Int].done(self.a)
        if self.kind == _NESTED:
            try:
                var nested = BlockingRuntime[NoopSink].new(
                    NoopSink(_placeholder=UInt8(0))
                )
                _ = nested^
            except e:
                return TaskStep[Int].error(String(e))
            return TaskStep[Int].done(self.a)
        return TaskStep[Int].done(self.a)

    def __deinit__(deinit self):
        _ = self.board[].dropped[].fetch_add(Int32(1))


# -----------------------------------------------------------------------------
# Helpers.
# -----------------------------------------------------------------------------


def _runtime(workers: Int, max_tasks: Int) raises -> WorkStealingRuntime[_Probe]:
    return WorkStealingRuntime[_Probe](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=max_tasks,
            worker_threads=Optional[Int](workers),
        )
    )


def _pop(
    mut handles: Slab[WorkStealingJoinHandle[_Probe]],
) -> WorkStealingJoinHandle[_Probe]:
    """The last handle of `handles`, taken out; the caller loops `len` times."""
    var last = handles.pop()
    return last.take()


def _join_value(var handle: WorkStealingJoinHandle[_Probe]) raises -> Int:
    """Join a task that must finish with a value, and return it."""
    var outcome = handle^.join()
    assert_equal(outcome.kind(), OUTCOME_DONE)
    return outcome.take_value()


def _join_kind(var handle: WorkStealingJoinHandle[_Probe]) -> UInt8:
    var outcome = handle^.join()
    return outcome.kind()


def _sum(m: WorkStealingMetrics, field: Int) -> Int:
    """The sum over the workers of one per-worker counter: 0 steal_count,
    1 steal_operations, 2 steal_rounds, 3 park_count, 4 unpark_count,
    5 steps, 6 local_queue_depth."""
    var total = 0
    for i in range(len(m.workers)):
        ref w = m.workers[i]
        if field == 0:
            total += w.steal_count
        elif field == 1:
            total += w.steal_operations
        elif field == 2:
            total += w.steal_rounds
        elif field == 3:
            total += w.park_count
        elif field == 4:
            total += w.unpark_count
        elif field == 5:
            total += w.steps
        else:
            total += w.local_queue_depth
    return total


def _await_all_parked(rt: WorkStealingRuntime[_Probe]):
    """Wait until every worker is parked: read the snapshot again, after a
    `sched_yield`, until it says so."""
    while rt.metrics().parked_workers != rt.worker_count():
        cpu_pause()


# -----------------------------------------------------------------------------
# A caller generic over the trait.
# -----------------------------------------------------------------------------


@fieldwise_init
struct _Generic[RT: Runtime](Movable, Deinitable):
    """Code generic over `[RT: Runtime]`, as a library is."""

    var _placeholder: UInt8

    @staticmethod
    def model() -> UInt8:
        return Self.RT.RUNTIME_MODEL

    @staticmethod
    def pinned() -> Bool:
        return Self.RT.TASKS_ARE_THREAD_PINNED

    def drive(self, mut rt: Self.RT) raises -> Int:
        """One poll of worker 0 and the worker count, through the trait."""
        return rt.poll_completions(0, Int32(0)) + rt.worker_count()


# -----------------------------------------------------------------------------
# The design's tests.
# -----------------------------------------------------------------------------


def test_work_stealing_runtime_conforms_runtime() raises:
    """`WorkStealingRuntime` conforms to `Runtime`: its model is
    MODEL_WORK_STEALING, its tasks are not thread-pinned, and code generic
    over the trait monomorphizes over it. With nothing registered a
    `poll_completions` that does not wait finds no event; the timer calls
    move and read the runtime's one timer wheel. A worker index outside
    `[0, worker_count())` raises with its full message, as on the other
    conformers."""
    assert_equal(_Generic[WorkStealingRuntime[_Probe]].model(), MODEL_WORK_STEALING)
    assert_false(_Generic[WorkStealingRuntime[_Probe]].pinned())

    var rt = _runtime(3, 16)
    assert_equal(rt.worker_count(), 3)
    var generic = _Generic[WorkStealingRuntime[_Probe]](UInt8(0))
    assert_equal(generic.drive(rt), 3)
    assert_equal(rt.poll_completions(2, Int32(0)), 0)

    var bads: List[Int] = [-1, 3]
    for i in range(len(bads)):
        var bad = bads[i]
        var refused = String()
        try:
            _ = rt.poll_completions(bad, Int32(0))
        except e:
            refused = String(e)
        assert_equal(
            refused,
            "WorkStealingRuntime.poll_completions: worker_idx must be in [0,"
            " 3); got "
            + String(bad),
        )
        refused = String()
        try:
            rt.timer_advance(bad, Int64(5))
        except e:
            refused = String(e)
        assert_equal(
            refused,
            "WorkStealingRuntime.timer_advance: worker_idx must be in [0,"
            " 3); got "
            + String(bad),
        )
    # Every worker shares the one timer wheel. It starts at the monotonic
    # time the runtime started; with no timer nothing else moves it, and it
    # never moves back.
    var start = rt.timer_now_ns(1)
    assert_true(start > Int64(0))
    rt.timer_advance(1, Int64(5))
    assert_equal(rt.timer_now_ns(1), start)
    rt.timer_advance(1, start + Int64(1000))
    assert_equal(rt.timer_now_ns(2), start + Int64(1000))

    # The runtime runs tasks before and after the trait calls.
    var board = ArcPointer[_Board](_Board())
    assert_equal(_join_value(rt.spawn(_Probe(_DONE, board, a=41))), 41)
    rt.signal_shutdown_all()
    rt.signal_shutdown_all()  # a second call does nothing
    rt.timer_advance(0, start + Int64(2000))  # after shutdown it does nothing
    assert_equal(rt.timer_now_ns(0), start + Int64(1000))
    # After shutdown a spawn ends its task cancelled at once; it never runs.
    assert_equal(_join_kind(rt.spawn(_Probe(_DONE, board, a=1))), OUTCOME_CANCELLED)
    assert_equal(rt.metrics().live_tasks, 0)


def test_spawn_past_max_tasks_raises_task_limit_error() raises:
    """With `max_tasks` tasks alive, the next spawn raises `TaskLimitError`
    with the full message, counts the refusal, and queues nothing: the
    global queue's depth does not grow. Once a task completes, a spawn is
    accepted again."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(2, 4)
    try:
        _refuse_past_the_limit(rt, board)
    except e:
        _release(board, 1, 1, 1)
        raise e^


def _refuse_past_the_limit(
    mut rt: WorkStealingRuntime[_Probe], mut board: ArcPointer[_Board]
) raises:
    var handles = Slab[WorkStealingJoinHandle[_Probe]]()
    for _ in range(4):
        # Each raises word 0 when it starts, then waits for word 1.
        handles.append(rt.spawn(_Probe(_HOLD, board, a=1, w1=0, w2=1)))
    # Both workers are held in a step; the other two tasks wait in a queue,
    # and nothing moves until word 1 is raised.
    _wait_until(board, 0, Int32(2))
    var before = rt.metrics()
    assert_equal(before.live_tasks, 4)
    assert_equal(before.spawn_refused, 0)

    var refused = String()
    var limit = -1
    try:
        _ = rt.spawn(_Probe(_DONE, board, a=9))
    except e:
        refused = String(e)
        limit = e.max_tasks
    assert_equal(
        refused, "work-stealing runtime: task limit reached (max_tasks=4)"
    )
    assert_equal(limit, 4)
    var after = rt.metrics()
    assert_equal(after.spawn_refused, 1)
    assert_equal(after.live_tasks, 4)
    assert_equal(after.global_queue_depth, before.global_queue_depth)
    assert_equal(
        _sum(after, 6) + after.global_queue_depth,
        _sum(before, 6) + before.global_queue_depth,
    )
    # The refused body was dropped, and no other.
    assert_equal(board[].dropped[].load(), Int32(1))

    _raise(board, 1)
    for _ in range(len(handles)):
        assert_equal(_join_value(_pop(handles)), 1)
    assert_equal(rt.metrics().live_tasks, 0)
    # The limit counts tasks alive, not tasks ever spawned.
    assert_equal(_join_value(rt.spawn(_Probe(_DONE, board, a=7))), 7)
    assert_equal(rt.metrics().spawn_refused, 1)


def test_stalled_worker_queue_is_drained_by_others() raises:
    """Worker A is held in a step while its ring holds 16 tasks; the other
    worker takes all 16 by stealing half each time (8, 4, 2, 1, 1), and
    every one finishes while A is still held.

    How the 16 come to be in A's ring: two gate tasks hold both workers.
    Then 16 tasks that yield until word 3 is raised, and last a holder H
    that raises word 3 and waits for word 4, go to the global queue. The
    gate of A is opened first. A alone runs: each task it takes yields back
    to its ring, and the global queue is FIFO, so when A comes to H every
    other task is in A's ring. H then holds A, and the second gate opens."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(2, 64)
    try:
        _drain_a_held_worker(rt, board)
    except e:
        # Let every held step finish, so the runtime can shut down and the
        # failure is reported instead of a hang.
        _release(board, 1, 2, 4)
        raise e^


def _release(mut board: ArcPointer[_Board], w1: Int, w2: Int, w3: Int):
    _raise(board, w1)
    _raise(board, w2)
    _raise(board, w3)


def _drain_a_held_worker(
    mut rt: WorkStealingRuntime[_Probe], mut board: ArcPointer[_Board]
) raises:
    # Word 0: the gates' arrivals; 1 and 2: the gates' releases; 3: H holds;
    # 4: H's release; 5: the yielders that finished.
    var gate_a = rt.spawn(_Probe(_HOLD, board, a=1, w1=0, w2=1))
    var gate_b = rt.spawn(_Probe(_HOLD, board, a=1, w1=0, w2=2))
    _wait_until(board, 0, Int32(2))

    comptime K = 16
    var yielders = Slab[WorkStealingJoinHandle[_Probe]]()
    for _ in range(K):
        yielders.append(rt.spawn(_Probe(_YIELD_UNTIL, board, a=1, w1=3, w2=5)))
    var holder = rt.spawn(_Probe(_HOLD, board, a=1, w1=3, w2=4))
    assert_equal(rt.metrics().global_queue_depth, K + 1)

    _raise(board, 1)  # A finishes its gate and runs the rest alone
    _wait_until(board, 3, Int32(1))  # H holds A
    var held = rt.metrics()
    assert_equal(held.global_queue_depth, 0)
    var a = 0 if held.workers[0].local_queue_depth == K else 1
    var b = 1 - a
    assert_equal(held.workers[a].local_queue_depth, K)
    assert_equal(held.workers[b].local_queue_depth, 0)

    _raise(board, 2)  # B finishes its gate; it can only steal from A
    _wait_until(board, 5, Int32(K))  # every yielder finished; H still holds A
    var drained = rt.metrics()
    assert_equal(
        drained.workers[b].steal_count - held.workers[b].steal_count, K
    )
    assert_equal(
        drained.workers[b].steal_operations
        - held.workers[b].steal_operations,
        5,
    )
    assert_equal(drained.workers[a].steal_count, held.workers[a].steal_count)
    assert_equal(drained.workers[a].local_queue_depth, 0)
    assert_equal(_word(board, 4), Int32(0))

    _raise(board, 4)
    assert_equal(_join_value(holder^), 1)
    for _ in range(len(yielders)):
        assert_equal(_join_value(_pop(yielders)), 1)
    _ = _join_value(gate_a^)
    _ = _join_value(gate_b^)


def test_parked_runtime_wake_is_not_lost() raises:
    """Many cycles of a spawn from outside while the workers park: each
    spawn comes while the workers are on their way to their wait words, or
    already on them. Every task runs (a lost wake hangs the join)."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(4, 64)
    for i in range(2000):
        assert_equal(_join_value(rt.spawn(_Probe(_DONE, board, a=i))), i)
    for r in range(200):
        var batch = Slab[WorkStealingJoinHandle[_Probe]]()
        for i in range(8):
            batch.append(
                rt.spawn(_Probe(_YIELD, board, a=r * 8 + i, left=i % 3))
            )
        var expect = r * 8 + 8
        for _ in range(len(batch)):
            expect -= 1
            assert_equal(_join_value(_pop(batch)), expect)
    assert_equal(rt.metrics().live_tasks, 0)


def test_push_during_search_is_not_stranded() raises:
    """A task Y yields, so its worker pushes it to its own ring, while the
    other worker may be searching and miss it; then a holder H holds the
    worker it runs on until Y finishes. Y must run on the other worker: the
    last searcher looks at every ring before it parks. Many cycles, from a
    parked runtime each time, so the push meets a search in some of them;
    a stranded Y hangs the join of H."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(2, 8)
    for cycle in range(300):
        _await_all_parked(rt)
        # Y raises word 5 when it finishes; H raises word 3 and waits for
        # word 5 to reach this cycle's count.
        var y = rt.spawn(_Probe(_YIELD_UNTIL, board, a=cycle + 1, w1=3, w2=5))
        var h = rt.spawn(_Probe(_HOLD, board, a=cycle + 1, w1=3, w2=5))
        assert_equal(_join_value(h^), cycle + 1)
        assert_equal(_join_value(y^), cycle + 1)
    _ = rt^


def test_one_spawn_wakes_one_worker() raises:
    """With every worker parked, one spawn raises the sum of `unpark_count`
    by exactly 1: the spawn wakes one worker, and that worker, finding no
    other work when it takes the task, wakes nobody else."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(4, 8)
    for i in range(50):
        _await_all_parked(rt)
        var before = _sum(rt.metrics(), 4)
        assert_equal(_join_value(rt.spawn(_Probe(_DONE, board, a=i))), i)
        _await_all_parked(rt)
        assert_equal(_sum(rt.metrics(), 4), before + 1)
    _ = rt^


def test_searching_workers_never_exceed_half() raises:
    """The most workers that searched at once, recorded at each transition
    to searching, is never above half the workers. Each cycle holds all four
    workers at a gate, then lets them go together, so all four look for
    work at the same moment."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(4, 8)
    for cycle in range(200):
        var gates = Slab[WorkStealingJoinHandle[_Probe]]()
        for _ in range(4):
            gates.append(rt.spawn(_Probe(_GATE, board, a=4 * (cycle + 1), w1=0)))
        for _ in range(len(gates)):
            _ = _join_value(_pop(gates))
    var peak = rt.metrics().searching_peak
    assert_true(peak >= 1, msg="a worker searched")
    assert_true(peak <= 2, msg="searching peak " + String(peak))
    _ = rt^


def test_worker_parks_after_one_failed_steal() raises:
    """With no work, each park follows exactly one empty pass of the steal
    step: on every worker, whenever the runtime is parked, `steal_rounds`
    (counted inside the steal step, once per pass that found nothing)
    equals `park_count` (counted inside the park). A worker that went
    through the steal step again before it parked, a spin, counts more
    rounds than parks."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(4, 64)
    for r in range(50):
        _await_all_parked(rt)
        var m = rt.metrics()
        for i in range(len(m.workers)):
            assert_equal(m.workers[i].steal_rounds, m.workers[i].park_count)
            assert_true(m.workers[i].park_count >= 1)
        var batch = Slab[WorkStealingJoinHandle[_Probe]]()
        for i in range(r % 9):
            batch.append(rt.spawn(_Probe(_YIELD, board, a=i, left=1)))
        for _ in range(len(batch)):
            _ = _join_value(_pop(batch))
    _ = rt^


def test_a_task_that_starts_a_blocking_runtime_gets_nested_runtime_error() raises:
    """A worker thread is marked as one that drives a runtime: a task that
    builds a `BlockingRuntime` on it fails with `NestedRuntimeError` and its
    full message, on every worker. The thread that spawns and joins is not
    marked."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(3, 16)
    var handles = Slab[WorkStealingJoinHandle[_Probe]]()
    for _ in range(12):
        handles.append(rt.spawn(_Probe(_NESTED, board)))
    for _ in range(len(handles)):
        var outcome = _pop(handles)^.join()
        assert_equal(outcome.kind(), OUTCOME_ERR)
        assert_equal(
            outcome.message(),
            "NestedRuntimeError: BlockingRuntime: cannot start a runtime on"
            " a thread that drives one",
        )
    assert_false(thread_drives_runtime())
    _ = rt^


# -----------------------------------------------------------------------------
# Join, shutdown, config, and the metrics.
# -----------------------------------------------------------------------------


def test_join_gives_each_outcome() raises:
    """A join gives DONE with the value, ERR with the step's message, DONE
    after the yields of a task that yielded, and CANCELLED for a task that
    parked with nothing to wake it once the runtime shuts down. Every step
    is counted, and each step's ready wait lands in one bucket."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(2, 8)
    assert_equal(_join_value(rt.spawn(_Probe(_DONE, board, a=5))), 5)
    var fails = rt.spawn(_Probe(_FAIL, board))
    var failed = fails^.join()
    assert_equal(failed.kind(), OUTCOME_ERR)
    assert_equal(failed.message(), "probe failed")
    var yielder = rt.spawn(_Probe(_YIELD, board, a=6, left=3))
    assert_equal(_join_value(yielder^), 6)
    var parked = rt.spawn(_Probe(_PARK, board))
    # Once every worker is parked, the parked task has run its step (a
    # spawn wakes a worker, and no worker parks with a task in a queue), and
    # no counter moves.
    _await_all_parked(rt)
    assert_false(parked.is_finished())

    var m = rt.metrics()
    var steps = _sum(m, 5)
    assert_equal(steps, 1 + 1 + 4 + 1)
    var waits = 0
    for i in range(len(m.workers)):
        assert_equal(len(m.workers[i].ready_wait_ns), READY_WAIT_BUCKETS)
        for b in range(READY_WAIT_BUCKETS):
            waits += m.workers[i].ready_wait_ns[b]
    assert_equal(waits, steps)
    assert_equal(m.live_tasks, 1)

    rt.signal_shutdown_all()
    assert_equal(_join_kind(parked^), OUTCOME_CANCELLED)


def test_shutdown_cancels_queued_tasks() raises:
    """Tasks that yield for ever are always in a queue between their steps.
    Shutdown stops the workers, ends every queued task CANCELLED without
    another step, and drops each body once; `live_tasks` goes to 0. A task
    whose handle was dropped without a join is detached, and ends either
    way."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(2, 64)
    var handles = Slab[WorkStealingJoinHandle[_Probe]]()
    for _ in range(40):
        # Word 7 is never raised: each yields until shutdown.
        handles.append(rt.spawn(_Probe(_YIELD_UNTIL, board, a=1, w1=7, w2=6)))
    _ = rt.spawn(_Probe(_DONE, board, a=3))  # detached
    rt.signal_shutdown_all()
    assert_equal(rt.metrics().live_tasks, 0)
    assert_equal(rt.metrics().global_queue_depth, 0)
    for _ in range(len(handles)):
        assert_equal(_join_kind(_pop(handles)), OUTCOME_CANCELLED)
    assert_equal(_word(board, 6), Int32(0))
    assert_equal(board[].dropped[].load(), Int32(41))


def test_config_refuses_bad_values() raises:
    """`max_tasks` below 1 and `worker_threads` below 1 are refused by name;
    with no `worker_threads` the count comes from `host_probe` and is at
    least 1."""
    var refused = String()
    try:
        _ = _runtime(2, 0)
    except e:
        refused = String(e)
    assert_equal(
        refused, "work-stealing runtime: max_tasks must be at least 1 (max_tasks=0)"
    )
    refused = String()
    try:
        _ = _runtime(0, 4)
    except e:
        refused = String(e)
    assert_equal(
        refused,
        "host_probe: worker_threads must be at least 1 (worker_threads=0)",
    )
    var rt = WorkStealingRuntime[_Probe](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=1,
            max_tasks=4,
        )
    )
    assert_true(rt.worker_count() >= 1)
    var board = ArcPointer[_Board](_Board())
    assert_equal(_join_value(rt.spawn(_Probe(_DONE, board, a=2))), 2)
    _ = rt^  # dropped only after the join: a dropped runtime shuts down


def test_global_queue_interval_tunes_to_step_time() raises:
    """The global queue interval is 200 µs over the moving average of step
    time, kept between 2 and 127; the average moves a tenth of the way to
    each step's time."""
    assert_equal(_tuned_global_queue_interval(0.0), _GLOBAL_INTERVAL_MAX)
    assert_equal(_tuned_global_queue_interval(1.0), _GLOBAL_INTERVAL_MAX)
    assert_equal(_tuned_global_queue_interval(2_000.0), 100)
    assert_equal(_tuned_global_queue_interval(50_000.0), 4)
    assert_equal(_tuned_global_queue_interval(100_000.0), _GLOBAL_INTERVAL_MIN)
    assert_equal(_tuned_global_queue_interval(1e9), _GLOBAL_INTERVAL_MIN)
    assert_equal(_step_time_average(100.0, 200.0), 110.0)
    assert_equal(_step_time_average(100.0, 100.0), 100.0)


def test_ready_wait_bucket_is_the_power_of_two() raises:
    """A wait of `ns` lands in bucket `floor(log2(ns))`, 0 for 0 and 1, and
    the last bucket takes every wait past it."""
    assert_equal(ready_wait_bucket(UInt64(0)), 0)
    assert_equal(ready_wait_bucket(UInt64(1)), 0)
    assert_equal(ready_wait_bucket(UInt64(2)), 1)
    assert_equal(ready_wait_bucket(UInt64(3)), 1)
    assert_equal(ready_wait_bucket(UInt64(1024)), 10)
    assert_equal(ready_wait_bucket(UInt64(2047)), 10)
    assert_equal(
        ready_wait_bucket(UInt64(1) << UInt64(READY_WAIT_BUCKETS - 1)),
        READY_WAIT_BUCKETS - 1,
    )
    assert_equal(ready_wait_bucket(UInt64.MAX), READY_WAIT_BUCKETS - 1)


def main() raises:
    test_work_stealing_runtime_conforms_runtime()
    test_spawn_past_max_tasks_raises_task_limit_error()
    test_stalled_worker_queue_is_drained_by_others()
    test_parked_runtime_wake_is_not_lost()
    test_push_during_search_is_not_stranded()
    test_one_spawn_wakes_one_worker()
    test_searching_workers_never_exceed_half()
    test_worker_parks_after_one_failed_steal()
    test_a_task_that_starts_a_blocking_runtime_gets_nested_runtime_error()
    test_join_gives_each_outcome()
    test_shutdown_cancels_queued_tasks()
    test_config_refuses_bad_values()
    test_global_queue_interval_tunes_to_step_time()
    test_ready_wait_bucket_is_the_power_of_two()
    print("PASS async_rt.work_stealing runtime")
