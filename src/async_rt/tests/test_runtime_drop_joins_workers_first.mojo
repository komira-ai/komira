# =============================================================================
# test_runtime_drop_joins_workers_first.mojo
# =============================================================================
# Dropping a PerCoreAsyncRuntime joins its worker threads before it releases
# anything a worker can still reach.
#
# A worker reaches the runtime's dispatcher, spawner and IO block while it
# runs: a fork-join shard's last act is to bump the dispatcher's wake word and
# wake the driver, after the driver's barrier may already have returned. The
# runtime's destructor must therefore signal and join every worker thread
# BEFORE `_dispatcher`, `_spawner`, `_io_block` and the sender slabs are
# destroyed. Mojo destroys a field of a `deinit self` that the destructor body
# never names when the body starts, not after it, so a body that names only
# the worker slabs drops every other field while the workers still run.
#
# What the test can see without reading freed memory: each of those fields
# holds a clone of the sender of every worker's task channel (the runtime's
# own `_worker_senders`, the dispatcher's and the spawner's registrations).
# The channel's shared state is reference counted, so the count of its
# references says how many of those clones still exist.
#
# What each test proves:
#   * test_drop_keeps_every_sender_while_a_worker_runs: a task on the only
#     worker of a runtime built by the RAII constructor waits until the
#     runtime's drop has signalled shutdown to that worker, then reads the
#     reference count of its channel. The count equals the one read just
#     before the drop: no sender the runtime, its dispatcher or its spawner
#     holds was released while the worker was still running.
#   * test_drop_after_a_fork_join_keeps_every_sender_while_a_worker_runs: the
#     same after the runtime ran a fork-join dispatch on two workers, the
#     shape a query leaves behind before its session is freed.
#   * test_explicit_shutdown_then_drop: a runtime shut down explicitly keeps
#     every field until it is dropped, and its drop (which has no thread left
#     to join) releases them all.
# =============================================================================

from std.memory import OwnedPointer, Pointer
from std.memory.alloc import unsafe_alloc
from std.testing import assert_equal, assert_false, assert_true

from atomic_alias import AtomicI64
from async_api.worker_pool_traits import KeepAlive, Segment
from async_rt.cancellation.token import CancellationToken
from async_rt.channel.mpsc import MpscSender
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK
from async_rt.runtime.runtime import (
    PLACEMENT_FIXED,
    PerCoreAsyncRuntime,
)
from async_rt.runtime.shared_erasure import ErasedHandle
from async_rt.runtime.wake_primitives import cpu_pause
from async_rt.runtime.worker import Worker
from async_rt.spawner.spawner import SpawnableTask


def _noop_sink_factory() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


def _references(sender: MpscSender[ErasedHandle]) -> Int:
    """How many references the channel's shared state has: the worker's
    receiver and every sender clone that still exists."""
    return Int(sender._shared.count())


struct _CountWhenShutdownSignalled[o: Origin[mut=True]](
    SpawnableTask, Movable, Deinitable
):
    """Runs on a worker: waits until that worker has been signalled to shut
    down (the runtime's drop has begun), then answers the reference count of
    the worker's channel, read through the sender clone the task holds."""

    comptime T = Int

    var _worker: Pointer[Worker[NoopSink], Self.o]
    var sender: MpscSender[ErasedHandle]

    def __init__(
        out self,
        ref [Self.o] worker: Worker[NoopSink],
        var sender: MpscSender[ErasedHandle],
    ):
        self._worker = Pointer(to=worker)
        self.sender = sender^

    def run(mut self) raises -> Self.T:
        while not self._worker[].is_shutdown_signaled():
            cpu_pause()
        return _references(self.sender)


struct _CounterState(KeepAlive, Movable, Deinitable):
    """A fork-join State holding one heap counter."""

    var counter: OwnedPointer[AtomicI64]

    def __init__(out self):
        # SAFETY: a fresh one-element allocation; the OwnedPointer below takes
        # it over at once and is its only owner, which frees it once. The cell
        # is zeroed through its Int64 storage, as AtomicI64 is not movable.
        var raw = unsafe_alloc[AtomicI64](1)
        raw.unsafe_bitcast[Scalar[DType.int64]]().unsafe_write(Scalar[DType.int64](0))
        self.counter = OwnedPointer[AtomicI64](unsafe_from_raw_pointer=raw)

    def load(self) -> Int64:
        return self.counter[].load()


@fieldwise_init
struct _CountSegment(Segment, Deinitable):
    """Adds one to the State's counter for each task id."""

    var _pad: Int

    def execute[S: KeepAlive](
        mut self, mut state: S, worker_id: Int32, task_id: Int64
    ) raises:
        # SAFETY: `state` is the `_CounterState` this file passes to
        # run_with_state, borrowed for this call; the pointer does not
        # outlive it.
        var sp = Pointer(to=state).unsafe_bitcast[_CounterState]()
        _ = sp[].counter[].fetch_add(Int64(1))
        _ = worker_id
        _ = task_id


def test_drop_keeps_every_sender_while_a_worker_runs() raises:
    var rt = PerCoreAsyncRuntime[NoopSink](
        num_workers=1,
        sink_factory=_noop_sink_factory,
        backend=BACKEND_MOCK,
        placement=PLACEMENT_FIXED,
    )
    var probe = rt._worker_senders[0][].clone()
    # The fields are borrowed one by one: the worker is read through
    # `_workers` while the task is sent through `_spawner`.
    var handle = rt._spawner.spawn(
        _CountWhenShutdownSignalled(
            rt._workers[0][], rt._worker_senders[0][].clone()
        )
    )
    var before = _references(probe)
    # The runtime, its dispatcher and its spawner each hold a clone, beside
    # the receiver, the task's clone and `probe`.
    assert_true(before >= 6, "references before the drop: " + String(before))
    _ = rt^
    var during = handle^.join()
    assert_equal(during, before)
    # Once the drop has returned only `probe` is left: the receiver went with
    # the worker and the task's clone with the finished task.
    assert_equal(_references(probe), 1)


def test_drop_after_a_fork_join_keeps_every_sender_while_a_worker_runs() raises:
    var rt = PerCoreAsyncRuntime[NoopSink](
        num_workers=2,
        sink_factory=_noop_sink_factory,
        backend=BACKEND_MOCK,
        placement=PLACEMENT_FIXED,
    )
    var state = _CounterState()
    var seg_back = rt.dispatcher().run_with_state[_CounterState, _CountSegment](
        state, _CountSegment(_pad=0), 64, CancellationToken.never(),
    )
    _ = seg_back^
    assert_equal(state.load(), Int64(64))
    # The task may run on either worker: the drop signals shutdown to every
    # worker before it joins any, so worker 0's flag marks the drop's start
    # wherever the task runs, and worker 0's channel is the one it counts.
    var probe = rt._worker_senders[0][].clone()
    # The fields are borrowed one by one: the worker is read through
    # `_workers` while the task is sent through `_spawner`.
    var handle = rt._spawner.spawn(
        _CountWhenShutdownSignalled(
            rt._workers[0][], rt._worker_senders[0][].clone()
        )
    )
    var before = _references(probe)
    assert_true(before >= 6, "references before the drop: " + String(before))
    _ = rt^
    var during = handle^.join()
    assert_equal(during, before)
    assert_equal(_references(probe), 1)


def test_explicit_shutdown_then_drop() raises:
    # The destructor's other branch: `shutdown()` already joined the
    # workers, so the drop joins nothing and only releases the fields.
    var rt = PerCoreAsyncRuntime[NoopSink](
        num_workers=1,
        sink_factory=_noop_sink_factory,
        backend=BACKEND_MOCK,
        placement=PLACEMENT_FIXED,
    )
    var probe = rt._worker_senders[0][].clone()
    var before = _references(probe)
    rt.shutdown()
    assert_false(rt._started)
    # Shut down, nothing is released yet: the fields go when `rt` is dropped.
    assert_equal(_references(probe), before)
    _ = rt^
    assert_equal(_references(probe), 1)


def main() raises:
    test_drop_keeps_every_sender_while_a_worker_runs()
    test_drop_after_a_fork_join_keeps_every_sender_while_a_worker_runs()
    test_explicit_shutdown_then_drop()
    print("PASS async_rt.runtime.test_runtime_drop_joins_workers_first")
