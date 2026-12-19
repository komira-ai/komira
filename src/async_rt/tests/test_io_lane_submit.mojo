# =============================================================================
# test_io_lane_submit.mojo
# =============================================================================
#
# `submit_blocking` (runtime/io_lane.mojo): blocking work handed to the fixed
# I/O lane, with its result handed back through an `IoTicket`, or the work
# handed back with "full" when every I/O worker's queue is full.
#
# The lane is the runtime's: `attach_io_workers(n)` makes exactly `n` I/O
# threads, each with one bounded queue of `TASK_QUEUE_CAPACITY` (1024) tasks,
# and nothing adds a thread later. The cases:
#   * N threads after M submissions: M jobs are all in flight at once (each
#     waits on a gate the test opens only after the last submission), and the
#     threads that ran them are exactly the N I/O threads.
#   * full: with the one I/O worker held inside a job, 1024 more jobs are
#     accepted and the next answers "full" and comes back to the caller whole;
#     once the queue drains the same work is accepted and runs.
#   * no lane: a runtime with no I/O worker answers "no lane", and the work
#     comes back.
#   * a job that raises: `wait` raises its message.
#   * the work comes back from `wait` with what `run` wrote into it.
#
# BACKEND_MOCK, as test_io_lane_two_lane_storage.mojo: no epoll descriptor per
# worker, so the cases run on Linux and macOS alike.
#
# Waits are spins on an atomic with no deadline: a job that never runs is a
# hang, which the build's test time limit stops. No case reads the time.
# =============================================================================

from std.atomic import Atomic
from std.ffi import external_call
from std.memory import ArcPointer
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from containers.slab import Slab

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK
from async_rt.runtime.io_lane import (
    IO_SUBMIT_FULL,
    IO_SUBMIT_NO_LANE,
    IO_SUBMIT_OK,
    IoTicket,
    IoWork,
    submit_blocking,
)
from async_rt.runtime.runtime import (
    PLACEMENT_FIXED,
    PerCoreAsyncRuntime,
    TASK_QUEUE_CAPACITY,
)


def _noop_sink_factory() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


def _this_thread() -> UInt64:
    """The calling thread's `pthread_self()`."""
    return external_call["pthread_self", UInt64]()


# -----------------------------------------------------------------------------
# Fixtures
# -----------------------------------------------------------------------------


struct _Gate(Movable):
    """What the test and its jobs share: a gate the jobs wait on, a count of
    jobs that entered `run`, and a count that finished."""

    var open: Atomic[DType.int32]
    var entered: Atomic[DType.int64]
    var finished: Atomic[DType.int64]

    def __init__(out self, open: Bool):
        self.open = Atomic[DType.int32](Int32(1) if open else Int32(0))
        self.entered = Atomic[DType.int64](Int64(0))
        self.finished = Atomic[DType.int64](Int64(0))


def _wait_for_entered(gate: ArcPointer[_Gate], want: Int64):
    while gate[].entered.load() < want:
        pass


def _wait_for_finished(gate: ArcPointer[_Gate], want: Int64):
    while gate[].finished.load() < want:
        pass


struct _ThreadProbe(IoWork):
    """Records the thread that ran it, after waiting for the gate."""

    var gate: ArcPointer[_Gate]
    var label: Int
    var thread: UInt64

    def __init__(out self, gate: ArcPointer[_Gate], label: Int):
        self.gate = ArcPointer[_Gate](copy=gate)
        self.label = label
        self.thread = UInt64(0)

    def run(mut self) raises:
        _ = self.gate[].entered.fetch_add(Int64(1))
        while self.gate[].open.load() == Int32(0):
            pass
        self.thread = _this_thread()
        _ = self.gate[].finished.fetch_add(Int64(1))


struct _Fails(IoWork):
    """Raises from `run`."""

    def __init__(out self):
        pass

    def run(mut self) raises:
        raise Error("pread(2) failed: Input/output error (errno 5)")


struct _Doubles(IoWork):
    """Writes its result into itself."""

    var input: Int
    var output: Int

    def __init__(out self, input: Int):
        self.input = input
        self.output = 0

    def run(mut self) raises:
        self.output = self.input * 2


def _lane(io_threads: Int) raises -> PerCoreAsyncRuntime[NoopSink]:
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    rt.attach_workers(1, _noop_sink_factory, BACKEND_MOCK)
    rt.attach_io_workers(io_threads, _noop_sink_factory, BACKEND_MOCK)
    rt.start()
    return rt^


# -----------------------------------------------------------------------------
# Cases
# -----------------------------------------------------------------------------


def test_lane_has_exactly_n_threads_after_m_submissions() raises:
    """Three I/O threads, 48 jobs submitted while every job waits on a closed
    gate: all 48 are accepted, and once the gate opens they ran on exactly
    three distinct threads, none of them the test's. A lane that started a
    thread per job would show 48 threads here, since all 48 are in flight at
    once."""
    comptime N = 3
    comptime M = 48
    var rt = _lane(N)
    assert_equal(rt.io_worker_count(), N)

    var gate = ArcPointer[_Gate](_Gate(open=False))
    var tickets = Slab[IoTicket[_ThreadProbe]](M)
    for i in range(M):
        var sub = submit_blocking(rt.dispatcher(), _ThreadProbe(gate, i))
        assert_equal(sub.status, IO_SUBMIT_OK)
        tickets.append(sub.take_ticket())
    # Each I/O thread holds one job inside `run`; the rest wait in the queues.
    _wait_for_entered(gate, Int64(N))
    gate[].open.store(Int32(1))

    var seen = List[UInt64]()
    var labels_sum = 0
    var me = _this_thread()
    for _ in range(M):
        var probe = tickets.take_at(0).wait()
        assert_true(probe.thread != me)
        labels_sum += probe.label
        var known = False
        for t in seen:
            if t == probe.thread:
                known = True
        if not known:
            seen.append(probe.thread)
    assert_equal(len(seen), N)
    # Every job came back once: 0 + 1 + ... + (M - 1).
    assert_equal(labels_sum, M * (M - 1) // 2)
    assert_equal(rt.io_worker_count(), N)
    rt.shutdown()


def test_full_queue_answers_full_and_hands_the_work_back() raises:
    """One I/O thread, held inside a job: its queue takes exactly
    `TASK_QUEUE_CAPACITY` more jobs, and the next submission answers "full"
    with the work handed back unchanged. Once the gate opens and the queue
    drains, the same work is accepted and runs."""
    var rt = _lane(1)
    var gate = ArcPointer[_Gate](_Gate(open=False))

    var held = submit_blocking(rt.dispatcher(), _ThreadProbe(gate, -1))
    assert_equal(held.status, IO_SUBMIT_OK)
    # The worker took the job out of its queue and is inside `run`.
    _wait_for_entered(gate, Int64(1))

    var capacity = Int(TASK_QUEUE_CAPACITY)
    for i in range(capacity):
        var queued = submit_blocking(rt.dispatcher(), _ThreadProbe(gate, i))
        assert_equal(queued.status, IO_SUBMIT_OK)

    var refused = submit_blocking(rt.dispatcher(), _ThreadProbe(gate, 4242))
    assert_equal(refused.status, IO_SUBMIT_FULL)
    assert_false(refused.accepted())
    var back = refused.take_work()
    assert_equal(back.label, 4242)
    assert_equal(back.thread, UInt64(0))
    # Nothing ran the refused job.
    assert_equal(gate[].entered.load(), Int64(1))

    gate[].open.store(Int32(1))
    _wait_for_finished(gate, Int64(1 + capacity))

    var again = submit_blocking(rt.dispatcher(), back^)
    assert_equal(again.status, IO_SUBMIT_OK)
    var ran = again.take_ticket().wait()
    assert_equal(ran.label, 4242)
    assert_true(ran.thread != UInt64(0))
    _ = held^
    rt.shutdown()


def test_no_lane_answers_no_lane_and_hands_the_work_back() raises:
    """A runtime with no I/O worker accepts nothing: the answer is "no lane",
    not "full", and the work comes back without having run."""
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    rt.attach_workers(1, _noop_sink_factory, BACKEND_MOCK)
    rt.start()
    var sub = submit_blocking(rt.dispatcher(), _Doubles(21))
    assert_equal(sub.status, IO_SUBMIT_NO_LANE)
    assert_false(sub.accepted())
    var back = sub.take_work()
    assert_equal(back.input, 21)
    assert_equal(back.output, 0)
    rt.shutdown()


def test_wait_returns_the_work_with_its_result() raises:
    """`wait` hands back the work as `run` left it."""
    var rt = _lane(1)
    var sub = submit_blocking(rt.dispatcher(), _Doubles(21))
    assert_true(sub.accepted())
    var ticket = sub.take_ticket()
    var done = ticket^.wait()
    assert_equal(done.output, 42)
    rt.shutdown()


def test_wait_raises_what_the_work_raised() raises:
    """A job that raises does not take the worker down: `wait` raises the
    job's message, and the next job on the same worker runs."""
    var rt = _lane(1)
    var failing = submit_blocking(rt.dispatcher(), _Fails())
    var message = String()
    try:
        _ = failing.take_ticket().wait()
    except e:
        message = String(e)
    assert_equal(message, "pread(2) failed: Input/output error (errno 5)")

    var next = submit_blocking(rt.dispatcher(), _Doubles(5))
    assert_equal(next.take_ticket().wait().output, 10)
    rt.shutdown()


def test_is_done_follows_the_job() raises:
    """`is_done` is False while the job waits on its gate and True once it
    ran."""
    var rt = _lane(1)
    var gate = ArcPointer[_Gate](_Gate(open=False))
    var sub = submit_blocking(rt.dispatcher(), _ThreadProbe(gate, 7))
    var ticket = sub.take_ticket()
    _wait_for_entered(gate, Int64(1))
    assert_false(ticket.is_done())
    gate[].open.store(Int32(1))
    _wait_for_finished(gate, Int64(1))
    var probe = ticket^.wait()
    assert_equal(probe.label, 7)
    rt.shutdown()


def test_taking_the_wrong_half_of_a_submission_raises() raises:
    """An accepted submission has no work to hand back, and a refused one has
    no ticket: asking for the other half raises, naming it."""
    var rt = _lane(1)
    var accepted = submit_blocking(rt.dispatcher(), _Doubles(1))
    var no_work = String()
    try:
        _ = accepted.take_work()
    except e:
        no_work = String(e)
    assert_equal(
        no_work,
        "IoSubmission.take_work: the lane accepted the work; wait on its ticket",
    )
    _ = accepted.take_ticket().wait()
    rt.shutdown()

    var bare = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    bare.attach_workers(1, _noop_sink_factory, BACKEND_MOCK)
    bare.start()
    var refused = submit_blocking(bare.dispatcher(), _Doubles(1))
    var no_ticket = String()
    try:
        _ = refused.take_ticket()
    except e:
        no_ticket = String(e)
    assert_equal(
        no_ticket,
        "IoSubmission.take_ticket: the lane did not accept the work (no lane)",
    )
    bare.shutdown()


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
