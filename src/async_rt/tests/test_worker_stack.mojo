# =============================================================================
# test_worker_stack.mojo — a runtime worker thread has a 16 MiB stack
# =============================================================================
#
# A worker evaluates a plan's expressions recursively, so its stack bounds the
# deepest expression a plan can hold. The runtime gives every worker a 16 MiB
# stack instead of the platform's default thread stack (512 KiB on macOS, the
# `ulimit -s` size on Linux), so a plan that runs on one platform runs on the
# other.
#
# What each test proves:
#   * test_every_worker_thread_has_a_16_mib_stack: each task, run on a worker
#     of a started two-worker runtime, reads its own thread's stack size, and
#     every one is 16 MiB (at least 16 MiB on macOS,
#     which counts pages of its own beside it).
#   * test_a_worker_runs_a_recursion_of_1_mib: a task on a worker recurses
#     1024 frames of at least 1 KiB each (1 MiB, twice macOS's default thread
#     stack) and returns the sum the same arithmetic gives without
#     recursing.
# =============================================================================

from std.ffi import external_call
from std.memory import UnsafePointer
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from async_rt.cancellation.token import CancellationToken
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK
from async_rt.runtime.runtime import PLACEMENT_FIXED, PerCoreAsyncRuntime
from async_api.worker_pool_traits import KeepAlive, Segment

comptime _WORKERS = 2
comptime _TASKS = 4
comptime _STACK_BYTES = 16 * 1024 * 1024
comptime _DEPTH = 1024
comptime _FRAME_BYTES = 1024


def _make_noop_sink() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


def _started_runtime() raises -> PerCoreAsyncRuntime[NoopSink]:
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    rt.attach_workers(_WORKERS, _make_noop_sink, BACKEND_MOCK)
    rt.start()
    return rt^


def _own_stack_bytes() raises -> Int:
    """The size of the calling thread's stack, as the thread library holds it."""
    var me = external_call["pthread_self", UInt64]()
    comptime if CompilationTarget.is_macos():
        return external_call["pthread_get_stacksize_np", Int](me)
    else:
        # FFI-BOUNDARY: pthread_getattr_np, pthread_attr_getstacksize and
        # pthread_attr_destroy take a `pthread_attr_t *` into `attr` (owned
        # here, larger than glibc's 56- or 64-byte pthread_attr_t) and a
        # `size_t *` into `size`; both outlive the calls.
        var attr = List[UInt8](length=64, fill=UInt8(0))
        var size = 0
        assert_equal(
            external_call["pthread_getattr_np", Int32](me, attr.unsafe_ptr()),
            Int32(0),
            "pthread_getattr_np",
        )
        assert_equal(
            external_call["pthread_attr_getstacksize", Int32](
                attr.unsafe_ptr(), UnsafePointer(to=size)
            ),
            Int32(0),
            "pthread_attr_getstacksize",
        )
        _ = external_call["pthread_attr_destroy", Int32](attr.unsafe_ptr())
        return size


@no_inline
def _descend(depth: Int, seed: Int) -> Int:
    """Recurse `depth` frames, each holding a `_FRAME_BYTES` vector that is read
    at an index known only after the call below it returns, so every frame keeps
    its vector on the stack."""
    var frame = SIMD[DType.uint8, _FRAME_BYTES](UInt8((depth + seed) & 0xFF))
    frame[depth % _FRAME_BYTES] = UInt8((depth * 7 + seed) & 0xFF)
    if depth == 0:
        return Int(frame[seed % _FRAME_BYTES])
    var below = _descend(depth - 1, seed)
    return below + Int(frame[below % _FRAME_BYTES])


def _frame_byte(depth: Int, seed: Int, index: Int) -> Int:
    """Byte `index` of the vector `_descend(depth, seed)` holds."""
    if index == depth % _FRAME_BYTES:
        return (depth * 7 + seed) & 0xFF
    return (depth + seed) & 0xFF


def _expected(depth: Int, seed: Int) -> Int:
    """What `_descend(depth, seed)` returns, computed without recursing."""
    var acc = _frame_byte(0, seed, seed % _FRAME_BYTES)
    for d in range(1, depth + 1):
        acc += _frame_byte(d, seed, acc % _FRAME_BYTES)
    return acc


struct _Seen(KeepAlive, Movable, Deinitable):
    """What each task saw, written at index `task_id` by the one task that has
    that id."""

    var stack_bytes: List[Int]
    var sums: List[Int]

    def __init__(out self):
        self.stack_bytes = List[Int](length=_TASKS, fill=0)
        self.sums = List[Int](length=_TASKS, fill=0)


@fieldwise_init
struct _ReadStack(Segment, Deinitable):
    var _pad: Int

    def execute[S: KeepAlive](
        mut self, mut state: S, worker_id: Int32, task_id: Int64
    ) raises:
        # SAFETY: run_with_state's erasure: the State at the dispatch site is
        # `_Seen`, borrowed for the dispatch; index `task_id` is written by
        # exactly one task.
        var seen = UnsafePointer(to=state).bitcast[_Seen]()
        _ = worker_id
        seen[].stack_bytes[Int(task_id)] = _own_stack_bytes()


@fieldwise_init
struct _Recurse(Segment, Deinitable):
    var _pad: Int

    def execute[S: KeepAlive](
        mut self, mut state: S, worker_id: Int32, task_id: Int64
    ) raises:
        # SAFETY: as in `_ReadStack`.
        var seen = UnsafePointer(to=state).bitcast[_Seen]()
        _ = worker_id
        seen[].sums[Int(task_id)] = _descend(_DEPTH, Int(task_id))


def test_every_worker_thread_has_a_16_mib_stack() raises:
    var rt = _started_runtime()
    var seen = _Seen()
    _ = rt.dispatcher().run_with_state[_Seen, _ReadStack](
        seen, _ReadStack(_pad=0), _TASKS, CancellationToken.never()
    )
    rt.shutdown()
    for t in range(_TASKS):
        comptime if CompilationTarget.is_macos():
            # At least: macOS counts pages of its own beside the stack asked
            # for.
            assert_true(
                seen.stack_bytes[t] >= _STACK_BYTES,
                "task "
                + String(t)
                + ": "
                + String(seen.stack_bytes[t])
                + " bytes",
            )
        else:
            # Exactly: glibc reports the size asked for, so a worker on the
            # platform's default (set by the stack rlimit) differs.
            assert_equal(seen.stack_bytes[t], _STACK_BYTES, "task " + String(t))


def test_a_worker_runs_a_recursion_of_1_mib() raises:
    var rt = _started_runtime()
    var seen = _Seen()
    _ = rt.dispatcher().run_with_state[_Seen, _Recurse](
        seen, _Recurse(_pad=0), _TASKS, CancellationToken.never()
    )
    rt.shutdown()
    for t in range(_TASKS):
        assert_equal(seen.sums[t], _expected(_DEPTH, t), "task " + String(t))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
