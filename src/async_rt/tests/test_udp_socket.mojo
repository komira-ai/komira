# =============================================================================
# test_udp_socket.mojo
# =============================================================================
#
# `UdpSocket` (runtime/udp_socket.mojo): an IPv4 UDP socket on the reactor.
# The socket and every system call are libc's (`libc.udp_socket`); these
# cases hold what async_rt adds: the socket is non-blocking, a receive that
# finds nothing parks on the reactor instead of failing, and every other
# failure is raised as libc names it.
#
# The cases:
#   * a datagram goes from one socket to the other through the reactor, the
#     receive names its sender, and the reply goes back;
#   * a receive on an empty socket waits until a peer on another thread
#     sends; a new socket has no reactor registration;
#   * a socket made from a descriptor is non-blocking;
#   * a refusal of the kernel other than "would block" is raised, not
#     waited on: a send to port 0 (EINVAL, Linux's answer), a receive on a
#     descriptor that is no socket (ENOTSOCK), a bind to a port another
#     socket holds (EADDRINUSE), a descriptor that is not open.
#
# Every socket is bound to 127.0.0.1 at a port the kernel chooses. The other
# thread is an I/O lane job (`submit_blocking`), so the test needs no thread
# code of its own.
#
# Mojo ends a value's life at its last use, and `owner.raw()` returns a plain
# number, so each case ends the life of the sockets whose numbers it passed
# with `_ = owner^` after the call.
# =============================================================================

from std.atomic import Atomic
from std.builtin.swap import swap
from std.ffi import ErrNo
from std.memory import ArcPointer
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.errno_text import _errno_text as _libc_errno_text
from libc.owned_fd import OwnedFd
from libc.pipe import make_pipe
from libc.sys_error import Errno
from libc.udp_socket import (
    Ipv4Address,
    UdpEndpoint,
    udp_bind,
    udp_recv_from,
    udp_send_to,
)

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.io_lane import IoWork, submit_blocking
from async_rt.runtime.runtime import PLACEMENT_FIXED, PerCoreAsyncRuntime
from async_rt.runtime.udp_socket import UdpSocket


# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------


def _noop_sink_factory() -> NoopSink:
    return NoopSink(_placeholder=UInt8(0))


def _blocking() raises -> BlockingRuntime[NoopSink]:
    return BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))


def _lane() raises -> PerCoreAsyncRuntime[NoopSink]:
    var rt = PerCoreAsyncRuntime[NoopSink](placement=PLACEMENT_FIXED)
    rt.attach_workers(1, _noop_sink_factory, BACKEND_MOCK)
    rt.attach_io_workers(1, _noop_sink_factory, BACKEND_MOCK)
    rt.start()
    return rt^


def _bytes(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    for b in text.as_bytes():
        out.append(b)
    return out^


def _text(buf: List[UInt8], count: Int) -> String:
    var out = String()
    for i in range(count):
        out += chr(Int(buf[i]))
    return out^


def _errno_text(name: String, code: ErrNo) -> String:
    """`<NAME> (errno <n>)`, as libc's `SysError` writes its errno."""
    return name + " (errno " + String(Int(code.value)) + ")"


def _loopback(port: UInt16) -> UdpEndpoint:
    return UdpEndpoint(Ipv4Address.LOOPBACK, port)


struct _Gate(Movable):
    """A flag the test raises to let a job go on."""

    var open: Atomic[Int32]

    def __init__(out self):
        self.open = Atomic[Int32](Int32(0))


struct _SendLater(IoWork):
    """Waits for the gate, then sends `late` from its own socket to `to`."""

    var gate: ArcPointer[_Gate]
    var to: UdpEndpoint

    def __init__(out self, gate: ArcPointer[_Gate], to: UdpEndpoint):
        self.gate = ArcPointer[_Gate](copy=gate)
        self.to = to

    def run(mut self) raises:
        while self.gate[].open.load() == Int32(0):
            pass
        var fd = udp_bind(_loopback(0))
        var data = _bytes("late")
        _ = udp_send_to(fd.raw(), Span(data), self.to)
        _ = fd^


# -----------------------------------------------------------------------------
# Cases
# -----------------------------------------------------------------------------


def test_a_datagram_round_trips_through_the_reactor() raises:
    """A datagram sent from one socket reaches the other whole, the receive
    names the sender, and the reply to that sender comes back."""
    var rt = _blocking()
    ref reactor = rt.reactor()
    var a = UdpSocket.bind(_loopback(0))
    var b = UdpSocket.bind(_loopback(0))
    var at_a = a.local()
    var at_b = b.local()
    assert_true(at_a.port != 0)
    assert_true(at_a.address == Ipv4Address.LOOPBACK)

    var ping = _bytes("ping")
    assert_equal(a.send_to(reactor, Span(ping), at_b), 4)
    var buf = List[UInt8](length=16, fill=0)
    var got = b.recv_from(reactor, Span(buf))
    assert_equal(got.byte_count, 4)
    assert_equal(_text(buf, 4), "ping")
    assert_true(got.sender == at_a)

    var pong = _bytes("pong")
    assert_equal(b.send_to(reactor, Span(pong), got.sender), 4)
    var back = a.recv_from(reactor, Span(buf))
    assert_equal(back.byte_count, 4)
    assert_equal(_text(buf, 4), "pong")
    assert_true(back.sender == at_b)
    _ = a^
    _ = b^


def test_recv_waits_for_a_peer_on_another_thread() raises:
    """A receive on an empty socket parks on the reactor until a peer, on an
    I/O lane thread, sends to it; then it takes the datagram. The socket has
    no registration before any receive. (Whether this receive waited depends
    on which thread runs first, so its registration after is not asserted.)"""
    var lane = _lane()
    var rt = _blocking()
    ref reactor = rt.reactor()
    var socket = UdpSocket.bind(_loopback(0))
    assert_false(socket.is_registered())
    var gate = ArcPointer[_Gate](_Gate())

    var sub = submit_blocking(lane.dispatcher(), _SendLater(gate, socket.local()))
    var ticket = sub.take_ticket()
    gate[].open.store(Int32(1))
    var buf = List[UInt8](length=8, fill=0)
    var got = socket.recv_from(reactor, Span(buf))
    assert_equal(got.byte_count, 4)
    assert_equal(_text(buf, 4), "late")
    assert_true(got.sender.address == Ipv4Address.LOOPBACK)
    _ = ticket^.wait()
    _ = socket^
    lane.shutdown()


def test_a_socket_made_from_a_descriptor_is_non_blocking() raises:
    """libc makes blocking sockets; a `UdpSocket` made from one switches it
    to non-blocking, so a raw receive on the empty socket answers EAGAIN at
    once instead of waiting. A new socket has no reactor registration."""
    var socket = UdpSocket(udp_bind(_loopback(0)))
    assert_false(socket.is_registered())
    var buf = List[UInt8](length=4, fill=0)
    var failure = String()
    try:
        _ = udp_recv_from(socket.fd(), Span(buf))
    except e:
        assert_true(e.errno == Errno.EAGAIN)
        failure = String(e)
    assert_equal(
        failure,
        "udp_recv_from(fd "
        + String(Int(socket.fd()))
        + "): "
        + _errno_text("EAGAIN", ErrNo.EAGAIN),
    )
    _ = socket^


def test_a_send_the_kernel_refuses_is_raised_not_waited_on() raises:
    """A send to port 0, which Linux refuses with EINVAL, is raised as libc
    names it, naming the socket and the destination; the socket is not
    registered, as no send waited."""
    var rt = _blocking()
    ref reactor = rt.reactor()
    var socket = UdpSocket.bind(_loopback(0))
    var data = _bytes("x")
    var failure = String()
    try:
        _ = socket.send_to(reactor, Span(data), _loopback(0))
    except e:
        failure = String(e)
    assert_equal(
        failure,
        "udp_send_to(fd "
        + String(Int(socket.fd()))
        + ", 127.0.0.1:0): "
        + _errno_text("EINVAL", ErrNo.EINVAL),
    )
    assert_false(socket.is_registered())
    _ = socket^


def test_a_bind_to_a_held_port_is_refused() raises:
    """A bind to the port another socket took with port 0 is refused with
    libc's EADDRINUSE, naming the address."""
    var first = UdpSocket.bind(_loopback(0))
    var port = first.local().port
    var failure = String()
    try:
        _ = UdpSocket.bind(_loopback(port))
    except e:
        failure = String(e)
    assert_equal(
        failure,
        "udp_bind(127.0.0.1:"
        + String(Int(port))
        + "): "
        + _errno_text("EADDRINUSE", ErrNo.EADDRINUSE),
    )
    _ = first^


def test_a_descriptor_that_is_not_open_is_refused() raises:
    """A `UdpSocket` made from a descriptor that is not open is refused,
    naming the descriptor."""
    var failure = String()
    try:
        _ = UdpSocket(OwnedFd(Int32(-1)))
    except e:
        failure = String(e)
    assert_equal(failure, "set_nonblocking: fcntl(2) failed on descriptor -1")


def test_a_receive_the_kernel_refuses_is_raised_not_waited_on() raises:
    """A receive on a descriptor that is no socket (a pipe's read end, which
    can be made non-blocking) is raised as libc names it (ENOTSOCK), not
    waited on: the socket is not registered."""
    var rt = _blocking()
    ref reactor = rt.reactor()
    var pipe = make_pipe()
    var read_end = OwnedFd(Int32(-1))
    swap(read_end, pipe.read_end)
    var socket = UdpSocket(read_end^)
    var buf = List[UInt8](length=4, fill=0)
    var failure = String()
    try:
        _ = socket.recv_from(reactor, Span(buf))
    except e:
        failure = String(e)
    assert_equal(
        failure,
        "udp_recv_from(fd "
        + String(Int(socket.fd()))
        + "): "
        + _libc_errno_text(Int32(ErrNo.ENOTSOCK.value)),
    )
    assert_false(socket.is_registered())
    _ = socket^
    _ = pipe^


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_datagram_round_trips_through_the_reactor]()
    suite.test[test_recv_waits_for_a_peer_on_another_thread]()
    suite.test[test_a_socket_made_from_a_descriptor_is_non_blocking]()
    suite.test[test_a_bind_to_a_held_port_is_refused]()
    suite.test[test_a_descriptor_that_is_not_open_is_refused]()
    suite.test[test_a_receive_the_kernel_refuses_is_raised_not_waited_on]()
    comptime if CompilationTarget.is_linux():
        suite.test[test_a_send_the_kernel_refuses_is_raised_not_waited_on]()
    else:
        suite.test[test_a_send_the_kernel_refuses_is_raised_not_waited_on]()
        print(
            "SKIP test_a_send_the_kernel_refuses_is_raised_not_waited_on:"
            " macOS answers a send to port 0 otherwise than Linux's EINVAL"
        )
        suite.skip[test_a_send_the_kernel_refuses_is_raised_not_waited_on]()
    suite^.run()
