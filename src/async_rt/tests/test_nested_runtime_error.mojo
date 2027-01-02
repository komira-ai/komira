# =============================================================================
# test_nested_runtime_error.mojo
# =============================================================================
# The run-time half of "a library never picks or starts a runtime"
# (docs/design/work_stealing_runtime.md): `BlockingRuntime` refuses to start,
# and `block_on` refuses to run, on a thread that drives a runtime, with
# `NestedRuntimeError` and its full message.
#
# The worker threads are real: each test that reads a worker starts a
# `PerCoreAsyncRuntime` and runs its tasks through
# `LocalDispatcher.run_with_state`, which posts one shard to each worker's
# queue (the calling thread runs none). Every worker thread of that runtime
# marks itself as one that drives a runtime when it starts
# (`_worker_pthread_entry`, runtime/pthread_worker.mojo); no task here marks
# its own thread, so each refusal on a worker is the runtime's own mark. The
# shards claim task ids from one shared cursor, so one worker can run several
# tasks of a dispatch, and which tasks share a worker depends on timing; every
# assertion holds for any such split. Each task records the thread it ran on
# (`pthread_self`) and writes only its own slots of the state, which the test
# reads after the dispatcher's barrier. Nothing waits on time.
#
# A thread that is no runtime's worker is a `NamedThread` of the test's own,
# so a mark set on it by hand ends with it and reaches no other test.
#
# What each test proves:
#   * test_blocking_runtime_on_a_worker_thread_raises_nested_runtime_error:
#     each of two tasks on the workers of a `PerCoreAsyncRuntime`, marking
#     nothing itself, gets `NestedRuntimeError: BlockingRuntime: cannot start
#     a runtime on a thread that drives one`, compared whole, when it builds a
#     BlockingRuntime.
#   * test_every_per_core_worker_is_marked_by_its_runtime: each of eight tasks
#     over four workers finds `thread_drives_runtime()` true before it does
#     anything, on a thread that is not the test's.
#   * test_block_on_on_a_worker_thread_raises_and_does_not_run_the_work: a
#     BlockingRuntime built on the test's thread and driven with `block_on`
#     on a worker raises the error naming `block_on`, and its work never
#     runs.
#   * test_refuse_nested_runtime_raises_on_a_worker_with_the_typed_error: on a
#     worker `refuse_nested_runtime` raises the typed `NestedRuntimeError`
#     (its `call` field and full message).
#   * test_a_thread_that_marks_itself_is_refused_after_the_mark: on a thread
#     of the test's own, `refuse_nested_runtime` returns and a BlockingRuntime
#     builds before `mark_thread_drives_runtime()`, and both are refused with
#     the full message after it.
#   * test_the_thread_that_starts_the_runtime_is_not_marked: after the
#     workers refused a build, the test's own thread, which built, started,
#     dispatched to and shut down the runtime, is unmarked and builds and
#     drives a BlockingRuntime.
#   * test_nested_runtime_error_writes_its_full_message: the error's text.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_api.worker_pool_traits import KeepAlive, Segment
from async_rt.cancellation.token import CancellationToken
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime, block_on
from async_rt.runtime.named_thread import NamedThread, ThreadBody
from async_rt.runtime.nested_runtime import (
    NestedRuntimeError,
    mark_thread_drives_runtime,
    refuse_nested_runtime,
    thread_drives_runtime,
)
from async_rt.runtime.runtime import PLACEMENT_FIXED, PerCoreAsyncRuntime
from libc.posix import _thread_self


comptime _NEW_REFUSED = "NestedRuntimeError: BlockingRuntime: cannot start a runtime on a thread that drives one"
comptime _BLOCK_ON_REFUSED = "NestedRuntimeError: block_on: cannot start a runtime on a thread that drives one"
comptime _PROBE_REFUSED = "probe|NestedRuntimeError: probe: cannot start a runtime on a thread that drives one"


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
    """One result per task: task `task_id` writes only `marked[task_id]`,
    `outcome[task_id]` and `thread[task_id]`, so two tasks never write the
    same slot."""

    # `marked` or `unmarked`: what `thread_drives_runtime()` said when the
    # task started, before it called anything else.
    var marked: List[String]
    var outcome: List[String]
    # The `pthread_self` of the thread the task ran on; 0 until it runs.
    var thread: List[UInt64]

    def __init__(out self, n: Int):
        self.marked = List[String](length=n, fill=String("unset"))
        self.outcome = List[String](length=n, fill=String("unset"))
        self.thread = List[UInt64](length=n, fill=UInt64(0))


def _mark_text() -> String:
    """`marked` when this thread drives a runtime, else `unmarked`."""
    if thread_drives_runtime():
        return String("marked")
    return String("unmarked")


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
struct _Build(Segment, Deinitable):
    """Records its thread and whether the thread is marked, then builds a
    BlockingRuntime. It never marks its thread itself."""

    var _pad: Int

    def execute[S: KeepAlive](
        mut self, mut state: S, worker_id: Int32, task_id: Int64
    ) raises:
        _ = worker_id
        # SAFETY: every call site binds S to _Slots (run_with_state[_Slots,
        # _Build]); `state` is the caller's _Slots, alive for the dispatch,
        # and this shard writes only the slots of its own task_id.
        var slots = Pointer(to=state).unsafe_bitcast[_Slots]()
        slots[].marked[Int(task_id)] = _mark_text()
        slots[].thread[Int(task_id)] = _thread_self()
        slots[].outcome[Int(task_id)] = _try_build()


@fieldwise_init
struct _Refuse(Segment, Deinitable):
    """Calls `refuse_nested_runtime`. It never marks its thread itself."""

    var _pad: Int

    def execute[S: KeepAlive](
        mut self, mut state: S, worker_id: Int32, task_id: Int64
    ) raises:
        _ = worker_id
        # SAFETY: the one call site binds S to _Slots (run_with_state[_Slots,
        # _Refuse]); `state` is the caller's _Slots, alive for the dispatch,
        # and this shard writes only the slots of its own task_id.
        var slots = Pointer(to=state).unsafe_bitcast[_Slots]()
        slots[].outcome[Int(task_id)] = _try_refuse()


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
struct _BlockOn(Segment, Deinitable):
    """Drives the state's BlockingRuntime with `block_on`. It never marks its
    thread itself."""

    var _pad: Int

    def execute[S: KeepAlive](
        mut self, mut state: S, worker_id: Int32, task_id: Int64
    ) raises:
        _ = worker_id
        _ = task_id
        # SAFETY: the one call site binds S to _BlockOnState
        # (run_with_state[_BlockOnState, _BlockOn]) with one task, so one
        # shard reaches the caller's state, which outlives the dispatch.
        var st = Pointer(to=state).unsafe_bitcast[_BlockOnState]()
        try:
            var got = block_on[NoopSink, Int64](st[].rt, _work_ran)
            st[].outcome = String("work ran and returned ") + String(got)
        except e:
            st[].outcome = String(e)


struct _MarkByHand(ThreadBody):
    """On a thread of the test's own: what the thread saw before and after it
    marked itself."""

    var marked_before: String
    var refuse_before: String
    var build_before: String
    var marked_after: String
    var refuse_after: String
    var build_after: String

    def __init__(out self):
        self.marked_before = String("unset")
        self.refuse_before = String("unset")
        self.build_before = String("unset")
        self.marked_after = String("unset")
        self.refuse_after = String("unset")
        self.build_after = String("unset")

    def run(mut self) raises:
        self.marked_before = _mark_text()
        self.refuse_before = _try_refuse()
        self.build_before = _try_build()
        mark_thread_drives_runtime()
        self.marked_after = _mark_text()
        self.refuse_after = _try_refuse()
        self.build_after = _try_build()


# -----------------------------------------------------------------------------
# Tests
# -----------------------------------------------------------------------------


def test_blocking_runtime_on_a_worker_thread_raises_nested_runtime_error() raises:
    var rt = _started_runtime(2)
    ref d = rt.dispatcher()
    var slots = _Slots(2)
    var back = d.run_with_state[_Slots, _Build](
        slots, _Build(_pad=0), 2, CancellationToken.never(),
    )
    _ = back^
    rt.shutdown()
    assert_equal(slots.outcome[0], String(_NEW_REFUSED))
    assert_equal(slots.outcome[1], String(_NEW_REFUSED))


def test_every_per_core_worker_is_marked_by_its_runtime() raises:
    var n_tasks = 8
    var rt = _started_runtime(4)
    ref d = rt.dispatcher()
    var slots = _Slots(n_tasks)
    var back = d.run_with_state[_Slots, _Build](
        slots, _Build(_pad=0), n_tasks, CancellationToken.never(),
    )
    _ = back^
    rt.shutdown()
    var here = _thread_self()
    for t in range(n_tasks):
        assert_equal(slots.marked[t], String("marked"), "task " + String(t))
        assert_true(slots.thread[t] != UInt64(0), "task " + String(t) + " ran")
        assert_true(slots.thread[t] != here, "task " + String(t) + " on a worker")


def test_block_on_on_a_worker_thread_raises_and_does_not_run_the_work() raises:
    var rt = _started_runtime(1)
    ref d = rt.dispatcher()
    var state = _BlockOnState()
    var back = d.run_with_state[_BlockOnState, _BlockOn](
        state, _BlockOn(_pad=0), 1, CancellationToken.never(),
    )
    _ = back^
    rt.shutdown()
    assert_equal(state.outcome, String(_BLOCK_ON_REFUSED))


def test_refuse_nested_runtime_raises_on_a_worker_with_the_typed_error() raises:
    var rt = _started_runtime(1)
    ref d = rt.dispatcher()
    var slots = _Slots(1)
    var back = d.run_with_state[_Slots, _Refuse](
        slots, _Refuse(_pad=0), 1, CancellationToken.never(),
    )
    _ = back^
    rt.shutdown()
    assert_equal(slots.outcome[0], String(_PROBE_REFUSED))


def test_a_thread_that_marks_itself_is_refused_after_the_mark() raises:
    var thread = NamedThread[_MarkByHand]("mark-by-hand", _MarkByHand())
    var seen = thread.join()
    assert_equal(seen.marked_before, String("unmarked"))
    assert_equal(seen.refuse_before, String("returned"))
    assert_equal(seen.build_before, String("built"))
    assert_equal(seen.marked_after, String("marked"))
    assert_equal(seen.refuse_after, String(_PROBE_REFUSED))
    assert_equal(seen.build_after, String(_NEW_REFUSED))
    # The mark was the other thread's: this one is still unmarked.
    assert_false(thread_drives_runtime())


def test_the_thread_that_starts_the_runtime_is_not_marked() raises:
    var rt = _started_runtime(2)
    ref d = rt.dispatcher()
    var slots = _Slots(2)
    var back = d.run_with_state[_Slots, _Build](
        slots, _Build(_pad=0), 2, CancellationToken.never(),
    )
    _ = back^
    rt.shutdown()
    assert_equal(slots.outcome[0], String(_NEW_REFUSED))
    var here = _thread_self()
    assert_true(slots.thread[0] != here)
    assert_true(slots.thread[1] != here)
    assert_false(thread_drives_runtime())
    assert_equal(_try_refuse(), String("returned"))
    assert_equal(_try_build(), String("built"))
    var own = BlockingRuntime[NoopSink].new(_noop_sink())
    assert_equal(block_on[NoopSink, Int64](own, _work_ran), Int64(7))
    _ = own^


def test_nested_runtime_error_writes_its_full_message() raises:
    assert_equal(String(NestedRuntimeError(call=String("block_on"))), String(_BLOCK_ON_REFUSED))
    assert_equal(String(NestedRuntimeError(call=String("BlockingRuntime"))), String(_NEW_REFUSED))


def main() raises:
    test_nested_runtime_error_writes_its_full_message()
    test_blocking_runtime_on_a_worker_thread_raises_nested_runtime_error()
    test_every_per_core_worker_is_marked_by_its_runtime()
    test_block_on_on_a_worker_thread_raises_and_does_not_run_the_work()
    test_refuse_nested_runtime_raises_on_a_worker_with_the_typed_error()
    test_a_thread_that_marks_itself_is_refused_after_the_mark()
    test_the_thread_that_starts_the_runtime_is_not_marked()
    print("PASS async_rt.runtime NestedRuntimeError")
