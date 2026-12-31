# =============================================================================
# test_http_client_model_branch.mojo — HttpClient's h1 pool follows the
# runtime's model
# =============================================================================
# Step 12 of docs/design/work_stealing_runtime.md, "Order of work". The client's
# generic methods pick its h1 pool with `comptime if RT.RUNTIME_MODEL ==
# MODEL_WORK_STEALING`: on `WorkStealingRuntime` a `SharedPool` (the one given
# to `share_h1_pool`, or one of the client's own), on every other model its
# `PerCorePool`. Each send here is one h1 GET over a `ScriptedConnector` (no
# socket), whose dial the pool counts.
#
# The tasks build their reactor within the step, as a caller does, so no task
# holds a `Reactor` between steps. A test forces its schedule with words that
# the steps raise and wait on; no test reads a clock or sleeps.
# =============================================================================

from std.memory import (
    ArcPointer,
    OwnedPointer,
)
from std.memory.alloc import unsafe_alloc
from std.sys import CompilationTarget
from std.testing import (
    assert_equal,
    assert_false,
    assert_not_equal,
    assert_true,
)

from atomic_alias import AtomicI32
from libc.posix import _thread_self

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import (
    BACKEND_EPOLL,
    BACKEND_KQUEUE,
    Reactor,
)
from async_rt.runtime.runtime import PerCoreAsyncRuntime
from async_rt.runtime.wake_primitives import (
    wait_on_address,
    wake_all_by_address,
)
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingJoinHandle,
    WorkStealingRuntime,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_DONE,
    StealableTask,
    TaskStep,
)
from http_client.body import EmptyBody
from http_client.client import (
    HttpClient,
    build_get_request,
)
from http_client.header_map import HeaderMap
from http_client.pool import PoolKey, PoolSizingKnobs
from http_client.service import ClientRequest
from http_client.shared_pool import SharedPool
from http_client.url import Url
from http_core.transport.scripted import (
    ScriptedConnector,
    ScriptedStream,
)


comptime _Client = HttpClient[ScriptedConnector]
comptime _Pool = SharedPool[ScriptedStream]


def _b(s: String) -> List[UInt8]:
    var bs = s.as_bytes()
    var out = List[UInt8](capacity=len(bs))
    for i in range(len(bs)):
        out.append(bs[i])
    return out^


def _make_reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


def _client() -> _Client:
    """A client whose one dial gets a stream that answers 200 OK."""
    var stream = ScriptedStream.from_read_script(
        _b(String("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nOK"))
    )
    return _Client.with_defaults(ScriptedConnector.with_stream(stream^))


def _pool() raises -> _Pool:
    return _Pool(PoolSizingKnobs.defaults(), max_hosts=2)


def _get() raises -> ClientRequest[EmptyBody]:
    return build_get_request(
        Url.parse(String("http://127.0.0.1:8080/health")), HeaderMap()
    )


def _send_work_stealing(mut client: _Client) raises -> Int:
    """One GET through `client` on the work-stealing runtime; its status."""
    var reactor = _make_reactor()
    var resp = client.send_buffered[WorkStealingRuntime[_ClientTask]](
        _get(), reactor
    )
    return Int(resp.status)


def _send_per_core(mut client: _Client) raises -> Int:
    """One GET through `client` on the per-core runtime; its status."""
    var reactor = _make_reactor()
    var resp = client.send_buffered[PerCoreAsyncRuntime[NoopSink]](
        _get(), reactor
    )
    return Int(resp.status)


# -----------------------------------------------------------------------------
# Tasks: a hold, and a send through a client that shares the test's pool.
# -----------------------------------------------------------------------------


def _new_word() -> OwnedPointer[AtomicI32]:
    var raw = unsafe_alloc[AtomicI32](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI32 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it. The cell is zeroed through its integer storage, as
    # the atomic is not movable.
    raw.unsafe_bitcast[Scalar[DType.int32]]().unsafe_write(Scalar[DType.int32](0))
    return OwnedPointer[AtomicI32](unsafe_from_raw_pointer=raw)


struct _Board(Movable, Deinitable):
    var words: List[OwnedPointer[AtomicI32]]

    def __init__(out self):
        self.words = List[OwnedPointer[AtomicI32]](capacity=4)
        for _ in range(4):
            self.words.append(_new_word())


def _raise(mut board: ArcPointer[_Board], w: Int):
    _ = board[].words[w][].fetch_add(Int32(1))
    _ = wake_all_by_address(board[].words[w][])


def _wait_until(mut board: ArcPointer[_Board], w: Int, value: Int32):
    while True:
        var cur = board[].words[w][].load()
        if cur >= value:
            return
        _ = wait_on_address(board[].words[w][], expected=cur)


def _thread_id() -> Int64:
    """The calling thread's `pthread_self()`, as an identity only."""
    return Int64(_thread_self())


struct _ClientTask(StealableTask):
    """With `hold`: raise `w1`, wait until `w2` holds 1. Otherwise: send one
    GET through a client whose h1 pool is a clone of the test's pool. It
    finishes with the thread it ran on."""

    comptime Output = Int64

    var hold: Bool
    var board: ArcPointer[_Board]
    var pool: _Pool
    var w1: Int
    var w2: Int

    def __init__(
        out self,
        hold: Bool,
        board: ArcPointer[_Board],
        pool: _Pool,
        w1: Int = 0,
        w2: Int = 0,
    ):
        self.hold = hold
        self.board = ArcPointer[_Board](copy=board)
        self.pool = pool.clone()
        self.w1 = w1
        self.w2 = w2

    def step(mut self, mut io: StepIo) -> TaskStep[Int64]:
        if self.hold:
            _raise(self.board, self.w1)
            _wait_until(self.board, self.w2, Int32(1))
            return TaskStep[Int64].done(_thread_id())
        try:
            var client = _client()
            client.share_h1_pool(self.pool.clone())
            var status = _send_work_stealing(client)
            if status != 200 or client.h1_pool_is_init():
                return TaskStep[Int64].error(String("wrong pool or status"))
            return TaskStep[Int64].done(_thread_id())
        except e:
            return TaskStep[Int64].error(String(e))


def _join(var handle: WorkStealingJoinHandle[_ClientTask]) raises -> Int64:
    var outcome = handle^.join()
    assert_equal(outcome.kind(), OUTCOME_DONE, outcome.message())
    return outcome.take_value()


# -----------------------------------------------------------------------------
# The tests.
# -----------------------------------------------------------------------------


def test_work_stealing_client_counts_its_dials_in_the_shared_pool() raises:
    """On a work-stealing runtime the dial is counted in the shared pool the
    client was given; its `PerCorePool` is never made. The shared pool
    counts the dial only: nothing of the key is held in use, so no place of
    the pool is taken."""
    var pool = _pool()
    var client = _client()
    client.share_h1_pool(pool.clone())
    assert_equal(_send_work_stealing(client), 200)
    assert_equal(pool.dials_total(), 1)
    assert_true(client.h1_shared_pool_is_init())
    assert_false(client.h1_pool_is_init())
    assert_equal(client.h1_pool_dials_total(), 1)
    assert_equal(
        pool.total_for(PoolKey.http(String("127.0.0.1"), UInt16(8080))), 0
    )
    assert_equal(pool.hosts_held(), 0)


def test_per_core_client_keeps_its_per_core_pool() raises:
    """On the per-core runtime the dial is counted in the client's
    `PerCorePool`, and a shared pool given to it is not used."""
    var pool = _pool()
    var client = _client()
    client.share_h1_pool(pool.clone())
    assert_equal(_send_per_core(client), 200)
    assert_true(client.h1_pool_is_init())
    assert_equal(pool.dials_total(), 0)
    assert_equal(client.h1_pool_dials_total(), 1)


def test_work_stealing_client_without_a_shared_pool_makes_its_own() raises:
    """A client given no shared pool makes its own on its first h1 dial on a
    work-stealing runtime, sized by its config, and counts the dial there."""
    var client = _client()
    assert_false(client.h1_shared_pool_is_init())
    assert_equal(_send_work_stealing(client), 200)
    assert_true(client.h1_shared_pool_is_init())
    assert_false(client.h1_pool_is_init())
    assert_equal(client.h1_pool_dials_total(), 1)


def test_clients_of_two_tasks_on_two_workers_count_dials_in_one_pool() raises:
    """Two tasks, each with its own client sharing one pool, send on two
    different workers; the pool counts both dials."""
    var board = ArcPointer[_Board](_Board())
    var pool = _pool()
    var rt = WorkStealingRuntime[_ClientTask](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=4,
            max_tasks=8,
            worker_threads=Optional[Int](2),
        )
    )
    # Worker A held: the first send runs on worker B.
    var hold_a = rt.spawn(_ClientTask(True, board, pool, w1=0, w2=1))
    _wait_until(board, 0, Int32(1))
    var first = _join(rt.spawn(_ClientTask(False, board, pool)))
    # Worker B held and A free: the second send runs on worker A.
    var hold_b = rt.spawn(_ClientTask(True, board, pool, w1=2, w2=3))
    _wait_until(board, 2, Int32(1))
    _raise(board, 1)
    _ = _join(hold_a^)
    var second = _join(rt.spawn(_ClientTask(False, board, pool)))

    assert_not_equal(first, second)
    assert_equal(pool.dials_total(), 2)
    _raise(board, 3)
    _ = _join(hold_b^)
    _ = rt^


def main() raises:
    test_work_stealing_client_counts_its_dials_in_the_shared_pool()
    test_per_core_client_keeps_its_per_core_pool()
    test_work_stealing_client_without_a_shared_pool_makes_its_own()
    test_clients_of_two_tasks_on_two_workers_count_dials_in_one_pool()
    print("PASS http_client model branch")
