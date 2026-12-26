# =============================================================================
# test_broadcast_cross_thread.mojo — a producer laps a receiver's copy
# =============================================================================
# `BroadcastReceiver.try_recv` copies the value out of the ring slot at its
# cursor. If a producer on another thread laps the receiver while that copy is
# in progress, the slot is overwritten under the copy: the receiver holds a
# value from a later lap, not the one at its cursor. `try_recv` checks the
# channel's write sequence after the copy and reports LAGGED instead of
# returning that value.
#
# How the test forces the lap into the copy, with no sleep and no timing:
#
#   * The value type `_Watched` runs a hook in its copy constructor. The first
#     copy made while the test has armed the hook stops the receiving thread
#     inside `try_recv`, in the middle of copying the slot.
#   * While the receiver is stopped, the producing thread sends `_CAPACITY`
#     values: the last one is written to the slot the receiver is copying.
#     Then it lets the receiver go on, and the copy reads the overwritten
#     slot.
#   * The two threads are the two workers of a 2-worker `PerCoreAsyncRuntime`,
#     driven through `parallel_fork_join_shared` (chunk 0 receives, chunk 1
#     produces). The handshake is atomic phase words; each thread waits only
#     for the other thread's next phase.
#
# Every wait for the other thread is bounded (`_SPIN_LIMIT` pauses without
# progress): a handshake that broke fails the test with a message naming the
# wait instead of hanging it.
#
# What the test asserts: the receive that was lapped reports LAGGED, and the
# receiver then reads the values still in the ring, in order, and nothing
# after them.
# =============================================================================

from std.memory import ArcPointer
from std.testing import assert_equal
from atomic_alias import AtomicI32

from async_api.shared_chunk_work import SharedChunkWork
from async_rt.cancellation.token import CancellationToken
from async_rt.channel.broadcast import (
    BCAST_RECV_EMPTY,
    BCAST_RECV_LAGGED,
    BCAST_RECV_OK,
    BroadcastReceiver,
    BroadcastSender,
    channel,
)
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK
from async_rt.runtime.parallel_fork_join_shared import (
    parallel_fork_join_shared,
)
from async_rt.runtime.runtime import PLACEMENT_FIXED, PerCoreAsyncRuntime
from async_rt.runtime.wake_primitives import cpu_pause


# Phases of the handshake between the receiving and the producing thread.
comptime _IDLE: Int32 = 0  # hook not armed: copies pass through
comptime _ARMED: Int32 = 1  # the next copy stops the receiver
comptime _IN_COPY: Int32 = 2  # receiver stopped inside the copy; producer laps
comptime _LAPPED: Int32 = 3  # producer has lapped; receiver may go on
comptime _SPENT: Int32 = 4  # the hook has fired once; copies pass through
comptime _DONE: Int32 = 5  # receive returned; producer stops waiting

comptime _CAPACITY = 2

# How many pauses a thread waits for the other one's next phase before it
# gives up: far more than any handoff between two threads takes.
comptime _SPIN_LIMIT = 100_000_000


struct _Window(Movable, Deinitable):
    """The phase word both threads read, the producer's count of lap sends,
    and the status of the lapped receive, shared through an ArcPointer."""

    var phase: AtomicI32
    var lap_sends: AtomicI32
    var lapped_status: AtomicI32
    var gave_up: AtomicI32  # 1 when the receiver stopped waiting for the lap

    def __init__(out self):
        self.phase = AtomicI32(_IDLE)
        self.lap_sends = AtomicI32(Int32(0))
        self.lapped_status = AtomicI32(Int32(-1))
        self.gave_up = AtomicI32(Int32(0))

    def __init__(out self, *, deinit move: Self):
        # Moved only into its ArcPointer, before any other thread holds it.
        self.phase = AtomicI32(move.phase.load())
        self.lap_sends = AtomicI32(move.lap_sends.load())
        self.lapped_status = AtomicI32(move.lapped_status.load())
        self.gave_up = AtomicI32(move.gave_up.load())

    def stop_for_lap(mut self):
        """Called from a copy of `_Watched`. When armed, waits until the
        producing thread has lapped the ring, then disarms: only the first
        copy, the one out of the slot, stops.

        A copy constructor cannot raise: after `_SPIN_LIMIT` pauses with no
        lap it sets `gave_up`, which the test asserts on, and goes on."""
        var expected = _ARMED
        if not self.phase.compare_exchange(expected, _IN_COPY):
            return
        var spins = 0
        while self.phase.load() != _LAPPED:
            spins += 1
            if spins >= _SPIN_LIMIT:
                self.gave_up.store(Int32(1))
                break
            cpu_pause()
        self.phase.store(_SPENT)


struct _Watched(Copyable, ImplicitlyCopyable, Movable, Deinitable):
    """The value broadcast through the channel. Its copy constructor stops
    the copying thread while the window is armed, before it reads `n`."""

    var n: Int
    var window: ArcPointer[_Window]

    def __init__(out self, n: Int, var window: ArcPointer[_Window]):
        self.n = n
        self.window = window^

    def __init__(out self, *, copy: Self):
        var window = ArcPointer[_Window](copy=copy.window)
        window[].stop_for_lap()
        self.n = copy.n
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
    """The two ends of the channel, on the heap: chunk 0 receives on `rx`,
    chunk 1 sends on `tx`, and the test reads `rx` after the fork-join."""

    var tx: BroadcastSender[_Watched]
    var rx: BroadcastReceiver[_Watched]

    def __init__(
        out self,
        var tx: BroadcastSender[_Watched],
        var rx: BroadcastReceiver[_Watched],
    ):
        self.tx = tx^
        self.rx = rx^


@fieldwise_init
struct _LapDuringCopy(SharedChunkWork):
    """Chunk 0 receives with the hook armed; chunk 1 laps the ring while the
    receiver is stopped inside its copy.

    DISPATCH-BOUNDARY SAFETY:
      * Disjointness: neither chunk writes the payload. Chunk 0 touches only
        `ends.rx`, chunk 1 only `ends.tx`. The state the two threads do share
        is the channel's own heap ring (the thing under test, ordered here by
        the phase word) and the window's atomics.
      * Liveness: `ends` and `window` are ArcPointers the test holds across
        the fork-join; `run_with_state` returns only after both chunks.
      * No-realloc: the ring is fixed at `_CAPACITY` slots when the channel is
        built; a send overwrites a slot in place.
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
            window[].phase.store(_ARMED)
            var r = ends[].rx.try_recv()
            window[].lapped_status.store(Int32(r.status))
            window[].phase.store(_DONE)
            return
        var spins = 0
        while True:
            var phase = window[].phase.load()
            if phase == _IN_COPY:
                # Positions 1 .. _CAPACITY: the last lands on the slot of
                # position 0, the one the receiver is copying.
                for k in range(1, _CAPACITY + 1):
                    _ = ends[].tx.send(
                        _Watched(k, ArcPointer[_Window](copy=self.window))
                    )
                    _ = window[].lap_sends.fetch_add(Int32(1))
                window[].phase.store(_LAPPED)
                return
            elif phase == _DONE:
                return
            spins += 1
            if spins >= _SPIN_LIMIT:
                raise Error(
                    "hang guard: the receiving thread neither stopped in its"
                    " copy nor finished its receive"
                )
            cpu_pause()


def _make_noop_sink() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


def test_broadcast_lap_during_copy_is_detected() raises:
    """A producer that laps the ring while the receiver copies the slot at
    its cursor makes that receive report LAGGED, not the later value."""
    var window = ArcPointer[_Window](_Window())
    var pair = channel[_Watched](capacity=UInt(_CAPACITY))
    var tx = pair.take_sender()
    var rx = pair.take_receiver()
    # Position 0: the value the receiver will be copying when it is lapped.
    _ = tx.send(_Watched(0, ArcPointer[_Window](copy=window)))
    var ends = ArcPointer[_Ends](_Ends(tx^, rx^))

    # Two workers: the receiver and the producer must run on two threads, or
    # the stopped receiver would wait for a lap that never comes.
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    rt.attach_workers(2, _make_noop_sink, BACKEND_MOCK)
    rt.start()
    var ct = CancellationToken.new()
    ref disp = rt.dispatcher()
    var disp_ptr = Pointer(to=disp)

    var no_input = _NoInput()
    var unused = parallel_fork_join_shared[
        _LapDuringCopy,
        _NoInput,
        _NoPayload,
        origin_of(no_input),
        origin_of(disp),
    ](
        _LapDuringCopy(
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

    assert_equal(
        Int(window[].gave_up.load()),
        0,
        "hang guard: the producing thread never lapped a stopped copy",
    )
    assert_equal(
        Int(window[].lap_sends.load()),
        _CAPACITY,
        "the producer never ran inside the receiver's copy",
    )
    assert_equal(
        Int(window[].lapped_status.load()),
        Int(BCAST_RECV_LAGGED),
        "a receive whose slot was overwritten during the copy returned a value",
    )

    # The cursor moved to the oldest position still in the ring.
    var r1 = ends[].rx.try_recv()
    assert_equal(Int(r1.status), Int(BCAST_RECV_OK))
    assert_equal(r1.value().n, 1)
    var r2 = ends[].rx.try_recv()
    assert_equal(Int(r2.status), Int(BCAST_RECV_OK))
    assert_equal(r2.value().n, 2)
    var r3 = ends[].rx.try_recv()
    assert_equal(Int(r3.status), Int(BCAST_RECV_EMPTY))


def main() raises:
    test_broadcast_lap_during_copy_is_detected()
    print("PASS async_rt.channel.test_broadcast_cross_thread")
