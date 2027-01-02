# =============================================================================
# test_wrapped_socket_departed_peer.mojo
# =============================================================================
#
# A socket the caller made itself and handed to `TcpStream` or `UnixStream`
# is written to after its peer has closed: the write fails with EPIPE and the
# process lives, on Linux and on macOS. Linux has `MSG_NOSIGNAL` on every
# send; macOS has no such flag, so there the guard is SO_NOSIGPIPE on the
# socket, and every wrap sets it (`set_nosigpipe`). The descriptors here come
# from plain `socket`, `accept` and `socketpair` calls, which set nothing, so
# only the wrap can have set it.
#
# SIGPIPE is set back to its default (end the process) at the start of each
# case, so a case passes only when the write itself raises no signal.
# =============================================================================

from std.ffi import ErrNo, external_call, get_errno
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_true

from libc.errno_text import errno_text
from libc.owned_fd import OwnedFd

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_MOCK, Reactor
from async_rt.reactor.socket_io import TRY_IO_ERROR, set_nosigpipe, try_io_write
from async_rt.runtime.tcp_stream import TcpStream
from async_rt.runtime.unix_stream import UnixStream

comptime _AF_UNIX: Int32 = Int32(1)
comptime _AF_INET: Int32 = Int32(2)
comptime _SOCK_STREAM: Int32 = Int32(1)
comptime _SIGPIPE: Int32 = Int32(13)
comptime _SIG_DFL: Int64 = Int64(0)
comptime _SOL_SOCKET_LINUX: Int32 = Int32(1)
comptime _SOL_SOCKET_MACOS: Int32 = Int32(0xFFFF)
comptime _SO_LINGER_LINUX: Int32 = Int32(13)
comptime _SO_LINGER_MACOS: Int32 = Int32(0x80)


def _sol_socket() -> Int32:
    comptime if CompilationTarget.is_linux():
        return _SOL_SOCKET_LINUX
    return _SOL_SOCKET_MACOS


def _so_linger() -> Int32:
    comptime if CompilationTarget.is_linux():
        return _SO_LINGER_LINUX
    return _SO_LINGER_MACOS


def _epipe() -> Int64:
    return Int64(Int(ErrNo.EPIPE.value))


def _default_sigpipe():
    """SIGPIPE back to its default disposition, which ends the process."""
    # FFI-BOUNDARY: signal(2) takes an int and SIG_DFL, the integer 0 in the
    # handler slot. No pointer crosses.
    _ = external_call["signal", Int64](_SIGPIPE, _SIG_DFL)


def _close(fd: Int32):
    if fd >= Int32(0):
        _ = external_call["close", Int32](fd)


def _socketpair() raises -> Array[Int32, 2]:
    var pair = Array[Int32, 2](fill=Int32(-1))
    # SAFETY: `pair` is a stack local that outlives the call; socketpair(2)
    # writes two ints into it and keeps nothing.
    var rc = external_call["socketpair", Int32](
        _AF_UNIX, _SOCK_STREAM, Int32(0), pair.unsafe_ptr()
    )
    if rc < Int32(0):
        raise Error("socketpair(AF_UNIX, SOCK_STREAM) failed")
    return pair^


def _loopback_addr(port: UInt16) -> Array[UInt8, 16]:
    """A sockaddr_in for 127.0.0.1:`port`. macOS opens it with a length
    byte and a one-byte family; Linux with a two-byte family."""
    var a = Array[UInt8, 16](fill=UInt8(0))
    comptime if CompilationTarget.is_macos():
        a[0] = UInt8(16)
        a[1] = UInt8(_AF_INET)
    else:
        a[0] = UInt8(_AF_INET)
    a[2] = UInt8((Int(port) >> 8) & 0xFF)
    a[3] = UInt8(Int(port) & 0xFF)
    a[4] = UInt8(127)
    a[7] = UInt8(1)
    return a^


struct _TcpPair(Movable):
    """A loopback TCP connection made with plain system calls: the client's
    descriptor and the accepted one, both blocking."""

    var client: Int32
    var server: Int32

    def __init__(out self) raises:
        var listener = external_call["socket", Int32](
            _AF_INET, _SOCK_STREAM, Int32(0)
        )
        if listener < Int32(0):
            raise Error("socket() failed")
        var addr = _loopback_addr(UInt16(0))
        # SAFETY: `addr`, `bound` and `size` are stack locals that outlive
        # each call; the kernel reads or writes at most 16 bytes of an address
        # and one length, and keeps no pointer.
        if external_call["bind", Int32](
            listener, addr.unsafe_ptr(), UInt32(16)
        ) < Int32(0) or external_call["listen", Int32](
            listener, Int32(1)
        ) < Int32(0):
            _close(listener)
            raise Error("bind() or listen() on loopback failed")
        var bound = Array[UInt8, 16](fill=UInt8(0))
        var size = Array[UInt32, 1](fill=UInt32(16))
        if external_call["getsockname", Int32](
            listener, bound.unsafe_ptr(), size.unsafe_ptr()
        ) < Int32(0):
            _close(listener)
            raise Error("getsockname() failed")
        var port = UInt16((Int(bound[2]) << 8) | Int(bound[3]))
        self.client = external_call["socket", Int32](
            _AF_INET, _SOCK_STREAM, Int32(0)
        )
        var to = _loopback_addr(port)
        if self.client < Int32(0) or external_call["connect", Int32](
            self.client, to.unsafe_ptr(), UInt32(16)
        ) < Int32(0):
            _close(self.client)
            _close(listener)
            raise Error("connect() to the loopback listener failed")
        # A blocking accept: the connection is already queued.
        size[0] = UInt32(16)
        self.server = external_call["accept", Int32](
            listener, bound.unsafe_ptr(), size.unsafe_ptr()
        )
        _close(listener)
        if self.server < Int32(0):
            _close(self.client)
            raise Error("accept() failed")


def _abort_on_close(fd: Int32) raises:
    """SO_LINGER {on, 0 seconds} on `fd`: its close sends RST, not FIN."""
    var linger = Array[Int32, 2](fill=Int32(0))
    linger[0] = Int32(1)
    # SAFETY: `linger` is a stack local that outlives the call; setsockopt(2)
    # reads its 8 bytes (struct linger: int l_onoff, int l_linger, on both
    # platforms) and keeps no pointer.
    if external_call["setsockopt", Int32](
        fd, _sol_socket(), _so_linger(), linger.unsafe_ptr(), UInt32(8)
    ) < Int32(0):
        raise Error("setsockopt(SO_LINGER) failed")


def _wait_for_reset(fd: Int32) raises:
    """Blocks on `recv` of the blocking socket `fd` until the peer's reset
    is in: the peer sent no byte and no FIN, so `recv` returns only once the
    RST has failed the connection, with ECONNRESET."""
    var byte = Array[UInt8, 1](fill=UInt8(0))
    # SAFETY: `byte` is a stack local that outlives the call; recv(2) writes
    # at most its one byte and keeps no pointer.
    var got = external_call["recv", Int64](
        fd, byte.unsafe_ptr(), UInt64(1), Int32(0)
    )
    var err = Int(get_errno().value)
    assert_equal(got, Int64(-1), "recv() after the peer's reset")
    assert_equal(err, Int(ErrNo.ECONNRESET.value))


def test_a_tcp_stream_over_an_accepted_socket_survives_a_departed_peer() raises:
    """The client of an accepted loopback connection departs with a reset
    (SO_LINGER of zero, so its close sends RST and no FIN). Once the reset is
    in (a blocking `recv` on the accepted socket fails with ECONNRESET), a
    write fails with EPIPE, and the process lives through it."""
    _default_sigpipe()
    var tcp = _TcpPair()
    # Wrapped while the connection is up, as a caller wraps an accepted fd:
    # the wrap is what sets SO_NOSIGPIPE on macOS.
    var stream = TcpStream(tcp.server)
    _abort_on_close(tcp.client)
    _close(tcp.client)
    _wait_for_reset(stream.fd())
    _ = external_call["komira_fcntl_set_nonblock", Int32](stream.fd())
    var payload = Array[UInt8, 64](fill=UInt8(0x5A))
    var r = try_io_write(stream.fd(), Span[UInt8](payload))
    assert_equal(Int(r.state()), Int(TRY_IO_ERROR))
    assert_equal(r.value(), _epipe())
    _ = stream^


def test_a_tcp_stream_over_a_socketpair_end_fails_with_epipe() raises:
    """A Unix stream socket handed to `TcpStream` (the shape of a server
    test's connection) whose peer closed: the first write fails with EPIPE."""
    _default_sigpipe()
    var pair = _socketpair()
    var stream = TcpStream(pair[0])
    _close(pair[1])
    var payload = Array[UInt8, 4](fill=UInt8(0xFF))
    var r = try_io_write(stream.fd(), Span[UInt8](payload))
    assert_equal(Int(r.state()), Int(TRY_IO_ERROR))
    assert_equal(r.value(), _epipe())
    _ = stream^


def test_a_unix_stream_over_a_socketpair_end_raises_epipe() raises:
    """A socketpair end the caller made, handed to `UnixStream`, whose peer
    closed: `send` raises the EPIPE failure libc names, and the process
    lives."""
    _default_sigpipe()
    var pair = _socketpair()
    var stream = UnixStream(OwnedFd(pair[0]))
    _close(pair[1])
    var reactor = Reactor[NoopSink](
        NoopSink(_placeholder=UInt8(0)), BACKEND_MOCK
    )
    var data = List[UInt8](length=4, fill=UInt8(0x41))
    var failure = String()
    try:
        _ = stream.send(reactor, Span(data))
    except e:
        failure = String(e)
    assert_true(
        failure.endswith(errno_text(Int(ErrNo.EPIPE.value))),
        "send to a departed peer: " + failure,
    )
    _ = stream^


def test_set_nosigpipe_holds_on_a_socket_and_refuses_a_bad_descriptor() raises:
    """`set_nosigpipe` succeeds on a socket everywhere. On macOS, where it
    sets SO_NOSIGPIPE, it reports False for a descriptor that is no socket;
    on Linux it sets nothing and is always True."""
    var pair = _socketpair()
    assert_true(set_nosigpipe(pair[0]))
    comptime if CompilationTarget.is_macos():
        assert_equal(set_nosigpipe(Int32(-1)), False)
    else:
        assert_equal(set_nosigpipe(Int32(-1)), True)
    _close(pair[0])
    _close(pair[1])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
