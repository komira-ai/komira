# =============================================================================
# test_unix_stream.mojo
# =============================================================================
#
# `UnixListener` and `UnixStream` (runtime/unix_stream.mojo): AF_UNIX
# sockets on the reactor, with one descriptor passed per frame. The sockets
# and the descriptor passing are libc's (`libc.unix_socket`); these cases
# hold what async_rt adds: the sockets are non-blocking, and a send, a
# receive or an accept that would block parks on the reactor instead of
# failing, while every other failure is raised as libc names it.
#
# The cases:
#   * a frame carries bytes and a descriptor, and the received descriptor
#     reaches the same socket the sender passed;
#   * a frame sent with no descriptor gets none;
#   * each end of a pair is taken once;
#   * a stream made from a descriptor is non-blocking;
#   * a send on a full socket waits for room until a peer on another
#     thread reads, then sends every byte;
#   * a receive waits for a peer that sends from another thread, and an
#     accept waits for a peer that connects from another thread (the peer
#     closes at once, so the accepted stream reads 0 bytes: end of stream);
#   * a listener accepts a connection on a socket path, and registers with
#     the reactor only when an accept waits;
#   * the refusals are libc's, unchanged: binding a path that exists, a
#     connection to a missing path, a receive into an empty buffer, and a
#     send to a peer that closed its end;
#   * a stream or listener made from a descriptor that is not open is
#     refused, naming the descriptor.
#
# The other thread is an I/O lane job (`submit_blocking`), so the test needs
# no thread code of its own. The cases that bind a path work in the test's
# scratch directory (`test_tmpdir()`), entered so that socket names are
# short relative paths (an AF_UNIX address holds at most 107 path bytes on
# Linux and 103 on macOS); each removes its socket file and goes back. On a
# macOS host whose sandbox refuses to bind a Unix socket path (EPERM), those
# cases say so and return; the rest run everywhere.
#
# Mojo ends a value's life at its last use, and `owner.raw()` returns a plain
# number, so each case ends the life of the sockets whose numbers it passed
# with `_ = owner^` after the call.
# =============================================================================

from std.atomic import Atomic
from std.builtin.swap import swap
from std.ffi import ErrNo
from std.memory import ArcPointer
from std.os import chdir, remove
from std.os.path import exists
from std.pathlib import cwd
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from libc.errno_text import errno_text
from libc.owned_fd import OwnedFd
from libc.unix_socket import recv_frame, send_frame, unix_connect, unix_socketpair
from runtime_paths import test_tmpdir

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.io_lane import IoWork, submit_blocking
from async_rt.runtime.runtime import PLACEMENT_FIXED, PerCoreAsyncRuntime
from async_rt.runtime.unix_stream import UnixListener, UnixStream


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


def _errno(code: ErrNo) -> Int:
    return Int(code.value)


struct _Scratch(Movable):
    """The test's scratch directory, entered; `leave` removes the named
    socket file and goes back to where the case started."""

    var home: String

    def __init__(out self) raises:
        self.home = String(cwd())
        chdir(test_tmpdir())

    def leave(self, name: String) raises:
        if exists(name):
            remove(name)
        chdir(self.home)


def _bind_is_refused_here(test_name: String) raises -> Bool:
    """True, after saying so, on a macOS host whose sandbox refuses to bind
    a Unix socket path with EPERM. Always False on Linux, and False for a
    bind that works or fails any other way, so the case runs and names that
    failure itself."""
    comptime if CompilationTarget.is_macos():
        var failure = String()
        try:
            var probe = UnixListener.bind("k6_bind_probe.sock")
            _ = probe^
        except e:
            failure = String(e)
        if exists("k6_bind_probe.sock"):
            remove("k6_bind_probe.sock")
        if failure != "unix_listen('k6_bind_probe.sock'): " + errno_text(
            _errno(ErrNo.EPERM)
        ):
            return False
        print(
            test_name
            + ": skipped on this macOS host, whose sandbox refuses to bind a"
            " Unix socket path (bind(2) fails with EPERM)"
        )
        return True
    else:
        return False


struct _Gate(Movable):
    """A flag the test raises to let a job go on."""

    var open: Atomic[Int32]

    def __init__(out self):
        self.open = Atomic[Int32](Int32(0))


struct _SendLater(IoWork):
    """Waits for the gate, then sends `late` on its end of a pair."""

    var gate: ArcPointer[_Gate]
    var peer: UnixStream

    def __init__(out self, gate: ArcPointer[_Gate], var peer: UnixStream):
        self.gate = ArcPointer[_Gate](copy=gate)
        self.peer = peer^

    def run(mut self) raises:
        while self.gate[].open.load() == Int32(0):
            pass
        var data = _bytes("late")
        _ = send_frame(self.peer.fd(), Span(data))


struct _ConnectLater(IoWork):
    """Waits for the gate, connects to `path`, and closes at once."""

    var gate: ArcPointer[_Gate]
    var path: String

    def __init__(out self, gate: ArcPointer[_Gate], path: String):
        self.gate = ArcPointer[_Gate](copy=gate)
        self.path = path

    def run(mut self) raises:
        while self.gate[].open.load() == Int32(0):
            pass
        var fd = unix_connect(self.path)
        _ = fd^


comptime _MARK: UInt8 = 119  # "w": the bytes of the send under test
comptime _FILL_CHUNK = 4096


def _libc_would_block(message: String) -> Bool:
    return message.endswith(errno_text(_errno(ErrNo.EAGAIN)))


struct _DrainLater(IoWork):
    """Waits for the gate, then reads its end of a pair until `expected`
    bytes came, counting the bytes that are `_MARK`."""

    var gate: ArcPointer[_Gate]
    var peer: UnixStream
    var expected: Int
    var total: Int
    var marked: Int

    def __init__(
        out self, gate: ArcPointer[_Gate], var peer: UnixStream, expected: Int
    ):
        self.gate = ArcPointer[_Gate](copy=gate)
        self.peer = peer^
        self.expected = expected
        self.total = 0
        self.marked = 0

    def run(mut self) raises:
        while self.gate[].open.load() == Int32(0):
            pass
        var buf = List[UInt8](length=_FILL_CHUNK, fill=0)
        while self.total < self.expected:
            var n = -1  # stays -1 while the socket is empty
            try:
                n = recv_frame(self.peer.fd(), Span(buf)).byte_count
            except e:
                if not _libc_would_block(String(e)):
                    raise e^
            if n < 0:
                continue
            if n == 0:
                raise Error("_DrainLater: the stream ended early")
            for i in range(n):
                if buf[i] == _MARK:
                    self.marked += 1
            self.total += n


# -----------------------------------------------------------------------------
# Cases: a connected pair (no file system)
# -----------------------------------------------------------------------------


def test_a_frame_carries_bytes_and_a_descriptor() raises:
    """Two bytes and a descriptor sent on one end arrive together on the
    other, and the descriptor received reaches the socket that was passed: a
    frame sent on it comes out of that socket's peer."""
    var rt = _blocking()
    ref reactor = rt.reactor()
    var pair = UnixStream.pair()
    var a = pair.take_first()
    var b = pair.take_second()
    var passed = unix_socketpair()

    var data = _bytes("fd")
    assert_equal(
        a.send(reactor, Span(data), passed.first.raw()), 2
    )
    var buf = List[UInt8](length=8, fill=0)
    var frame = b.recv(reactor, Span(buf))
    assert_equal(frame.byte_count, 2)
    assert_equal(_text(buf, 2), "fd")
    assert_true(frame.descriptor.__bool__())

    var received = frame.descriptor.take()
    var hello = _bytes("hi")
    _ = send_frame(received.raw(), Span(hello))
    var out = List[UInt8](length=8, fill=0)
    var echoed = recv_frame(passed.second.raw(), Span(out))
    assert_equal(echoed.byte_count, 2)
    assert_equal(_text(out, 2), "hi")
    _ = received^
    _ = passed^
    _ = a^
    _ = b^


def test_a_frame_without_a_descriptor_gets_none() raises:
    """A frame sent with no descriptor is received with none."""
    var rt = _blocking()
    ref reactor = rt.reactor()
    var pair = UnixStream.pair()
    var a = pair.take_first()
    var b = pair.take_second()
    var data = _bytes("plain")
    assert_equal(a.send(reactor, Span(data)), 5)
    var buf = List[UInt8](length=16, fill=0)
    var frame = b.recv(reactor, Span(buf))
    assert_equal(frame.byte_count, 5)
    assert_equal(_text(buf, 5), "plain")
    assert_false(frame.descriptor.__bool__())
    _ = a^
    _ = b^


def test_a_stream_made_from_a_descriptor_is_non_blocking() raises:
    """libc makes blocking sockets; a `UnixStream` made from one switches it
    to non-blocking, so a raw receive on an empty socket answers EAGAIN at
    once instead of waiting. A new stream has no reactor registration."""
    var sockets = unix_socketpair()
    var mine = OwnedFd(Int32(-1))
    swap(mine, sockets.first)
    var stream = UnixStream(mine^)
    assert_false(stream.is_registered())
    var buf = List[UInt8](length=4, fill=0)
    var failure = String()
    try:
        _ = recv_frame(stream.fd(), Span(buf))
    except e:
        failure = String(e)
    assert_equal(
        failure,
        "recv_frame: recvmsg(2) failed: " + errno_text(_errno(ErrNo.EAGAIN)),
    )
    _ = stream^
    _ = sockets^


def test_recv_waits_for_a_peer_on_another_thread() raises:
    """A receive on an empty stream parks on the reactor until the peer, on
    an I/O lane thread, sends."""
    var lane = _lane()
    var rt = _blocking()
    ref reactor = rt.reactor()
    var pair = UnixStream.pair()
    var a = pair.take_first()
    var b = pair.take_second()
    var gate = ArcPointer[_Gate](_Gate())

    var sub = submit_blocking(lane.dispatcher(), _SendLater(gate, b^))
    var ticket = sub.take_ticket()
    gate[].open.store(Int32(1))
    var buf = List[UInt8](length=8, fill=0)
    var frame = a.recv(reactor, Span(buf))
    assert_equal(frame.byte_count, 4)
    assert_equal(_text(buf, 4), "late")
    _ = ticket^.wait()
    _ = a^
    lane.shutdown()


def test_send_waits_for_room_until_the_peer_reads() raises:
    """A send on a stream whose send buffer is full parks on the reactor
    until the peer, on an I/O lane thread, reads; then it sends every byte.
    The buffer is filled with raw non-blocking sends until EAGAIN, so the
    send under test starts on a full socket."""
    var lane = _lane()
    var rt = _blocking()
    ref reactor = rt.reactor()
    var pair = UnixStream.pair()
    var a = pair.take_first()
    var b = pair.take_second()

    var chunk = List[UInt8](length=_FILL_CHUNK, fill=0)
    var filled = 0
    while True:
        try:
            filled += send_frame(a.fd(), Span(chunk))
        except e:
            if not _libc_would_block(String(e)):
                raise e^
            break
    assert_true(filled > 0)

    var payload = List[UInt8](length=4, fill=_MARK)
    var gate = ArcPointer[_Gate](_Gate())
    var sub = submit_blocking(
        lane.dispatcher(), _DrainLater(gate, b^, filled + len(payload))
    )
    var ticket = sub.take_ticket()
    gate[].open.store(Int32(1))
    assert_equal(a.send(reactor, Span(payload)), 4)

    var drained = ticket^.wait()
    assert_equal(drained.total, filled + 4)
    assert_equal(drained.marked, 4)
    _ = a^
    lane.shutdown()


def test_each_end_of_a_pair_is_taken_once() raises:
    """Taking an end of a pair a second time is refused, naming the end."""
    var pair = UnixStream.pair()
    var a = pair.take_first()
    var b = pair.take_second()
    var first_again = String()
    try:
        _ = pair.take_first()
    except e:
        first_again = String(e)
    assert_equal(first_again, "UnixStreamPair.take_first: the first end was taken")
    var second_again = String()
    try:
        _ = pair.take_second()
    except e:
        second_again = String(e)
    assert_equal(
        second_again, "UnixStreamPair.take_second: the second end was taken"
    )
    _ = a^
    _ = b^


# -----------------------------------------------------------------------------
# Cases: a listener on a path
# -----------------------------------------------------------------------------


def test_a_listener_accepts_a_connection() raises:
    """`connect` to a bound path, `accept` it, and a frame passes from the
    connecting end to the accepted one. A listener registers with the reactor
    only when an accept waits: before the accept, and after one that found
    the connection pending, it has no registration."""
    var scratch = _Scratch()
    if _bind_is_refused_here("test_a_listener_accepts_a_connection"):
        scratch.leave("k6_accept.sock")
        return
    var rt = _blocking()
    ref reactor = rt.reactor()
    var listener = UnixListener.bind("k6_accept.sock")
    assert_false(listener.is_registered())
    var client = UnixStream.connect("k6_accept.sock")
    var server = listener.accept(reactor)
    # The connection was already pending, so the accept never waited and
    # the listener made no registration.
    assert_false(listener.is_registered())
    var data = _bytes("ping")
    assert_equal(client.send(reactor, Span(data)), 4)
    var buf = List[UInt8](length=8, fill=0)
    var frame = server.recv(reactor, Span(buf))
    assert_equal(frame.byte_count, 4)
    assert_equal(_text(buf, 4), "ping")
    _ = server^
    _ = client^
    _ = listener^
    scratch.leave("k6_accept.sock")


def test_accept_waits_for_a_peer_on_another_thread() raises:
    """An accept with no connection pending parks on the reactor until a
    peer on an I/O lane thread connects. The peer closes at once, so the
    accepted stream reads 0 bytes: the end of the stream."""
    var scratch = _Scratch()
    if _bind_is_refused_here("test_accept_waits_for_a_peer_on_another_thread"):
        scratch.leave("k6_wait.sock")
        return
    var lane = _lane()
    var rt = _blocking()
    ref reactor = rt.reactor()
    var listener = UnixListener.bind("k6_wait.sock")
    var gate = ArcPointer[_Gate](_Gate())
    # The I/O thread shares the process's working directory, the scratch
    # directory entered above, so the job connects by the same short name.
    var sub = submit_blocking(
        lane.dispatcher(), _ConnectLater(gate, "k6_wait.sock")
    )
    var ticket = sub.take_ticket()
    gate[].open.store(Int32(1))
    var server = listener.accept(reactor)
    _ = ticket^.wait()
    var buf = List[UInt8](length=4, fill=0)
    var frame = server.recv(reactor, Span(buf))
    assert_equal(frame.byte_count, 0)
    assert_false(frame.descriptor.__bool__())
    _ = server^
    _ = listener^
    lane.shutdown()
    scratch.leave("k6_wait.sock")


# -----------------------------------------------------------------------------
# Cases: refusals pass through as libc names them
# -----------------------------------------------------------------------------


def test_binding_a_path_that_exists_is_refused() raises:
    """A second listener on a path in use is refused with EADDRINUSE; the
    first listener's file is left alone."""
    var scratch = _Scratch()
    if _bind_is_refused_here("test_binding_a_path_that_exists_is_refused"):
        scratch.leave("k6_twice.sock")
        return
    var first = UnixListener.bind("k6_twice.sock")
    var failure = String()
    try:
        _ = UnixListener.bind("k6_twice.sock")
    except e:
        failure = String(e)
    assert_equal(
        failure,
        "unix_listen('k6_twice.sock'): " + errno_text(_errno(ErrNo.EADDRINUSE)),
    )
    assert_true(exists("k6_twice.sock"))
    _ = first^
    scratch.leave("k6_twice.sock")


def test_connecting_to_a_missing_path_is_refused() raises:
    """A connection to a path where nothing listens is refused with
    ENOENT."""
    var scratch = _Scratch()
    var failure = String()
    try:
        _ = UnixStream.connect("k6_nobody.sock")
    except e:
        failure = String(e)
    assert_equal(
        failure,
        "unix_connect('k6_nobody.sock'): " + errno_text(_errno(ErrNo.ENOENT)),
    )
    scratch.leave("k6_nobody.sock")


def test_recv_into_an_empty_buffer_is_refused() raises:
    """An empty buffer is refused before any system call, and the refusal is
    raised, not taken for "would block"."""
    var rt = _blocking()
    ref reactor = rt.reactor()
    var pair = UnixStream.pair()
    var a = pair.take_first()
    var b = pair.take_second()
    var empty = List[UInt8]()
    var failure = String()
    try:
        _ = a.recv(reactor, Span(empty))
    except e:
        failure = String(e)
    assert_equal(failure, "recv_frame: the buffer is empty")
    assert_false(a.is_registered())
    _ = a^
    _ = b^


def test_send_to_a_closed_peer_is_refused() raises:
    """A send whose peer closed its end fails with EPIPE (no SIGPIPE), and
    the failure is raised, not parked on."""
    var rt = _blocking()
    ref reactor = rt.reactor()
    var pair = UnixStream.pair()
    var a = pair.take_first()
    var b = pair.take_second()
    var gone = b^
    _ = gone^
    var data = _bytes("x")
    var failure = String()
    try:
        _ = a.send(reactor, Span(data))
    except e:
        failure = String(e)
    assert_equal(
        failure,
        "send_frame: sendmsg(2) failed: " + errno_text(_errno(ErrNo.EPIPE)),
    )
    _ = a^


def test_wrapping_a_descriptor_that_is_not_open_is_refused() raises:
    """A stream or a listener made from a descriptor that is not open cannot
    be switched to non-blocking, and says so naming the descriptor."""
    var stream_failure = String()
    try:
        _ = UnixStream(OwnedFd(Int32(-1)))
    except e:
        stream_failure = String(e)
    assert_equal(
        stream_failure, "set_nonblocking: fcntl(2) failed on descriptor -1"
    )
    var listener_failure = String()
    try:
        _ = UnixListener(OwnedFd(Int32(-1)))
    except e:
        listener_failure = String(e)
    assert_equal(
        listener_failure, "set_nonblocking: fcntl(2) failed on descriptor -1"
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
