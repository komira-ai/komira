# =============================================================================
# test_work_stealing_blocking_pool.mojo — the blocking pool of the
# work-stealing runtime: a fixed pool with a bounded queue
# =============================================================================
# Step 7 of docs/design/work_stealing_runtime.md, "Order of work". A task (or
# the test's own thread) hands a job to the runtime's blocking pool with
# `BlockingPool.spawn_blocking` and polls the `BlockingCall` it gets back for
# the job's result. What a task's step and a job's run do is set by their
# kinds.
#
# No test reads a clock or sleeps. A test forces its schedule with words on
# a shared board that the steps and the jobs raise and wait on, and with the
# counters of the metrics snapshot, read again after a `cpu_pause` until they
# hold the value. A job that waits on a board word holds its pool thread; a
# step that waits on one holds its worker. A wake that is lost shows as a
# hang that the build's time limit stops.
# =============================================================================

from std.memory import (
    ArcPointer,
    OwnedPointer,
)
from std.memory.alloc import unsafe_alloc
from std.testing import (
    assert_equal,
    assert_not_equal,
    assert_true,
)

from atomic_alias import (
    AtomicI32,
    AtomicI64,
)
from containers.slab import Slab

from async_rt.reactor.reactor import OP_ID_ALLOC_BASE
from async_rt.runtime.named_thread import (
    NamedThread,
    ThreadBody,
    _thread_self,
)
from async_rt.runtime.wake_primitives import (
    cpu_pause,
    wait_on_address,
    wake_all_by_address,
)
from async_rt.work_stealing.blocking_pool import (
    BLOCKING_DONE,
    BLOCKING_PENDING,
    BLOCKING_YIELD,
    BlockingCall,
    BlockingJob,
    BlockingPool,
)
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingJoinHandle,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import (
    COOP_BUDGET,
    StepIo,
)
from async_rt.work_stealing.task_cell import (
    OUTCOME_CANCELLED,
    OUTCOME_DONE,
    StealableTask,
    TaskStep,
)


# -----------------------------------------------------------------------------
# The board: words the test, the steps and the jobs raise and wait on, and
# values they record (counts, thread ids, op ids, poll kinds).
# -----------------------------------------------------------------------------


comptime _WORDS: Int = 16
comptime _VALUES: Int = 32


def _new_word() -> OwnedPointer[AtomicI32]:
    var raw = unsafe_alloc[AtomicI32](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI32 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it. The cell is zeroed through its Int32 storage, as
    # AtomicI32 is not movable.
    raw.unsafe_bitcast[Scalar[DType.int32]]().unsafe_write(Scalar[DType.int32](0))
    return OwnedPointer[AtomicI32](unsafe_from_raw_pointer=raw)


def _new_value() -> OwnedPointer[AtomicI64]:
    var raw = unsafe_alloc[AtomicI64](1)
    # SAFETY: as `_new_word`: a fresh allocation of one AtomicI64 that this
    # function alone holds, handed to the OwnedPointer, zeroed through its
    # Int64 storage.
    raw.unsafe_bitcast[Scalar[DType.int64]]().unsafe_write(Scalar[DType.int64](0))
    return OwnedPointer[AtomicI64](unsafe_from_raw_pointer=raw)


struct _Board(Movable, Deinitable):
    var words: Slab[OwnedPointer[AtomicI32]]
    var values: Slab[OwnedPointer[AtomicI64]]

    def __init__(out self):
        self.words = Slab[OwnedPointer[AtomicI32]].with_capacity(_WORDS)
        for _ in range(_WORDS):
            self.words.append(_new_word())
        self.values = Slab[OwnedPointer[AtomicI64]].with_capacity(_VALUES)
        for _ in range(_VALUES):
            self.values.append(_new_value())


def _raise(mut board: ArcPointer[_Board], w: Int):
    """Add one to word `w` and wake every thread waiting on it."""
    _ = board[].words[w][].fetch_add(Int32(1))
    _ = wake_all_by_address(board[].words[w][])


def _wait_until(mut board: ArcPointer[_Board], w: Int, value: Int32):
    """Wait until word `w` holds at least `value`, parked on the word."""
    while True:
        var cur = board[].words[w][].load()
        if cur >= value:
            return
        _ = wait_on_address(board[].words[w][], expected=cur)


def _record(mut board: ArcPointer[_Board], v: Int, value: Int64):
    board[].values[v][].store(value)


def _bump(mut board: ArcPointer[_Board], v: Int):
    _ = board[].values[v][].fetch_add(Int64(1))


def _value(board: ArcPointer[_Board], v: Int) -> Int64:
    return board[].values[v][].load()


def _thread_id() -> Int64:
    """The calling thread's identity (`named_thread._thread_self`)."""
    return Int64(_thread_self())


# -----------------------------------------------------------------------------
# The job.
# -----------------------------------------------------------------------------


comptime _JOB_RUN = 0  # record its thread, count its run, give its value
comptime _JOB_HOLD = 1  # record its thread, raise `start`, wait until
# `release` holds 1, then count its run and give its value

# What a job records, at its base on the board.
comptime _J_RAN = 0  # runs that reached their end
comptime _J_THREAD = 1  # the thread the job ran on


struct _Job(BlockingJob):
    comptime Output = Int

    var kind: Int
    var board: ArcPointer[_Board]
    var start: Int
    var release: Int
    var base: Int
    var value: Int

    def __init__(
        out self,
        kind: Int,
        board: ArcPointer[_Board],
        *,
        base: Int,
        value: Int,
        start: Int = 0,
        release: Int = 0,
    ):
        self.kind = kind
        self.board = ArcPointer[_Board](copy=board)
        self.start = start
        self.release = release
        self.base = base
        self.value = value

    def run(mut self) -> Int:
        _record(self.board, self.base + _J_THREAD, _thread_id())
        if self.kind == _JOB_HOLD:
            _raise(self.board, self.start)
            _wait_until(self.board, self.release, Int32(1))
        _bump(self.board, self.base + _J_RAN)
        return self.value


# -----------------------------------------------------------------------------
# The task body.
# -----------------------------------------------------------------------------


comptime _WAIT = 0  # first step: hand `job` to the pool, poll once, raise
# `signal`; park while the result is not there. Each later step polls, and
# finishes with the result.
comptime _WAIT_HOLD = 1  # as _WAIT, but after `signal` the first step waits
# until `hold` holds 1 and polls a second time before it parks

# What a step records, at the task's base on the board.
comptime _T_STEPS = 0  # steps run
comptime _T_FIRST_THREAD = 1  # the thread of the first step
comptime _T_LAST_THREAD = 2  # the thread of the last step
comptime _T_OP_ID = 3  # the op id of the call's completion entry
comptime _T_FIRST_POLL = 4  # what the first poll reported (BLOCKING_*), + 1
comptime _T_SECOND_POLL = 5  # what the second poll of _WAIT_HOLD reported, + 1


struct _Task(StealableTask):
    comptime Output = Int

    var kind: Int
    var board: ArcPointer[_Board]
    var pool: BlockingPool[_Job]
    var job: Optional[_Job]
    var call: Optional[BlockingCall[_Job]]
    var base: Int
    var signal: Int
    var hold: Int

    def __init__(
        out self,
        kind: Int,
        board: ArcPointer[_Board],
        pool: BlockingPool[_Job],
        var job: _Job,
        *,
        base: Int,
        signal: Int,
        hold: Int = 0,
    ):
        self.kind = kind
        self.board = ArcPointer[_Board](copy=board)
        self.pool = pool.clone()
        self.job = Optional[_Job](job^)
        self.call = Optional[BlockingCall[_Job]]()
        self.base = base
        self.signal = signal
        self.hold = hold

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        _bump(self.board, self.base + _T_STEPS)
        if _value(self.board, self.base + _T_STEPS) == Int64(1):
            _record(self.board, self.base + _T_FIRST_THREAD, _thread_id())
        _record(self.board, self.base + _T_LAST_THREAD, _thread_id())
        if not self.call:
            try:
                self.call = Optional[BlockingCall[_Job]](
                    self.pool.spawn_blocking(io, self.job.take())
                )
            except e:
                return TaskStep[Int].error(String(e))
            _record(
                self.board, self.base + _T_OP_ID, self.call.value().op_id()
            )
            var first = self.call.value().poll(io)
            _record(
                self.board, self.base + _T_FIRST_POLL, Int64(first.kind()) + 1
            )
            _raise(self.board, self.signal)
            if first.kind() == BLOCKING_DONE:
                return TaskStep[Int].done(first.take_value())
            if self.kind == _WAIT_HOLD:
                _wait_until(self.board, self.hold, Int32(1))
                var second = self.call.value().poll(io)
                _record(
                    self.board,
                    self.base + _T_SECOND_POLL,
                    Int64(second.kind()) + 1,
                )
                if second.kind() == BLOCKING_DONE:
                    # A result before its own job ran: the test fails on
                    # the recorded kind; this value is never read.
                    return TaskStep[Int].done(-1)
            return TaskStep[Int].parked()
        var got = self.call.value().poll(io)
        if got.kind() == BLOCKING_DONE:
            return TaskStep[Int].done(got.take_value())
        if got.kind() == BLOCKING_YIELD:
            return TaskStep[Int].yielded()
        return TaskStep[Int].parked()


# -----------------------------------------------------------------------------
# Helpers.
# -----------------------------------------------------------------------------


def _runtime(
    *,
    workers: Int,
    blocking_threads: Int,
    blocking_queue: Int,
    max_registrations: Int = 8,
) raises -> WorkStealingRuntime[_Task, _Job]:
    return WorkStealingRuntime[_Task, _Job](
        WorkStealingConfig(
            blocking_queue=blocking_queue,
            blocking_threads=blocking_threads,
            max_registrations=max_registrations,
            max_tasks=8,
            worker_threads=Optional[Int](workers),
        )
    )


def _await_result(mut call: BlockingCall[_Job]) raises -> Int:
    """Poll `call` from the test's thread until its result is there."""
    while True:
        var io = StepIo()
        var got = call.poll(io)
        if got.kind() == BLOCKING_DONE:
            return got.take_value()
        assert_equal(got.kind(), BLOCKING_PENDING)
        cpu_pause()


def _await_busy(rt: WorkStealingRuntime[_Task, _Job], count: Int):
    while rt.metrics().blocking_busy != count:
        cpu_pause()


def _await_depth(rt: WorkStealingRuntime[_Task, _Job], count: Int):
    while rt.metrics().blocking_queue_depth != count:
        cpu_pause()


def _await_registrations(rt: WorkStealingRuntime[_Task, _Job], count: Int):
    while rt.metrics().registrations != count:
        cpu_pause()


def _entry_index(op_id: Int64) -> Int64:
    """The entry index an op id names (its low 24 bits above the base)."""
    return (op_id - OP_ID_ALLOC_BASE) & Int64(0xFF_FFFF)


def _join(var handle: WorkStealingJoinHandle[_Task]) raises -> Int:
    var outcome = handle^.join()
    assert_equal(outcome.kind(), OUTCOME_DONE)
    return outcome.take_value()


# -----------------------------------------------------------------------------
# The design's tests.
# -----------------------------------------------------------------------------


def test_blocking_queue_full_raises_and_threads_stay_fixed() raises:
    """Both pool threads are held and the queue's three places are taken:
    the next `spawn_blocking` raises `BlockingQueueFullError`'s full message
    at once, counts one refusal, takes no completion entry and queues
    nothing, and its job never runs. Once the threads are let go, every
    queued job runs, and only on the two pool threads."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=1, blocking_threads=2, blocking_queue=3)
    var pool = rt.blocking_pool()
    var io = StepIo()

    var held_a = pool.spawn_blocking(
        io, _Job(_JOB_HOLD, board, base=0, value=10, start=0, release=1)
    )
    var held_b = pool.spawn_blocking(
        io, _Job(_JOB_HOLD, board, base=2, value=11, start=0, release=1)
    )
    _wait_until(board, 0, Int32(2))  # both pool threads hold a job
    _await_busy(rt, 2)
    var queued_a = pool.spawn_blocking(io, _Job(_JOB_RUN, board, base=4, value=12))
    var queued_b = pool.spawn_blocking(io, _Job(_JOB_RUN, board, base=6, value=13))
    var queued_c = pool.spawn_blocking(io, _Job(_JOB_RUN, board, base=8, value=14))
    assert_equal(rt.metrics().blocking_queue_depth, 3)
    assert_equal(rt.metrics().registrations, 5)

    var message = String()
    try:
        _ = pool.spawn_blocking(io, _Job(_JOB_RUN, board, base=10, value=15))
    except e:
        message = String(e)
    assert_equal(
        message, "work-stealing runtime: blocking queue full (blocking_queue=3)"
    )
    var after = rt.metrics()
    assert_equal(after.blocking_refused, 1)
    assert_equal(after.blocking_queue_depth, 3)
    assert_equal(after.blocking_busy, 2)
    assert_equal(after.registrations, 5)

    _raise(board, 1)
    assert_equal(_await_result(held_a), 10)
    assert_equal(_await_result(held_b), 11)
    assert_equal(_await_result(queued_a), 12)
    assert_equal(_await_result(queued_b), 13)
    assert_equal(_await_result(queued_c), 14)
    _await_busy(rt, 0)
    assert_equal(rt.metrics().blocking_queue_depth, 0)
    assert_equal(_value(board, 10 + _J_RAN), Int64(0))  # the refused job

    # The two held jobs ran at once, so on two threads; every job ran on one
    # of those two.
    var first = _value(board, 0 + _J_THREAD)
    var second = _value(board, 2 + _J_THREAD)
    assert_not_equal(first, second)
    for base in range(4, 10, 2):
        var thread = _value(board, base + _J_THREAD)
        assert_true(thread == first or thread == second)

    _ = held_a^
    _ = held_b^
    _ = queued_a^
    _ = queued_b^
    _ = queued_c^
    _await_registrations(rt, 0)
    _ = rt^


def test_blocking_result_wakes_its_task() raises:
    """A task hands a job to the pool, finds no result in its first poll
    (the job is held), and parks. The job's result, written on a pool
    thread, wakes the task; its second step reads the result. The entry is
    freed with the task."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=2, blocking_threads=1, blocking_queue=2)
    var pool = rt.blocking_pool()

    var task = rt.spawn(
        _Task(
            _WAIT,
            board,
            pool,
            _Job(_JOB_HOLD, board, base=8, value=42, start=0, release=1),
            base=0,
            signal=2,
        )
    )
    _wait_until(board, 0, Int32(1))  # the job runs, held
    _wait_until(board, 2, Int32(1))  # the task polled once
    assert_equal(_value(board, _T_FIRST_POLL), Int64(BLOCKING_PENDING) + 1)
    _raise(board, 1)

    assert_equal(_join(task^), 42)
    assert_equal(_value(board, _T_STEPS), Int64(2))
    var job_thread = _value(board, 8 + _J_THREAD)
    assert_not_equal(job_thread, _value(board, _T_FIRST_THREAD))
    assert_not_equal(job_thread, _value(board, _T_LAST_THREAD))
    _await_registrations(rt, 0)
    _ = pool^
    _ = rt^


def test_blocking_job_of_cancelled_task_does_not_run() raises:
    """The one pool thread is held. A task queues a job and parks; the task
    is cancelled and ends CANCELLED. When the thread is let go, it drops the
    cancelled task's job without running it, and runs the job queued behind
    it."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=2, blocking_threads=1, blocking_queue=4)
    var pool = rt.blocking_pool()
    var io = StepIo()

    var held = pool.spawn_blocking(
        io, _Job(_JOB_HOLD, board, base=8, value=1, start=0, release=1)
    )
    _wait_until(board, 0, Int32(1))
    var task = rt.spawn(
        _Task(
            _WAIT,
            board,
            pool,
            _Job(_JOB_RUN, board, base=10, value=7),
            base=0,
            signal=2,
        )
    )
    _wait_until(board, 2, Int32(1))
    _await_depth(rt, 1)
    assert_equal(_value(board, _T_FIRST_POLL), Int64(BLOCKING_PENDING) + 1)

    task.cancel()
    var outcome = task^.join()
    assert_equal(outcome.kind(), OUTCOME_CANCELLED)
    var behind = pool.spawn_blocking(io, _Job(_JOB_RUN, board, base=12, value=9))
    _raise(board, 1)

    assert_equal(_await_result(held), 1)
    assert_equal(_await_result(behind), 9)
    assert_equal(_value(board, 10 + _J_RAN), Int64(0))
    assert_equal(_value(board, 12 + _J_RAN), Int64(1))
    _await_depth(rt, 0)
    _ = held^
    _ = behind^
    _await_registrations(rt, 0)
    _ = pool^
    _ = rt^


def test_late_blocking_result_does_not_reach_a_reused_entry() raises:
    """Task A's job runs, held, and A is cancelled; A's completion entry is
    freed with A, and task B takes the same entry, of the next generation,
    for a job of its own that is held too. A's job then ends: its result is
    dropped, and B's entry stays as it was: B's poll after that finds no
    result and B is not woken. B's own result then wakes it, once."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(
        workers=2, blocking_threads=2, blocking_queue=4, max_registrations=4
    )
    var pool = rt.blocking_pool()

    var first = rt.spawn(
        _Task(
            _WAIT,
            board,
            pool,
            _Job(_JOB_HOLD, board, base=16, value=100, start=0, release=1),
            base=0,
            signal=2,
        )
    )
    _wait_until(board, 0, Int32(1))  # A's job runs, held
    _wait_until(board, 2, Int32(1))
    first.cancel()
    var outcome = first^.join()
    assert_equal(outcome.kind(), OUTCOME_CANCELLED)
    _await_registrations(rt, 0)  # A's entry is free

    var second = rt.spawn(
        _Task(
            _WAIT_HOLD,
            board,
            pool,
            _Job(_JOB_HOLD, board, base=18, value=200, start=3, release=4),
            base=8,
            signal=5,
            hold=6,
        )
    )
    _wait_until(board, 3, Int32(1))  # B's job runs, held, on the other thread
    _wait_until(board, 5, Int32(1))  # B polled once and waits in its step
    var a_op = _value(board, _T_OP_ID)
    var b_op = _value(board, 8 + _T_OP_ID)
    assert_equal(_entry_index(a_op), _entry_index(b_op))
    assert_not_equal(a_op, b_op)
    assert_equal(_value(board, 8 + _T_FIRST_POLL), Int64(BLOCKING_PENDING) + 1)

    _raise(board, 1)  # A's job ends; its result has no entry to go to
    _await_busy(rt, 1)
    assert_equal(_value(board, 16 + _J_RAN), Int64(1))
    _raise(board, 6)  # B polls again
    while _value(board, 8 + _T_SECOND_POLL) == Int64(0):
        cpu_pause()
    assert_equal(
        _value(board, 8 + _T_SECOND_POLL), Int64(BLOCKING_PENDING) + 1
    )

    _raise(board, 4)  # B's own job ends
    assert_equal(_join(second^), 200)
    assert_equal(_value(board, 8 + _T_STEPS), Int64(2))
    _await_registrations(rt, 0)
    _ = pool^
    _ = rt^


struct _ReleaseOnStop(ThreadBody):
    """A thread that waits until the pool has been told to stop, then raises
    word `release` of the board: it lets a held job end only once the pool
    stops, while the test's own thread waits in `signal_shutdown_all`."""

    var pool: BlockingPool[_Job]
    var board: ArcPointer[_Board]
    var release: Int

    def __init__(
        out self, pool: BlockingPool[_Job], board: ArcPointer[_Board], release: Int
    ):
        self.pool = pool.clone()
        self.board = ArcPointer[_Board](copy=board)
        self.release = release

    def run(mut self) raises:
        while self.pool._state[].stopping[].load() == Int32(0):
            cpu_pause()
        _raise(self.board, self.release)


def test_shutdown_ends_the_running_job_and_drops_the_queued_one() raises:
    """The one pool thread runs a held job, and a task's job waits in the
    queue behind it. The runtime shuts down; the held job is let go only
    once the pool has been told to stop. The running job ends and its result
    is written; the queued job is dropped without running; its task, parked
    on it, joins CANCELLED; and the queue is empty."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=2, blocking_threads=1, blocking_queue=4)
    var pool = rt.blocking_pool()
    var io = StepIo()

    var held = pool.spawn_blocking(
        io, _Job(_JOB_HOLD, board, base=8, value=1, start=0, release=1)
    )
    _wait_until(board, 0, Int32(1))
    var task = rt.spawn(
        _Task(
            _WAIT,
            board,
            pool,
            _Job(_JOB_RUN, board, base=10, value=7),
            base=0,
            signal=2,
        )
    )
    _wait_until(board, 2, Int32(1))
    _await_depth(rt, 1)
    var releaser = NamedThread[_ReleaseOnStop](
        "ws-test-release", _ReleaseOnStop(pool, board, release=1)
    )

    rt.signal_shutdown_all()
    _ = releaser.join()
    assert_equal(_value(board, 8 + _J_RAN), Int64(1))  # the running job ended
    assert_equal(_await_result(held), 1)
    assert_equal(_value(board, 10 + _J_RAN), Int64(0))  # the queued job
    assert_equal(rt.metrics().blocking_queue_depth, 0)
    assert_equal(rt.metrics().blocking_busy, 0)
    var outcome = task^.join()
    assert_equal(outcome.kind(), OUTCOME_CANCELLED)
    _ = held^
    _ = pool^
    _ = rt^


# -----------------------------------------------------------------------------
# Boundaries.
# -----------------------------------------------------------------------------


def test_blocking_pool_sizes_below_one_are_refused() raises:
    """A `blocking_threads` or a `blocking_queue` below 1 makes the runtime
    refuse to start, naming the size."""
    var threads_message = String()
    try:
        _ = _runtime(workers=1, blocking_threads=0, blocking_queue=1)
    except e:
        threads_message = String(e)
    assert_equal(
        threads_message,
        "work-stealing runtime: blocking_threads must be at least 1"
        " (blocking_threads=0)",
    )
    var queue_message = String()
    try:
        _ = _runtime(workers=1, blocking_threads=1, blocking_queue=0)
    except e:
        queue_message = String(e)
    assert_equal(
        queue_message,
        "work-stealing runtime: blocking_queue must be at least 1"
        " (blocking_queue=0)",
    )


def test_spawn_blocking_with_registration_table_full_raises() raises:
    """With every registration entry in use, `spawn_blocking` raises
    `RegistrationLimitError`'s message and queues nothing; once the entry is
    free, the next call takes it."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(
        workers=1, blocking_threads=1, blocking_queue=2, max_registrations=1
    )
    var pool = rt.blocking_pool()
    var io = StepIo()

    var only = pool.spawn_blocking(io, _Job(_JOB_RUN, board, base=0, value=3))
    assert_equal(_await_result(only), 3)
    var message = String()
    try:
        _ = pool.spawn_blocking(io, _Job(_JOB_RUN, board, base=2, value=4))
    except e:
        message = String(e)
    assert_equal(
        message,
        "work-stealing runtime: registration limit reached"
        " (max_registrations=1)",
    )
    var after = rt.metrics()
    assert_equal(after.registration_refused, 1)
    assert_equal(after.blocking_queue_depth, 0)
    assert_equal(after.blocking_refused, 0)

    _ = only^
    var again = pool.spawn_blocking(io, _Job(_JOB_RUN, board, base=4, value=5))
    assert_equal(_await_result(again), 5)
    assert_equal(_value(board, 2 + _J_RAN), Int64(0))
    _ = again^
    _ = pool^
    _ = rt^


def test_blocking_poll_with_spent_budget_yields() raises:
    """A poll made with the step's budget spent reports yield and does not
    take the result; with a fresh budget the result is there, and taking it
    spends one unit."""
    var board = ArcPointer[_Board](_Board())
    var rt = _runtime(workers=1, blocking_threads=1, blocking_queue=1)
    var pool = rt.blocking_pool()
    var io = StepIo()

    var call = pool.spawn_blocking(io, _Job(_JOB_RUN, board, base=0, value=6))
    while _value(board, _J_RAN) == Int64(0):
        cpu_pause()
    _await_busy(rt, 0)
    var spent = StepIo()
    for _ in range(COOP_BUDGET):
        spent._spend()
    var yielded = call.poll(spent)
    assert_equal(yielded.kind(), BLOCKING_YIELD)
    var fresh = StepIo()
    var got = call.poll(fresh)
    assert_equal(got.kind(), BLOCKING_DONE)
    assert_equal(got.take_value(), 6)
    assert_equal(fresh.budget(), COOP_BUDGET - 1)
    _ = call^
    _ = pool^
    _ = rt^


def main() raises:
    test_blocking_queue_full_raises_and_threads_stay_fixed()
    test_blocking_result_wakes_its_task()
    test_blocking_job_of_cancelled_task_does_not_run()
    test_late_blocking_result_does_not_reach_a_reused_entry()
    test_shutdown_ends_the_running_job_and_drops_the_queued_one()
    test_blocking_pool_sizes_below_one_are_refused()
    test_spawn_blocking_with_registration_table_full_raises()
    test_blocking_poll_with_spent_budget_yields()
