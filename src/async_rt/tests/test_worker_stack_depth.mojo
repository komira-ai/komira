# =============================================================================
# test_worker_stack_depth.mojo
# =============================================================================
# A task on a worker pthread has the same stack on every platform: 8 MiB
# (`pthread_worker._WORKER_STACK_BYTES`), not the platform's default thread
# stack, which is 512 KiB on macOS. The expression evaluators recurse once per
# level of an expression tree, so a plan that runs within a worker's stack on
# Linux must run within it on a Mac too.
#
# Each task below recurses through 4 MiB of its worker's stack (256 frames,
# each holding a 16 KiB buffer that it hands to the frame below, so no frame
# can be reused before the frames below it return) and returns a checksum of
# every frame's buffer. On a 512 KiB stack the recursion runs into the guard
# page and the process dies; on 8 MiB it returns.
#
# What each test proves:
#   * test_a_task_recurses_through_4_mib_on_each_worker: four tasks spawned
#     over two workers each return the checksum of 256 frames, and they ran
#     on worker pthreads (two distinct ones, neither the test's own thread).
#   * test_the_recursion_checksum_counts_every_frame: the checksum the tasks
#     return is the one 256 frames give and not the one 255 frames give, and
#     a recursion of one frame gives one frame's, run on the test's thread.
# =============================================================================

from std.collections import Array
from std.ffi import external_call
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK
from async_rt.runtime.runtime import PLACEMENT_FIXED, PerCoreAsyncRuntime
from async_rt.spawner.spawner import SpawnableTask

comptime _FRAME_BYTES = 16 * 1024
comptime _DEPTH = 256  # 256 frames of 16 KiB: 4 MiB


@no_inline
def _touch(
    mut buf: Array[UInt8, _FRAME_BYTES],
    depth: Int,
    parent: Array[UInt8, _FRAME_BYTES],
) -> Int:
    """Writes `depth % 251` into one byte of every 4 KiB page of `buf` and
    returns the first byte of `parent`, the caller's buffer. Not inlined, so
    both buffers are in real frames."""
    var mark = UInt8(depth % 251)
    var i = 0
    while i < _FRAME_BYTES:
        buf[i] = mark
        i += 4096
    return Int(parent[0])


def _recurse(depth: Int, parent: Array[UInt8, _FRAME_BYTES]) -> Int:
    """The sum over frames `depth` down to 1 of `depth % 251`. Each frame holds
    a 16 KiB buffer and hands it to the frame below, so no frame can be
    reused before the frames below it have returned."""
    var buf = Array[UInt8, _FRAME_BYTES](fill=0)
    _ = _touch(buf, depth, parent)
    if depth <= 1:
        return Int(buf[0])
    return _recurse(depth - 1, buf) + Int(buf[0])


def _run_recursion(depth: Int) -> Int:
    var root = Array[UInt8, _FRAME_BYTES](fill=0)
    return _recurse(depth, root)


def _expected_checksum(depth: Int) -> Int:
    var total = 0
    for d in range(1, depth + 1):
        total += d % 251
    return total


@fieldwise_init
struct _DeepTask(SpawnableTask, Movable, Deinitable):
    """Recurses `depth` frames and returns the checksum and the pthread it
    ran on."""

    comptime T = Tuple[Int, UInt64]

    var depth: Int

    def run(mut self) raises -> Self.T:
        var sum = _run_recursion(self.depth)
        return (sum, external_call["pthread_self", UInt64]())


def _make_noop_sink() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


def test_a_task_recurses_through_4_mib_on_each_worker() raises:
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    rt.attach_workers(2, _make_noop_sink, BACKEND_MOCK)
    rt.start()
    var main_thread = external_call["pthread_self", UInt64]()
    var threads = List[UInt64]()
    ref s = rt.spawner()
    for _ in range(4):
        var h = s.spawn[_DeepTask](_DeepTask(depth=_DEPTH))
        var out = h^.join()
        assert_equal(out[0], _expected_checksum(_DEPTH))
        assert_true(out[1] != main_thread, "a task ran on the test's thread")
        var seen = False
        for i in range(len(threads)):
            if threads[i] == out[1]:
                seen = True
        if not seen:
            threads.append(out[1])
    rt.shutdown()
    assert_equal(len(threads), 2)


def test_the_recursion_checksum_counts_every_frame() raises:
    assert_true(_expected_checksum(_DEPTH) != _expected_checksum(_DEPTH - 1))
    # 256 frames: 1 + ... + 250, then 0 + 1 + ... + 5 (251 % 251 = 0)
    assert_equal(_expected_checksum(_DEPTH), 31375 + 15)
    assert_equal(_run_recursion(1), 1)
    assert_equal(_run_recursion(3), 6)


def main() raises:
    test_a_task_recurses_through_4_mib_on_each_worker()
    test_the_recursion_checksum_counts_every_frame()
