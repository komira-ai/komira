# =============================================================================
# test_oneshot_cross_thread.mojo — a oneshot receive on another thread
# =============================================================================
# A receiver on another thread must never take the value slot before the
# sender has written it. `send` publishes the state word (EMPTY -> SET) only
# after the value is in the slot; a receiver that sees SET takes a full slot.
#
# How the test holds the window open, with no sleep and no timing:
#
#   * The value type `_Watched` runs a hook in its move constructor. Every
#     move of the value while the test has armed the hook stops the sending
#     thread inside `send`, exactly where the move happens.
#   * While the sender is stopped, the receiving thread calls `try_recv` once
#     and lets the sender go on. So the receiver probes the channel at every
#     point of `send` where the value moves, which includes the move into the
#     slot.
#   * The two threads are the two workers of a 2-worker `PerCoreAsyncRuntime`,
#     driven through `parallel_fork_join_shared` (chunk 0 sends, chunk 1
#     receives). The handshake is one atomic phase word; each thread waits
#     only for the other thread's next phase.
#
# Every wait for the other thread is bounded (`_SPIN_LIMIT` pauses without
# progress): a handshake that broke fails the test with a message naming the
# wait instead of hanging it.
#
# What the test asserts: every probe made inside `send` reports EMPTY (none
# takes a value, none sees CLOSED), and once `send` has returned SEND_OK the
# receiver takes the value that was sent.
# =============================================================================

from std.memory import ArcPointer
from std.testing import assert_equal, assert_true
from atomic_alias import AtomicI32

from async_api.shared_chunk_work import SharedChunkWork
from async_rt.cancellation.token import CancellationToken
from async_rt.channel.oneshot import (
    OneshotReceiver,
    OneshotSender,
    SEND_OK,
    channel,
)
from async_rt.channel.spsc import TRY_RECV_CLOSED, TRY_RECV_EMPTY, TRY_RECV_OK
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK
from async_rt.runtime.parallel_fork_join_shared import (
    parallel_fork_join_shared,
)
from async_rt.runtime.runtime import PLACEMENT_FIXED, PerCoreAsyncRuntime
from async_rt.runtime.wake_primitives import cpu_pause


# Phases of the handshake between the sending and the receiving thread.
comptime _IDLE: Int32 = 0  # hook not armed: moves pass through
comptime _ARMED: Int32 = 1  # the next move stops the sender
comptime _IN_SEND: Int32 = 2  # sender stopped inside a move; receiver probes
comptime _PROBED: Int32 = 3  # receiver probed; sender may go on
comptime _DONE: Int32 = 4  # send returned; receiver stops waiting

comptime _SENT_VALUE = 42

# How many pauses a thread waits for the other one's next phase before it
# gives up: far more than any handoff between two threads takes.
comptime _SPIN_LIMIT = 100_000_000


struct _Window(Movable, Deinitable):
    """The phase word both threads read, the receiver's counts of what its
    probes saw, and the status `send` returned, shared through an
    ArcPointer."""

    var phase: AtomicI32
    var send_status: AtomicI32
    var probes: AtomicI32
    var empty_probes: AtomicI32
    var value_probes: AtomicI32
    var closed_probes: AtomicI32
    var gave_up: AtomicI32  # 1 when the sender stopped waiting for a probe

    def __init__(out self):
        self.phase = AtomicI32(_IDLE)
        self.send_status = AtomicI32(Int32(-1))
        self.probes = AtomicI32(Int32(0))
        self.empty_probes = AtomicI32(Int32(0))
        self.value_probes = AtomicI32(Int32(0))
        self.closed_probes = AtomicI32(Int32(0))
        self.gave_up = AtomicI32(Int32(0))

    def __init__(out self, *, deinit move: Self):
        # Moved only into its ArcPointer, before any other thread holds it.
        self.phase = AtomicI32(move.phase.load())
        self.send_status = AtomicI32(move.send_status.load())
        self.probes = AtomicI32(move.probes.load())
        self.empty_probes = AtomicI32(move.empty_probes.load())
        self.value_probes = AtomicI32(move.value_probes.load())
        self.closed_probes = AtomicI32(move.closed_probes.load())
        self.gave_up = AtomicI32(move.gave_up.load())

    def stop_for_probe(mut self):
        """Called from a move of `_Watched`. When armed, waits until the
        receiving thread has probed the channel, then re-arms for the next
        move. A move on the receiving thread, made while the sender is
        stopped, finds the phase not ARMED and passes through.

        A move constructor cannot raise: after `_SPIN_LIMIT` pauses with no
        probe it sets `gave_up`, which the test asserts on, and disarms the
        hook so that no later move waits."""
        var expected = _ARMED
        if not self.phase.compare_exchange(expected, _IN_SEND):
            return
        var spins = 0
        while self.phase.load() != _PROBED:
            spins += 1
            if spins >= _SPIN_LIMIT:
                self.gave_up.store(Int32(1))
                self.phase.store(_DONE)
                return
            cpu_pause()
        self.phase.store(_ARMED)


struct _Watched(Copyable, ImplicitlyCopyable, Movable, Deinitable):
    """The value sent through the channel. Its move constructor stops the
    moving thread while the window is armed."""

    var n: Int
    var window: ArcPointer[_Window]

    def __init__(out self, n: Int, var window: ArcPointer[_Window]):
        self.n = n
        self.window = window^

    def __init__(out self, *, copy: Self):
        self.n = copy.n
        self.window = ArcPointer[_Window](copy=copy.window)

    def __init__(out self, *, deinit move: Self):
        var window = move.window^
        window[].stop_for_probe()
        self.n = move.n
        self.window = window^


struct _NoInput(Deinitable):
    """The fork-join driver requires a read-only input; this test has none."""

    var _placeholder: UInt8

    def __init__(out self):
        self._placeholder = UInt8(0)


struct _NoPayload(Movable, Deinitable):
    """The fork-join driver requires a payload; the chunks write none of it.
    Everything they share lives on the heap, behind the ArcPointers of the
    work value."""

    var _placeholder: UInt8

    def __init__(out self):
        self._placeholder = UInt8(0)


struct _Ends(Movable, Deinitable):
    """The two ends of the channel, on the heap: chunk 0 takes `tx`, chunk 1
    calls `rx.try_recv`, and the test reads `rx` after the fork-join."""

    var tx: Optional[OneshotSender[_Watched]]
    var rx: OneshotReceiver[_Watched]

    def __init__(
        out self,
        var tx: OneshotSender[_Watched],
        var rx: OneshotReceiver[_Watched],
    ):
        self.tx = Optional[OneshotSender[_Watched]](tx^)
        self.rx = rx^


@fieldwise_init
struct _SendWhileProbing(SharedChunkWork):
    """Chunk 0 sends one value with the hook armed; chunk 1 probes the
    receiver each time the sender stops.

    DISPATCH-BOUNDARY SAFETY:
      * Disjointness: neither chunk writes the payload. Chunk 0 touches only
        `ends.tx`, chunk 1 only `ends.rx`. The state the two threads do share
        is the channel's own heap state (the thing under test) and the
        window's atomics.
      * Liveness: `ends` and `window` are ArcPointers the test holds across
        the fork-join; `run_with_state` returns only after both chunks.
      * No-realloc: nothing is appended to or resized.
    """

    var window: ArcPointer[_Window]
    var ends: ArcPointer[_Ends]

    def process[
        In: Deinitable, P: Movable & Deinitable
    ](
        self,
        chunk_id: Int,
        n_chunks: Int,
        ref input: In,
        mut payload: P,
    ) raises:
        var window = ArcPointer[_Window](copy=self.window)
        var ends = ArcPointer[_Ends](copy=self.ends)
        if chunk_id == 0:
            var tx = ends[].tx.take()
            var value = _Watched(
                _SENT_VALUE, ArcPointer[_Window](copy=self.window)
            )
            window[].phase.store(_ARMED)
            var rc = tx^.send(value^)
            window[].send_status.store(Int32(rc))
            window[].phase.store(_DONE)
            return
        var spins = 0
        while True:
            var phase = window[].phase.load()
            if phase == _IN_SEND:
                spins = 0
                var r = ends[].rx.try_recv()
                _ = window[].probes.fetch_add(Int32(1))
                if r.status == TRY_RECV_EMPTY:
                    _ = window[].empty_probes.fetch_add(Int32(1))
                elif r.status == TRY_RECV_OK:
                    _ = window[].value_probes.fetch_add(Int32(1))
                elif r.status == TRY_RECV_CLOSED:
                    _ = window[].closed_probes.fetch_add(Int32(1))
                window[].phase.store(_PROBED)
            elif phase == _DONE:
                return
            else:
                spins += 1
                if spins >= _SPIN_LIMIT:
                    raise Error(
                        "hang guard: the sending thread neither stopped in a"
                        " move nor finished its send"
                    )
                cpu_pause()


def _make_noop_sink() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


def test_oneshot_receiver_never_takes_an_empty_slot() raises:
    """A receiver probing from another thread at every move of the value
    inside `send` sees EMPTY each time, and takes the sent value after."""
    var window = ArcPointer[_Window](_Window())
    var pair = channel[_Watched]()
    var ends = ArcPointer[_Ends](
        _Ends(pair.take_sender(), pair.take_receiver())
    )

    # Two workers: the sender and the receiver must run on two threads, or
    # the stopped sender would wait for a probe that never comes.
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    rt.attach_workers(2, _make_noop_sink, BACKEND_MOCK)
    rt.start()
    var ct = CancellationToken.new()
    ref disp = rt.dispatcher()
    var disp_ptr = Pointer(to=disp)

    var no_input = _NoInput()
    var unused = parallel_fork_join_shared[
        _SendWhileProbing,
        _NoInput,
        _NoPayload,
        origin_of(no_input),
        origin_of(disp),
    ](
        _SendWhileProbing(
            window=ArcPointer[_Window](copy=window),
            ends=ArcPointer[_Ends](copy=ends),
        ),
        no_input,
        _NoPayload(),
        2,
        disp_ptr,
        ct.clone(),
    )
    rt.shutdown()
    _ = unused^

    assert_equal(Int(window[].send_status.load()), Int(SEND_OK))
    assert_equal(
        Int(window[].gave_up.load()),
        0,
        "hang guard: the receiving thread never probed a stopped send",
    )
    var probes = Int(window[].probes.load())
    assert_true(probes > 0, "the value never moved inside send: no probe ran")
    assert_equal(
        Int(window[].value_probes.load()),
        0,
        "a receiver took a value while send had not finished writing it",
    )
    assert_equal(
        Int(window[].closed_probes.load()),
        0,
        "a receiver saw CLOSED while send was running",
    )
    assert_equal(Int(window[].empty_probes.load()), probes)

    var r = ends[].rx.try_recv()
    assert_equal(Int(r.status), Int(TRY_RECV_OK))
    assert_equal(r.value().n, _SENT_VALUE)
    var again = ends[].rx.try_recv()
    assert_equal(Int(again.status), Int(TRY_RECV_CLOSED))


def main() raises:
    test_oneshot_receiver_never_takes_an_empty_slot()
    print("PASS async_rt.channel.test_oneshot_cross_thread")
