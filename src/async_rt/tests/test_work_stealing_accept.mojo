# =============================================================================
# test_work_stealing_accept.mojo — accepting on the shared reactor
# =============================================================================
# Step 12 of docs/design/work_stealing_runtime.md, "Order of work": the server
# shape with one task per connection accepts on a listening socket's
# `Registration` of the runtime's shared reactor (`Registration.try_accept`),
# and parks in its read waiter field until a connection comes, as a read
# does.
#
# The listener is a TCP socket on 127.0.0.1 with a port the kernel picks; the
# client connects without blocking. No test reads a clock or sleeps: a test
# waits on the runtime's counters and on the kernel's answer, read again
# after a `cpu_pause` until it holds. A wake that is lost shows as a hang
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
    assert_not_equal,
    assert_true,
)

from atomic_alias import AtomicI64
from libc.owned_fd import OwnedFd
from libc.unix_socket import unix_socketpair

from async_rt.reactor.socket_io import try_io_connect
from async_rt.reactor.socket_setup import (
    inet_loopback_be,
    sockaddr_in_bytes,
    socket_tcp_nonblocking,
)
from async_rt.runtime.tcp_stream import TcpListener
from async_rt.runtime.wake_primitives import cpu_pause
from async_rt.work_stealing.runtime import (
    WorkStealingConfig,
    WorkStealingRuntime,
)
from async_rt.work_stealing.shared_reactor import (
    IO_ERROR,
    IO_READY,
    IO_WOULD_BLOCK,
    IO_YIELD,
    Registration,
    SharedReactor,
)
from async_rt.work_stealing.step_io import COOP_BUDGET, StepIo
from async_rt.work_stealing.task_cell import (
    OUTCOME_DONE,
    StealableTask,
    TaskStep,
)


def _new_count() -> OwnedPointer[AtomicI64]:
    var raw = unsafe_alloc[AtomicI64](1)
    # SAFETY: `raw` is a fresh allocation of one AtomicI64 that this function
    # alone holds; it is initialised once here and handed to the OwnedPointer,
    # which frees it. The cell is zeroed through its integer storage, as
    # the atomic is not movable.
    raw.unsafe_bitcast[Scalar[DType.int64]]().unsafe_write(Scalar[DType.int64](0))
    return OwnedPointer[AtomicI64](unsafe_from_raw_pointer=raw)


struct _Steps(Movable):
    """The steps a task has run, shared with the test."""

    var count: OwnedPointer[AtomicI64]

    def __init__(out self):
        self.count = _new_count()


struct _Acceptor(StealableTask):
    """Accepts one connection on its listener's registration, parking while
    there is none; finishes with 1 once it has one (and closes it)."""

    comptime Output = Int

    var steps: ArcPointer[_Steps]
    var reg: Optional[Registration]

    def __init__(out self, steps: ArcPointer[_Steps], var reg: Registration):
        self.steps = ArcPointer[_Steps](copy=steps)
        self.reg = Optional[Registration](reg^)

    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
        _ = self.steps[].count[].fetch_add(Int64(1))
        while True:
            var got = self.reg.value().try_accept(io)
            if got.kind() == IO_READY:
                var conn = OwnedFd(got.accepted_fd())
                var ok = conn.raw() >= Int32(0)
                _ = conn^
                return TaskStep[Int].done(1 if ok else 0)
            if got.kind() == IO_YIELD:
                return TaskStep[Int].yielded()
            if got.kind() != IO_WOULD_BLOCK:
                return TaskStep[Int].error(
                    String("accept failed, errno ") + String(got.errno())
                )
            if self.reg.value().park_read(io, got):
                return TaskStep[Int].parked()

    def __deinit__(deinit self):
        # The registration goes first: the test closes the listener after.
        _ = self.reg^


def _connect(port: UInt16) raises -> OwnedFd:
    """A TCP socket connecting, without blocking, to 127.0.0.1:`port`."""
    var fd = OwnedFd(socket_tcp_nonblocking())
    var addr = sockaddr_in_bytes(inet_loopback_be(), port)
    var r = try_io_connect(fd.raw(), Span[UInt8](addr))
    assert_false(r.is_error(), "a loopback connect must not fail")
    return fd^


def test_accept_parks_until_a_connection_comes_then_takes_it() raises:
    """A task accepts on an idle listener: the accept would block, so it
    parks in the registration's read waiter field, and the only worker
    parks too. A client connects; the listener's edge wakes the task, which
    accepts the connection and finishes."""
    var rt = WorkStealingRuntime[_Acceptor](
        WorkStealingConfig(
            blocking_queue=1,
            blocking_threads=1,
            max_registrations=2,
            max_tasks=2,
            worker_threads=Optional[Int](1),
        )
    )
    var listener = TcpListener.bind_loopback(UInt16(0), Int32(8))
    var port = listener.local_port()
    var reactor = rt.reactor()
    var steps = ArcPointer[_Steps](_Steps())
    var task = rt.spawn(_Acceptor(steps, reactor.register(listener.fd())))
    while steps[].count[].load() < Int64(1) or rt.metrics().parked_workers != 1:
        cpu_pause()
    assert_false(task.is_finished())

    var client = _connect(port)
    var outcome = task^.join()
    assert_equal(outcome.kind(), OUTCOME_DONE)
    assert_equal(outcome.take_value(), 1)
    assert_true(steps[].count[].load() >= Int64(2))
    while rt.metrics().registrations != 0:
        cpu_pause()
    _ = rt^
    _ = client^
    _ = listener^


def test_try_accept_on_an_idle_listener_would_block_and_spends_nothing() raises:
    """With no connection waiting, `try_accept` would block, names no
    descriptor and leaves the budget whole. Once a client connects, it
    gives the new descriptor and spends one unit."""
    var reactor = SharedReactor(max_registrations=1)
    var listener = TcpListener.bind_loopback(UInt16(0), Int32(8))
    var reg = reactor.register(listener.fd())
    var io = StepIo()

    var idle = reg.try_accept(io)
    assert_equal(idle.kind(), IO_WOULD_BLOCK)
    assert_equal(idle.accepted_fd(), Int32(-1))
    assert_equal(io.budget(), COOP_BUDGET)

    var client = _connect(listener.local_port())
    var got = reg.try_accept(io)
    while got.kind() == IO_WOULD_BLOCK:
        cpu_pause()
        got = reg.try_accept(io)
    assert_equal(got.kind(), IO_READY)
    var conn = OwnedFd(got.accepted_fd())
    assert_true(conn.raw() >= Int32(0))
    assert_equal(got.errno(), Int32(0))
    assert_equal(io.budget(), COOP_BUDGET - 1)
    _ = conn^
    _ = client^
    _ = reg^
    _ = listener^


def test_try_accept_on_a_socket_that_does_not_listen_fails_with_its_errno() raises:
    """`try_accept` on a connected socket fails: IO_ERROR with the kernel's
    errno, no descriptor, and one unit of the budget spent."""
    var reactor = SharedReactor(max_registrations=1)
    var pair = unix_socketpair()
    var reg = reactor.register(pair.first.raw())
    var io = StepIo()

    var got = reg.try_accept(io)
    assert_equal(got.kind(), IO_ERROR)
    assert_not_equal(got.errno(), Int32(0))
    assert_equal(got.accepted_fd(), Int32(-1))
    assert_equal(io.budget(), COOP_BUDGET - 1)
    _ = reg^
    _ = pair^


def test_try_accept_with_the_budget_spent_reports_yield_without_a_call() raises:
    """Each `try_accept` that does not block spends one unit; once the
    step's budget is spent, the next reports IO_YIELD without accepting,
    with no errno and no descriptor."""
    var reactor = SharedReactor(max_registrations=1)
    var pair = unix_socketpair()
    var reg = reactor.register(pair.first.raw())
    var io = StepIo()

    for _ in range(COOP_BUDGET):
        assert_equal(reg.try_accept(io).kind(), IO_ERROR)
    assert_equal(io.budget(), 0)
    var spent = reg.try_accept(io)
    assert_equal(spent.kind(), IO_YIELD)
    assert_equal(spent.errno(), Int32(0))
    assert_equal(spent.accepted_fd(), Int32(-1))
    _ = reg^
    _ = pair^


def main() raises:
    test_accept_parks_until_a_connection_comes_then_takes_it()
    test_try_accept_on_an_idle_listener_would_block_and_spends_nothing()
    test_try_accept_on_a_socket_that_does_not_listen_fails_with_its_errno()
    test_try_accept_with_the_budget_spent_reports_yield_without_a_call()
    print("PASS async_rt.work_stealing accept")
