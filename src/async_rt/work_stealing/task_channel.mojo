# =============================================================================
# async_rt.work_stealing.task_channel — an mpsc channel whose receiver is a
# task
# =============================================================================
# docs/design/work_stealing_runtime.md, "Thread safety in Mojo": the `mpsc`
# channel's producer side is safe on any thread, and its consumer side is
# right for one task at a time. A task's receive waits on a completion entry
# (waits.mojo) instead of polling.
#
#   var ch = task_channel[Int](rt.reactor(), capacity=64)
#   var tx = ch.take_sender()       # any thread, or a task; `clone` for more
#   var rx = ch.take_receiver()     # one task holds it
#   _ = tx.try_send(7)              # TRY_SEND_OK: the receiver is signalled
#   var got = rx.try_recv(io)       # in the receiving task's step
#   if got.kind() == RECV_EMPTY and rx.park(io, got): return PARKED
#
# The values go through `async_rt.channel.mpsc` (its ring, its capacity, its
# close). The receiver owns a completion entry; each send that puts a value
# in the ring, and each close, signals it. A receive follows the protocol of
# a descriptor read ("The cross-worker protocol for parking"):
#
#   try   `try_recv` reads the entry's tick, then looks at the ring. A send
#         that comes after the read moves the tick.
#   park  on RECV_EMPTY, `park` stores the task's token in the entry, then
#         clears the ready bit only if the tick is still the one `try_recv`
#         read. If the tick moved, a send came between the look and the park:
#         it clears its token and returns False, and the step tries again.
#
# A send puts the value in the ring before it signals, so a receive that
# read the tick before the signal finds the value, or its park finds the
# tick moved.
# =============================================================================

from async_rt.channel.mpsc import (
    MpscReceiver,
    MpscSender,
    channel,
)
from async_rt.channel.spsc import (
    TRY_RECV_CLOSED,
    TRY_RECV_OK,
    TRY_SEND_OK,
)
from async_rt.work_stealing.shared_reactor import (
    READY_READ,
    SharedReactor,
    _Completion,
)
from async_rt.work_stealing.step_io import StepIo
from async_rt.work_stealing.waits import (
    _Signal,
    _park_after,
    _signal_of,
    _tick_of,
)


comptime RECV_VALUE: UInt8 = 0
"""A value was taken: `take_value` gives it."""
comptime RECV_EMPTY: UInt8 = 1
"""The ring is empty: park with this attempt, or try again if the park
refuses."""
comptime RECV_CLOSED: UInt8 = 2
"""A sender closed the channel and every value sent before the close was
taken."""
comptime RECV_YIELD: UInt8 = 3
"""The step's budget is spent and the receive did not look: return
YIELDED."""


struct RecvAttempt[T: Movable & Deinitable](Movable):
    """What one `TaskReceiver.try_recv` did. An attempt that found the ring
    empty keeps the tick read before the look, for `park`."""

    var _kind: UInt8
    var _value: Optional[Self.T]
    var _tick: UInt16

    def __init__(out self, kind: UInt8, var value: Optional[Self.T], tick: UInt16):
        self._kind = kind
        self._value = value^
        self._tick = tick

    def kind(self) -> UInt8:
        """One of the `RECV_*` values."""
        return self._kind

    def take_value(mut self) -> Self.T:
        """The value taken. Only for the kind RECV_VALUE, and only once."""
        return self._value.take()


struct TaskSender[T: Movable & Deinitable](Movable):
    """The producer side: any thread may send, and `clone` makes another
    sender of the same channel."""

    var _tx: MpscSender[Self.T]
    var _signal: _Signal

    def __init__(out self, var tx: MpscSender[Self.T], var signal: _Signal):
        self._tx = tx^
        self._signal = signal^

    def clone(self) -> Self:
        return Self(self._tx.clone(), self._signal.clone())

    def try_send(mut self, var value: Self.T) -> UInt8:
        """Put `value` in the ring without waiting, and signal the receiver.
        TRY_SEND_OK; TRY_SEND_FULL when the ring is full, or TRY_SEND_CLOSED
        when the receiver closed the channel, and `value` is dropped."""
        var sent = self._tx.try_send(value^)
        if sent == TRY_SEND_OK:
            self._signal.fire(READY_READ)
        return sent

    def close(mut self):
        """Close the channel for every sender, and signal the receiver: it
        takes the values sent before, then sees RECV_CLOSED."""
        self._tx.close()
        self._signal.fire(READY_READ)


struct TaskReceiver[T: Movable & Deinitable](Movable):
    """The consumer side, for one task. It owns a completion entry of the
    shared reactor, which counts against `max_registrations` until it is
    dropped; a send after that wakes nothing."""

    var _rx: MpscReceiver[Self.T]
    var _entry: _Completion

    def __init__(out self, var rx: MpscReceiver[Self.T], var entry: _Completion):
        self._rx = rx^
        self._entry = entry^

    def op_id(self) -> Int64:
        """The op id of the receiver's completion entry."""
        return self._entry.op_id()

    def try_recv(mut self, mut io: StepIo) -> RecvAttempt[Self.T]:
        """Take a value without waiting: RECV_VALUE with it, RECV_EMPTY to
        park with (`park`), RECV_CLOSED, or RECV_YIELD, without a look, when
        the step's budget is spent. A value or a close spends one unit of
        the budget."""
        if not io._may_proceed():
            return RecvAttempt[Self.T](RECV_YIELD, Optional[Self.T](), UInt16(0))
        var tick = _tick_of(self._entry)
        var got = self._rx.try_recv()
        if got.status == TRY_RECV_CLOSED:
            # The ring is read before the closed word: a value sent just
            # before the close can still be there, and this look finds it.
            got = self._rx.try_recv()
        if got.status == TRY_RECV_OK:
            io._spend()
            return RecvAttempt[Self.T](
                RECV_VALUE, Optional[Self.T](got.take_value()), tick
            )
        if got.status == TRY_RECV_CLOSED:
            io._spend()
            return RecvAttempt[Self.T](RECV_CLOSED, Optional[Self.T](), tick)
        return RecvAttempt[Self.T](RECV_EMPTY, Optional[Self.T](), tick)

    def park(mut self, mut io: StepIo, attempt: RecvAttempt[Self.T]) -> Bool:
        """Leave the running task in the receiver's entry, after `attempt`,
        a `try_recv` that found the ring empty. True when it is parked: the
        step returns PARKED, and the next send or close wakes the task.
        False when a send or a close came since `attempt` (or `attempt` was
        not RECV_EMPTY): the step tries again."""
        if attempt._kind != RECV_EMPTY:
            return False
        return _park_after(self._entry, io._waiter, attempt._tick)

    def close(mut self):
        """Close the channel from the receiver's side: a send after this
        gives TRY_SEND_CLOSED."""
        self._rx.close()


struct TaskChannel[T: Movable & Deinitable](Movable):
    """What `task_channel` makes: take the sender and the receiver out, each
    once."""

    var _sender: Optional[TaskSender[Self.T]]
    var _receiver: Optional[TaskReceiver[Self.T]]

    def __init__(
        out self, var sender: TaskSender[Self.T], var receiver: TaskReceiver[Self.T]
    ):
        self._sender = Optional[TaskSender[Self.T]](sender^)
        self._receiver = Optional[TaskReceiver[Self.T]](receiver^)

    def take_sender(mut self) raises -> TaskSender[Self.T]:
        if not self._sender:
            raise Error("TaskChannel: sender already taken")
        return self._sender.take()

    def take_receiver(mut self) raises -> TaskReceiver[Self.T]:
        if not self._receiver:
            raise Error("TaskChannel: receiver already taken")
        return self._receiver.take()


def task_channel[
    T: Movable & Deinitable
](reactor: SharedReactor, capacity: UInt) raises -> TaskChannel[T]:
    """A channel of `capacity` places (a power of 2, as `mpsc.channel`
    takes) whose receiver waits on a completion entry of `reactor`, the
    shared reactor of the runtime that runs the receiving task.

    Raises with `mpsc.channel`'s message for a capacity that is 0 or not a
    power of 2, and with `RegistrationLimitError`'s when every entry of the
    reactor's table is in use."""
    var pair = channel[T](capacity)
    var shared = reactor.clone()
    var entry = shared._take_completion()
    var signal = _signal_of(entry)
    return TaskChannel[T](
        TaskSender[T](pair.take_sender(), signal^),
        TaskReceiver[T](pair.take_receiver(), entry^),
    )
