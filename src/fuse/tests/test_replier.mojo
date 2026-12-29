# =============================================================================
# fuse/tests/test_replier.mojo — a reply goes to the descriptor that read its
# request.
# =============================================================================
#
# The cases follow `tests/reply_affinity.rs` of `crates/tsfuse` (SHA-256
# fe75fe19bd211338f5b8e41567f2e585aaf728200bf05299fa0c47897ed1e406) and
# `src/reply.rs` (SHA-256
# fd94e65359e61a0e5170b187538e47a8a89469304b249f5b3693322963b67bbc) of
# komira-ai/tierstore. Every cloned `/dev/fuse` descriptor has its own
# processing queue, and the kernel matches a reply by `unique` against the
# queue of the descriptor it is written to, so a reply written anywhere else
# is refused. Here a datagram socket pair stands in for each descriptor: like
# the device it gives one message per read and takes one per write, and the
# test holds the kernel's end. Each test holds that:
#   * with four descriptors, each request parked and answered from another
#     thread, in the reverse order, lands on the descriptor that read it and
#     on no other;
#   * `ok` writes the header and the payload as one message, `len` naming
#     both; `error` writes a bare header with the errno negated;
#   * a replier dropped unanswered answers EIO, once, on its own
#     descriptor; one left (a hand-over) writes nothing;
#   * a reply the descriptor refuses is refused `WRITE` with the errno's
#     name, and a drop on such a descriptor raises nothing.
# "Nothing else arrived" is shown without a timeout: the test writes a
# marker from the server's end and the kernel's next message must be it.
# =============================================================================

from std.builtin.swap import swap
from std.memory import ArcPointer
from std.testing import TestSuite, assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK
from async_rt.runtime.io_lane import IoWork, submit_blocking
from async_rt.runtime.runtime import PLACEMENT_FIXED, PerCoreAsyncRuntime
from containers.slab import Slab
from fuse import (
    Errno,
    FuseDevice,
    InHeader,
    MountRefusal,
    OutHeader,
    Replier,
    parse_request,
)
from libc.owned_fd import OwnedFd
from libc.unix_socket import SocketKind, recv_frame, send_frame, unix_socketpair

comptime _MARKER: UInt8 = 0xEE


struct _Wire(Movable):
    """One stand-in descriptor: the server's device and the kernel's end."""

    var device: ArcPointer[FuseDevice]
    var kernel: OwnedFd

    def __init__(out self) raises:
        var pair = unix_socketpair(SocketKind.DATAGRAM)
        var mine = OwnedFd(Int32(-1))
        var theirs = OwnedFd(Int32(-1))
        swap(mine, pair.first)
        swap(theirs, pair.second)
        self.device = ArcPointer(FuseDevice.from_fd(mine^))
        self.kernel = theirs^

    def request(self, unique: UInt64) raises -> Replier:
        """The kernel sends a GETATTR of `unique`; the server reads it from
        its device and holds the right to answer it there."""
        var frame = InHeader(
            len=UInt32(InHeader.SIZE), opcode=3, unique=unique, nodeid=1
        ).encode()
        _ = send_frame(self.kernel.raw(), Span(frame))
        var buf = List[UInt8](length=8192, fill=0)
        var n = self.device[].read_frame(Span(buf))
        var request = parse_request(Span(buf)[0:n])
        return Replier(request.header.unique, self.device)

    def next(self) raises -> List[UInt8]:
        """The kernel's next message."""
        var buf = List[UInt8](length=65536, fill=0)
        var n = recv_frame(self.kernel.raw(), Span(buf)).byte_count
        return List[UInt8](Span(buf)[0:n])

    def nothing_else(self) raises:
        """Nothing is queued for the kernel: a marker written now is the next
        message it reads."""
        var marker: List[UInt8] = [_MARKER]
        self.device[].write_reply(Span(marker))
        var got = self.next()
        assert_equal(len(got), 1)
        assert_equal(got[0], _MARKER)


def _lane() raises -> PerCoreAsyncRuntime[NoopSink]:
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    rt.attach_workers(1, _sink, BACKEND_MOCK)
    rt.attach_io_workers(1, _sink, BACKEND_MOCK)
    rt.start()
    return rt^


def _sink() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


struct _AnswerInReverse(IoWork):
    """On an I/O lane thread: answers every parked request, the last parked
    first, each with one payload byte, its device's index."""

    var parked: Slab[Replier]

    def __init__(out self, var parked: Slab[Replier]):
        self.parked = parked^

    def run(mut self) raises:
        while len(self.parked) > 0:
            var index = len(self.parked) - 1
            var popped = self.parked.pop()
            var replier = popped.take()
            var payload: List[UInt8] = [UInt8(index)]
            replier^.ok(Span(payload))


def test_a_reply_goes_to_the_descriptor_that_read_the_request() raises:
    var wires = Slab[_Wire](4)
    var parked = Slab[Replier](4)
    for i in range(4):
        wires.append(_Wire())
        parked.append(wires[i].request(UInt64(100 + i)))
    var lane = _lane()
    var sub = submit_blocking(lane.dispatcher(), _AnswerInReverse(parked^))
    var ticket = sub.take_ticket()
    _ = ticket^.wait()
    for i in range(4):
        var reply = wires[i].next()
        assert_equal(len(reply), OutHeader.SIZE + 1)
        var header = OutHeader.decode(Span(reply))
        assert_equal(header.unique, UInt64(100 + i))
        assert_equal(header.len, UInt32(OutHeader.SIZE + 1))
        assert_equal(header.error, 0)
        assert_equal(reply[OutHeader.SIZE], UInt8(i))
        wires[i].nothing_else()
    lane.shutdown()


def test_ok_writes_the_header_and_the_payload_as_one_message() raises:
    var wire = _Wire()
    var replier = wire.request(7)
    assert_equal(replier.unique(), 7)
    var payload = List[UInt8](length=5000, fill=0x5A)
    replier^.ok(Span(payload))
    var reply = wire.next()
    assert_equal(len(reply), OutHeader.SIZE + 5000)
    var header = OutHeader.decode(Span(reply))
    assert_equal(header.len, UInt32(OutHeader.SIZE + 5000))
    assert_equal(header.unique, 7)
    assert_equal(reply[OutHeader.SIZE + 4999], 0x5A)
    wire.nothing_else()


def test_an_error_reply_carries_the_negated_errno_and_no_payload() raises:
    var wire = _Wire()
    var replier = wire.request(9)
    replier^.error(Errno(2))
    var reply = wire.next()
    assert_equal(len(reply), OutHeader.SIZE)
    var header = OutHeader.decode(Span(reply))
    assert_equal(header.len, UInt32(OutHeader.SIZE))
    assert_equal(header.error, -2)
    assert_equal(header.unique, 9)
    wire.nothing_else()


def test_a_replier_dropped_unanswered_answers_eio_once() raises:
    var wire = _Wire()
    var replier = wire.request(11)
    _ = replier^
    var reply = wire.next()
    var header = OutHeader.decode(Span(reply))
    assert_equal(header.error, -Errno.EIO.value)
    assert_equal(header.unique, 11)
    assert_equal(len(reply), OutHeader.SIZE)
    wire.nothing_else()


def test_a_replier_left_for_the_next_server_writes_nothing() raises:
    var wire = _Wire()
    var replier = wire.request(13)
    replier^.leave()
    wire.nothing_else()


def test_a_reply_the_descriptor_refuses_is_refused_write() raises:
    var device = ArcPointer(FuseDevice.from_fd(OwnedFd(-1)))
    var payload: List[UInt8] = [1, 2, 3, 4, 5]
    var ok = String()
    try:
        Replier(5, device).ok(Span(payload))
    except e:
        assert_true(e.refusal == MountRefusal.WRITE)
        assert_equal(e.errno, 9)
        ok = e.message
    assert_equal(ok, "writing a FUSE reply of 21 bytes failed: EBADF (errno 9)")
    var error = String()
    try:
        Replier(6, device).error(Errno.EIO)
    except e:
        error = e.message
    assert_equal(
        error, "writing a FUSE reply of 16 bytes failed: EBADF (errno 9)"
    )
    # Dropped unanswered on that descriptor: the EIO it writes fails, and the
    # drop raises nothing.
    _ = Replier(7, device)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
