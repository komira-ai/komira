# =============================================================================
# test_mpsc_recv_until.mojo
# =============================================================================
#
# `MpscReceiver.recv_until` (channel/mpsc.mojo): a receive that waits for a
# value until a time limit read from a `Clock`. The cases:
#   * a timed receive returns on the manual clock: with no value sent, the
#     receiver reads the clock again and again and is still waiting while the
#     clock stands short of the limit; it returns "empty" once the test moves
#     the clock to the limit;
#   * a send wakes a waiting receive whose limit the clock never reaches, and
#     the value is the one sent;
#   * a value already queued is returned at once, even past the limit;
#   * closing the sender wakes a waiting receive, which answers "closed";
#   * a value sent before the close is still received, then "closed";
#   * a limit at or before the clock's reading answers "empty" at once;
#   * values sent after a timed receive that answered "empty" are received
#     in order, by `try_recv` and by `recv_until`.
#
# No case reads the time or asserts how long anything took: the receiver's
# progress is read from how often it read its clock and whether it returned,
# and each wait for it is a bounded loop that raises, naming what it waited
# for, instead of hanging.
# =============================================================================

from std.ffi import external_call
from std.memory import ArcPointer
from std.testing import TestSuite, assert_equal

from atomic_alias import AtomicI32, AtomicI64
from clock import Clock, ManualClock

from async_rt.channel.mpsc import MpscReceiver, channel
from async_rt.channel.spsc import (
    TRY_RECV_CLOSED,
    TRY_RECV_EMPTY,
    TRY_RECV_OK,
    TRY_SEND_OK,
)
from async_rt.runtime.named_thread import NamedThread, ThreadBody


comptime _SPIN_LIMIT = 100_000_000
comptime _HOUR_NS = UInt64(3_600_000_000_000)


def _yield():
    _ = external_call["sched_yield", Int32]()


struct _Reads(Movable):
    var n: AtomicI64
    var returned: AtomicI32

    def __init__(out self):
        self.n = AtomicI64(Int64(0))
        self.returned = AtomicI32(Int32(0))


struct _CountingClock(Clock, Copyable, Movable, Deinitable):
    """A manual clock that counts its readings, so the test can tell that
    the receiver is inside its wait and still looking at the time."""

    var manual: ManualClock
    var reads: ArcPointer[_Reads]

    def __init__(out self, start_ns: UInt64):
        self.manual = ManualClock(start_ns=start_ns)
        self.reads = ArcPointer(_Reads())

    def now_ns(self) -> UInt64:
        var now = self.manual.now_ns()
        _ = self.reads[].n.fetch_add(Int64(1))
        return now


struct _Receiver(ThreadBody):
    """One `recv_until` on a thread of its own; keeps what it answered."""

    var rx: MpscReceiver[Int]
    var clock: _CountingClock
    var deadline_ns: UInt64
    var status: UInt8
    var value: Int

    def __init__(
        out self,
        var rx: MpscReceiver[Int],
        clock: _CountingClock,
        deadline_ns: UInt64,
    ):
        self.rx = rx^
        self.clock = clock.copy()
        self.deadline_ns = deadline_ns
        self.status = UInt8(255)
        self.value = -1

    def run(mut self) raises:
        var got = self.rx.recv_until(self.clock, self.deadline_ns)
        self.status = got.status
        if got.status == TRY_RECV_OK:
            self.value = got.take_value()
        self.clock.reads[].returned.store(Int32(1))


def _await_reads(clock: _CountingClock, reads: Int64, what: String) raises:
    for _ in range(_SPIN_LIMIT):
        if clock.reads[].n.load() >= reads:
            return
        _yield()
    raise Error("hang guard: " + what)


def _await_return(clock: _CountingClock, what: String) raises:
    for _ in range(_SPIN_LIMIT):
        if clock.reads[].returned.load() != 0:
            return
        _yield()
    raise Error("hang guard: " + what)


def test_a_timed_receive_returns_on_the_manual_clock() raises:
    """No value is sent. The limit is 5 microseconds ahead of the manual
    clock, so the receiver's waits are short and it reads the clock again
    and again: after ten readings it has not returned. Once the test moves
    the clock to exactly the limit it returns "empty"."""
    var pair = channel[Int](capacity=UInt(4))
    var tx = pair.take_sender()
    var clock = _CountingClock(start_ns=UInt64(1_000_000))
    var deadline = UInt64(1_005_000)
    var thread = NamedThread[_Receiver](
        "js-test-recv", _Receiver(pair.take_receiver(), clock, deadline)
    )
    _await_reads(clock, Int64(10), "the receiver to read its clock ten times")
    assert_equal(clock.reads[].returned.load(), Int32(0))
    clock.manual.advance_ns(UInt64(5_000))
    var body = thread.join()
    assert_equal(body.status, TRY_RECV_EMPTY)
    _ = tx^


def test_a_send_wakes_a_waiting_receive() raises:
    """The limit is an hour ahead and the manual clock never moves, so only
    the send can end the wait. The test waits until the receiver is inside
    its wait, then sends 42, and the receive returns it."""
    var pair = channel[Int](capacity=UInt(4))
    var tx = pair.take_sender()
    var clock = _CountingClock(start_ns=UInt64(0))
    var thread = NamedThread[_Receiver](
        "js-test-recv", _Receiver(pair.take_receiver(), clock, _HOUR_NS)
    )
    _await_reads(clock, Int64(2), "the receiver to enter its wait")
    assert_equal(tx.try_send(42), TRY_SEND_OK)
    _await_return(clock, "the send to wake the receiver")
    var body = thread.join()
    assert_equal(body.status, TRY_RECV_OK)
    assert_equal(body.value, 42)


def test_a_send_back_wakes_a_waiting_receive() raises:
    """As above, through `try_send_back`, the send path that hands a value
    back when the ring is full."""
    var pair = channel[Int](capacity=UInt(4))
    var tx = pair.take_sender()
    var clock = _CountingClock(start_ns=UInt64(0))
    var thread = NamedThread[_Receiver](
        "js-test-recv", _Receiver(pair.take_receiver(), clock, _HOUR_NS)
    )
    _await_reads(clock, Int64(2), "the receiver to enter its wait")
    assert_equal(tx.try_send_back(43).status, TRY_SEND_OK)
    _await_return(clock, "the send to wake the receiver")
    var body = thread.join()
    assert_equal(body.status, TRY_RECV_OK)
    assert_equal(body.value, 43)


def test_closing_the_sender_wakes_a_waiting_receive() raises:
    var pair = channel[Int](capacity=UInt(4))
    var tx = pair.take_sender()
    var clock = _CountingClock(start_ns=UInt64(0))
    var thread = NamedThread[_Receiver](
        "js-test-recv", _Receiver(pair.take_receiver(), clock, _HOUR_NS)
    )
    _await_reads(clock, Int64(2), "the receiver to enter its wait")
    tx.close()
    _await_return(clock, "the close to wake the receiver")
    var body = thread.join()
    assert_equal(body.status, TRY_RECV_CLOSED)


def test_a_queued_value_is_returned_at_once_even_past_the_limit() raises:
    var pair = channel[Int](capacity=UInt(4))
    var tx = pair.take_sender()
    var rx = pair.take_receiver()
    var clock = ManualClock(start_ns=UInt64(9_000))
    assert_equal(tx.try_send(7), TRY_SEND_OK)
    var got = rx.recv_until(clock, UInt64(5_000))
    assert_equal(got.status, TRY_RECV_OK)
    assert_equal(got.take_value(), 7)


def test_a_value_sent_before_the_close_is_received_then_closed() raises:
    var pair = channel[Int](capacity=UInt(4))
    var tx = pair.take_sender()
    var rx = pair.take_receiver()
    var clock = ManualClock(start_ns=UInt64(0))
    assert_equal(tx.try_send(9), TRY_SEND_OK)
    tx.close()
    var got = rx.recv_until(clock, _HOUR_NS)
    assert_equal(got.status, TRY_RECV_OK)
    assert_equal(got.take_value(), 9)
    assert_equal(rx.recv_until(clock, _HOUR_NS).status, TRY_RECV_CLOSED)


def test_a_limit_at_or_before_the_reading_answers_empty_at_once() raises:
    var pair = channel[Int](capacity=UInt(4))
    var tx = pair.take_sender()
    var rx = pair.take_receiver()
    var clock = ManualClock(start_ns=UInt64(9_000))
    assert_equal(rx.recv_until(clock, UInt64(9_000)).status, TRY_RECV_EMPTY)
    assert_equal(rx.recv_until(clock, UInt64(1)).status, TRY_RECV_EMPTY)
    assert_equal(clock.now_ns(), UInt64(9_000))
    _ = tx^


def test_values_sent_after_a_timed_receive_arrive_in_order() raises:
    """A receive that timed out leaves the channel as it was: values sent
    afterwards are received, in order, by `try_recv` and `recv_until`."""
    var pair = channel[Int](capacity=UInt(4))
    var tx = pair.take_sender()
    var rx = pair.take_receiver()
    var clock = ManualClock(start_ns=UInt64(100))
    assert_equal(rx.recv_until(clock, UInt64(100)).status, TRY_RECV_EMPTY)
    assert_equal(tx.try_send(1), TRY_SEND_OK)
    assert_equal(tx.try_send(2), TRY_SEND_OK)
    var first = rx.try_recv()
    assert_equal(first.take_value(), 1)
    var second = rx.recv_until(clock, UInt64(100))
    assert_equal(second.status, TRY_RECV_OK)
    assert_equal(second.take_value(), 2)
    assert_equal(rx.try_recv().status, TRY_RECV_EMPTY)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
