# =============================================================================
# test_engine_database.mojo
# =============================================================================
# `engine_database_reactor` (src/sdk_exec/engine_database.mojo): the reactor
# the engine drives a plan's database I/O on.
#
# The refusal test runs on a real worker thread of a `PerCoreAsyncRuntime`,
# because a thread's mark as one that drives a runtime lasts until the thread
# ends: the test's own thread is never marked. Nothing waits on time: the
# dispatcher's barrier returns when the one task has run.
#
# What each test proves:
#   * test_engine_database_reactor_builds_a_reactor_on_an_unmarked_thread: on
#     a thread that drives no runtime the call returns a reactor that
#     allocates op ids.
#   * test_engine_database_reactor_refuses_a_thread_that_drives_a_runtime: on
#     a marked thread the call raises `NestedRuntimeError:
#     engine_database_reactor: cannot start a runtime on a thread that drives
#     one`, compared whole, and builds no reactor.
# =============================================================================

from std.testing import assert_equal, assert_true

from async_api.worker_pool_traits import KeepAlive, Segment
from async_rt.cancellation.token import CancellationToken
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK
from async_rt.runtime.nested_runtime import mark_thread_drives_runtime
from async_rt.runtime.runtime import PLACEMENT_FIXED, PerCoreAsyncRuntime
from sdk_exec.engine_database import engine_database_reactor


comptime _REFUSED = "NestedRuntimeError: engine_database_reactor: cannot start a runtime on a thread that drives one"


def _noop_sink() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


struct _Outcome(KeepAlive, Movable, Deinitable):
    """What the task saw: written by the one task, read after the barrier."""

    var text: String

    def __init__(out self):
        self.text = String("unset")


@fieldwise_init
struct _MarkThenBuild(Segment, Deinitable):
    """Marks its worker thread, then asks for the engine's reactor."""

    var _pad: Int

    def execute[S: KeepAlive](
        mut self, mut state: S, worker_id: Int32, task_id: Int64
    ) raises:
        _ = worker_id
        _ = task_id
        # SAFETY: the one call site binds S to _Outcome
        # (run_with_state[_Outcome, _MarkThenBuild]) with one task, so one
        # shard reaches the caller's state, which outlives the dispatch.
        var out = Pointer(to=state).unsafe_bitcast[_Outcome]()
        mark_thread_drives_runtime()
        try:
            var reactor = engine_database_reactor()
            _ = reactor.alloc_op_id()
            out[].text = String("built")
        except e:
            out[].text = String(e)


def test_engine_database_reactor_builds_a_reactor_on_an_unmarked_thread() raises:
    var reactor = engine_database_reactor()
    var first = reactor.alloc_op_id()
    var second = reactor.alloc_op_id()
    assert_true(second > first)


def test_engine_database_reactor_refuses_a_thread_that_drives_a_runtime() raises:
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    rt.attach_workers(1, _noop_sink, BACKEND_MOCK)
    rt.start()
    ref d = rt.dispatcher()
    var out = _Outcome()
    var back = d.run_with_state[_Outcome, _MarkThenBuild](
        out, _MarkThenBuild(_pad=0), 1, CancellationToken.never(),
    )
    _ = back^
    rt.shutdown()
    assert_equal(out.text, String(_REFUSED))


def main() raises:
    test_engine_database_reactor_builds_a_reactor_on_an_unmarked_thread()
    test_engine_database_reactor_refuses_a_thread_that_drives_a_runtime()
    print("PASS sdk_exec.engine_database")
