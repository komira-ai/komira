# =============================================================================
# test_nested_runtime_error.mojo
# =============================================================================
# The run-time half of "a library never picks or starts a runtime"
# (docs/design/work_stealing_runtime.md): `BlockingRuntime` refuses to start,
# and `block_on` refuses to run, on a thread that drives a runtime, with
# `NestedRuntimeError` and its full message.
#
# The worker threads are real: each test starts a `PerCoreAsyncRuntime` and
# runs its shards through `LocalDispatcher.run_with_state`, which posts every
# shard to a worker's queue (the calling thread runs none). A shard marks its
# own worker with `mark_thread_drives_runtime()` (no runtime's workers mark
# themselves yet), and then tries the call. Nothing waits on time: the
# dispatcher's barrier returns when every shard has run, and each shard writes
# only its own slot of the state, which the test reads after the barrier.
#
# What each test proves:
#   * test_blocking_runtime_on_a_worker_thread_raises_nested_runtime_error:
#     on each of two marked worker threads, building a BlockingRuntime raises
#     `NestedRuntimeError: BlockingRuntime: cannot start a runtime on a thread
#     that drives one`, compared whole.
#   * test_block_on_on_a_worker_thread_raises_and_does_not_run_the_work: a
#     BlockingRuntime built on the test's thread and driven with `block_on` on
#     a marked worker raises the error naming `block_on`, and its work never
#     runs.
#   * test_refuse_nested_runtime_raises_only_on_a_marked_thread: on a worker,
#     `refuse_nested_runtime` returns before the mark and raises the typed
#     `NestedRuntimeError` (its `call` field and full message) after it.
#   * test_a_per_core_worker_is_not_marked_by_its_runtime: a worker of
#     `PerCoreAsyncRuntime` starts unmarked and can build a BlockingRuntime
#     (an engine shard that opens an S3 store builds one today). Its shards
#     mark nothing, since one worker may run both.
#   * test_the_mark_stays_on_the_thread_that_set_it: after workers marked
#     themselves, the test's own thread is unmarked and builds and drives a
#     BlockingRuntime.
#   * test_nested_runtime_error_writes_its_full_message: the error's text.
# =============================================================================

from std.testing import assert_equal, assert_false

from async_api.worker_pool_traits import KeepAlive, Segment
from async_rt.cancellation.token import CancellationToken
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime, block_on
from async_rt.runtime.nested_runtime import (
    NestedRuntimeError,
    mark_thread_drives_runtime,
    refuse_nested_runtime,
    thread_drives_runtime,
)
from async_rt.runtime.runtime import PLACEMENT_FIXED, PerCoreAsyncRuntime


comptime _NEW_REFUSED = "NestedRuntimeError: BlockingRuntime: cannot start a runtime on a thread that drives one"
comptime _BLOCK_ON_REFUSED = "NestedRuntimeError: block_on: cannot start a runtime on a thread that drives one"


def _noop_sink() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


def _started_runtime(n_workers: Int) raises -> PerCoreAsyncRuntime[NoopSink]:
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    rt.attach_workers(n_workers, _noop_sink, BACKEND_MOCK)
    rt.start()
    return rt^


# -----------------------------------------------------------------------------
# State and shards
# -----------------------------------------------------------------------------


struct _Slots(KeepAlive, Movable, Deinitable):
    """One result per task: shard `task_id` writes only `before[task_id]` and
    `after[task_id]`, so two workers never write the same slot."""

    var before: List[String]
    var after: List[String]

    def __init__(out self, n: Int):
        self.before = List[String](length=n, fill=String("unset"))
        self.after = List[String](length=n, fill=String("unset"))


def _try_build() -> String:
    """`built` when a BlockingRuntime builds on this thread, else the error."""
    try:
        var rt = BlockingRuntime[NoopSink].new(_noop_sink())
        _ = rt^
        return String("built")
    except e:
        return String(e)


def _try_refuse() -> String:
    """`returned` when `refuse_nested_runtime` returns, else the typed
    error's `call`, a bar, and its full text."""
    try:
        refuse_nested_runtime(String("probe"))
    except e:
        return e.call + "|" + String(e)
    return String("returned")


@fieldwise_init
struct _MarkThenBuild(Segment, Deinitable):
    """Builds a BlockingRuntime before the mark (`before`) and after it
    (`after`)."""

    var _pad: Int

    def execute[S: KeepAlive](
        mut self, mut state: S, worker_id: Int32, task_id: Int64
    ) raises:
        _ = worker_id
        # SAFETY: the one call site binds S to _Slots (run_with_state[_Slots,
        # _MarkThenBuild]); `state` is the caller's _Slots, alive for the
        # dispatch, and this shard writes only the slots of its own task_id.
        var slots = UnsafePointer(to=state).bitcast[_Slots]()
        slots[].before[Int(task_id)] = _try_build()
        mark_thread_drives_runtime()
        slots[].after[Int(task_id)] = _try_build()


@fieldwise_init
struct _BuildOnly(Segment, Deinitable):
    """Builds a BlockingRuntime (`before`) and marks nothing, so what a shard
    sees does not depend on which worker ran an earlier shard."""

    var _pad: Int

    def execute[S: KeepAlive](
        mut self, mut state: S, worker_id: Int32, task_id: Int64
    ) raises:
        _ = worker_id
        # SAFETY: the one call site binds S to _Slots (run_with_state[_Slots,
        # _BuildOnly]); `state` is the caller's _Slots, alive for the
        # dispatch, and this shard writes only the slot of its own task_id.
        var slots = UnsafePointer(to=state).bitcast[_Slots]()
        slots[].before[Int(task_id)] = _try_build()


@fieldwise_init
struct _MarkThenRefuse(Segment, Deinitable):
    """Calls `refuse_nested_runtime` before the mark and after it."""

    var _pad: Int

    def execute[S: KeepAlive](
        mut self, mut state: S, worker_id: Int32, task_id: Int64
    ) raises:
        _ = worker_id
        # SAFETY: the one call site binds S to _Slots (run_with_state[_Slots,
        # _MarkThenRefuse]); `state` is the caller's _Slots, alive for the
        # dispatch, and this shard writes only the slots of its own task_id.
        var slots = UnsafePointer(to=state).bitcast[_Slots]()
        slots[].before[Int(task_id)] = _try_refuse()
        mark_thread_drives_runtime()
        slots[].after[Int(task_id)] = _try_refuse()


struct _BlockOnState(KeepAlive, Movable, Deinitable):
    """A BlockingRuntime built on the test's thread, and what `block_on` did
    with it on the worker."""

    var rt: BlockingRuntime[NoopSink]
    var outcome: String

    def __init__(out self) raises:
        self.rt = BlockingRuntime[NoopSink].new(_noop_sink())
        self.outcome = String("unset")


def _work_ran(mut reactor: Reactor[NoopSink]) raises -> Int64:
    _ = reactor
    return Int64(7)


@fieldwise_init
struct _MarkThenBlockOn(Segment, Deinitable):
    """Marks its worker, then drives the state's BlockingRuntime with
    `block_on`."""

    var _pad: Int

    def execute[S: KeepAlive](
        mut self, mut state: S, worker_id: Int32, task_id: Int64
    ) raises:
        _ = worker_id
        _ = task_id
        # SAFETY: the one call site binds S to _BlockOnState
        # (run_with_state[_BlockOnState, _MarkThenBlockOn]) with one task, so
        # one shard reaches the caller's state, which outlives the dispatch.
        var st = UnsafePointer(to=state).bitcast[_BlockOnState]()
        mark_thread_drives_runtime()
        try:
            var got = block_on[NoopSink, Int64](st[].rt, _work_ran)
            st[].outcome = String("work ran and returned ") + String(got)
        except e:
            st[].outcome = String(e)


# -----------------------------------------------------------------------------
# Tests
# -----------------------------------------------------------------------------


def test_blocking_runtime_on_a_worker_thread_raises_nested_runtime_error() raises:
    var rt = _started_runtime(2)
    ref d = rt.dispatcher()
    var slots = _Slots(2)
    var back = d.run_with_state[_Slots, _MarkThenBuild](
        slots, _MarkThenBuild(_pad=0), 2, CancellationToken.never(),
    )
    _ = back^
    rt.shutdown()
    assert_equal(slots.after[0], String(_NEW_REFUSED))
    assert_equal(slots.after[1], String(_NEW_REFUSED))


def test_block_on_on_a_worker_thread_raises_and_does_not_run_the_work() raises:
    var rt = _started_runtime(1)
    ref d = rt.dispatcher()
    var state = _BlockOnState()
    var back = d.run_with_state[_BlockOnState, _MarkThenBlockOn](
        state, _MarkThenBlockOn(_pad=0), 1, CancellationToken.never(),
    )
    _ = back^
    rt.shutdown()
    assert_equal(state.outcome, String(_BLOCK_ON_REFUSED))


def test_refuse_nested_runtime_raises_only_on_a_marked_thread() raises:
    var rt = _started_runtime(1)
    ref d = rt.dispatcher()
    var slots = _Slots(1)
    var back = d.run_with_state[_Slots, _MarkThenRefuse](
        slots, _MarkThenRefuse(_pad=0), 1, CancellationToken.never(),
    )
    _ = back^
    rt.shutdown()
    assert_equal(slots.before[0], String("returned"))
    assert_equal(
        slots.after[0],
        String("probe|NestedRuntimeError: probe: cannot start a runtime on a thread that drives one"),
    )


def test_a_per_core_worker_is_not_marked_by_its_runtime() raises:
    var rt = _started_runtime(2)
    ref d = rt.dispatcher()
    var slots = _Slots(2)
    var back = d.run_with_state[_Slots, _BuildOnly](
        slots, _BuildOnly(_pad=0), 2, CancellationToken.never(),
    )
    _ = back^
    rt.shutdown()
    assert_equal(slots.before[0], String("built"))
    assert_equal(slots.before[1], String("built"))


def test_the_mark_stays_on_the_thread_that_set_it() raises:
    var rt = _started_runtime(2)
    ref d = rt.dispatcher()
    var slots = _Slots(2)
    var back = d.run_with_state[_Slots, _MarkThenBuild](
        slots, _MarkThenBuild(_pad=0), 2, CancellationToken.never(),
    )
    _ = back^
    rt.shutdown()
    assert_equal(slots.after[0], String(_NEW_REFUSED))
    assert_false(thread_drives_runtime())
    assert_equal(_try_build(), String("built"))
    var own = BlockingRuntime[NoopSink].new(_noop_sink())
    assert_equal(block_on[NoopSink, Int64](own, _work_ran), Int64(7))
    _ = own^


def test_nested_runtime_error_writes_its_full_message() raises:
    assert_equal(String(NestedRuntimeError(call=String("block_on"))), String(_BLOCK_ON_REFUSED))
    assert_equal(String(NestedRuntimeError(call=String("BlockingRuntime"))), String(_NEW_REFUSED))


def main() raises:
    test_nested_runtime_error_writes_its_full_message()
    test_a_per_core_worker_is_not_marked_by_its_runtime()
    test_blocking_runtime_on_a_worker_thread_raises_nested_runtime_error()
    test_block_on_on_a_worker_thread_raises_and_does_not_run_the_work()
    test_refuse_nested_runtime_raises_only_on_a_marked_thread()
    test_the_mark_stays_on_the_thread_that_set_it()
    print("PASS async_rt.runtime NestedRuntimeError")
