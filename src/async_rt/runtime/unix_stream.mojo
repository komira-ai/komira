# =============================================================================
# runtime/unix_stream.mojo -- AF_UNIX listeners and streams on the reactor,
# with descriptor passing
# =============================================================================
#
# `UnixListener` listens on a socket path and accepts `UnixStream`s; a
# `UnixStream` also comes from `connect` to a path, from `pair()`, or from a
# descriptor the caller already owns (one received over another stream, say).
# A stream sends and receives frames of bytes, and one descriptor may ride
# along with a frame (SCM_RIGHTS), as `libc.unix_socket` sends them.
#
# The sockets, the descriptor passing and every system call are libc's
# (`libc.unix_socket`, which holds the FFI for them): this module adds no
# foreign call. What it adds is the reactor: every socket here is switched to
# non-blocking when it is wrapped, and a send, receive or accept that would
# block registers the socket with the caller's reactor and parks on it, then
# tries again, the shape `TcpStream` and `TcpListener` have. Every socket
# wrapped here also gets SO_NOSIGPIPE (macOS), so a send to a departed peer
# raises EPIPE instead of ending the process. The registration
# is made on the first wait and kept until the socket is dropped (one
# register, then a modify when the direction changes, then one deregister).
#
# A failure other than "would block" is raised as libc names it:
# `<call>: <system call> failed: <strerror text> (errno N)`. "Would block" is
# recognised by that text, the errno form libc documents for its failures.
#
# One socket waits on one reactor: the registration made on its first wait
# belongs to that reactor, so every later call passes the same one. A wait is
# one `poll_completions(-1)` whose completions are not read: each call tries
# its system call first and parks only on "would block", so a wait that wakes
# for another socket of the same reactor just tries again, and that socket
# finds its data on its own next try. Code that reads `poll_completions`
# results on the same reactor does not mix with this.
#
# A dropped listener or stream deregisters from its reactor (on Linux; on
# macOS closing the descriptor removes it from the kqueue, as for
# `TcpStream`) and closes its descriptor. A listener leaves its socket file in place: removing the path is
# the caller's decision, as `unix_listen` leaves it.
# =============================================================================

from std.builtin.swap import swap
from std.ffi import ErrNo

from libc.errno_text import errno_text
from libc.owned_fd import OwnedFd
from libc.unix_socket import (
    ReceivedFrame,
    recv_frame,
    send_frame,
    unix_accept,
    unix_connect,
    unix_listen,
    unix_socketpair,
)

from async_rt.ops.waker_sink import WakerSink
from async_rt.reactor.completion_queue import (
    INTEREST_READ,
    INTEREST_WRITE,
    RegistrationHandle,
)
from async_rt.reactor.epoll_subsystem import epoll_ctl_del
from async_rt.reactor.reactor import Reactor
from async_rt.reactor.socket_io import set_nosigpipe
from async_rt.reactor.socket_setup import set_nonblocking


def _would_block(message: String) -> Bool:
    """True when `message` is a libc failure whose errno is EAGAIN (which is
    EWOULDBLOCK on Linux and macOS)."""
    return message.endswith(errno_text(Int(ErrNo.EAGAIN.value)))


struct _ReactorSocket(Movable):
    """A non-blocking socket and its registration with a reactor, made on
    the first wait."""

    var fd: OwnedFd
    var registration: Optional[RegistrationHandle]
    var multiplexer: Int32

    def __init__(out self, var fd: OwnedFd) raises:
        set_nonblocking(fd.raw())
        # A write to a departed peer fails with EPIPE rather than raising
        # SIGPIPE (macOS), for a descriptor the caller made as for libc's.
        _ = set_nosigpipe(fd.raw())
        self.fd = fd^
        self.registration = Optional[RegistrationHandle]()
        self.multiplexer = Int32(-1)

    def __deinit__(deinit self):
        # Deregister before the `fd` field closes the descriptor, after this
        # body.
        if self.registration and self.multiplexer >= Int32(0):
            try:
                epoll_ctl_del(self.multiplexer, self.fd.raw())
            except:
                pass
        _ = self.registration^

    def park[
        S: WakerSink & Movable & Deinitable
    ](mut self, mut reactor: Reactor[S], interest: UInt8) raises:
        """Registers for `interest` (or switches the registration to it) and
        waits on the reactor once."""
        if self.registration:
            reactor.modify(self.registration.value(), interest)
        else:
            var reg = reactor.register_long_lived(self.fd.raw(), interest)
            self.registration = Optional[RegistrationHandle](reg)
            self.multiplexer = reactor.epoll_fd()
        _ = reactor.poll_completions(timeout_us=Int32(-1))


struct UnixStream(Movable):
    """One connected AF_UNIX stream socket, non-blocking, whose waits park on
    a reactor."""

    var _socket: _ReactorSocket

    def __init__(out self, var fd: OwnedFd) raises:
        """Wraps a connected stream socket the caller owns, and makes it
        non-blocking. Raises when the descriptor cannot be switched."""
        self._socket = _ReactorSocket(fd^)

    @staticmethod
    def connect(path: String) raises -> UnixStream:
        """A stream connected to the listener at `path`. Raises as
        `unix_connect` does: ENOENT for a missing path, ECONNREFUSED for a
        socket file nobody listens on."""
        return UnixStream(unix_connect(path))

    @staticmethod
    def pair() raises -> UnixStreamPair:
        """Two streams connected to each other."""
        var sockets = unix_socketpair()
        # Each end is swapped out of the pair, which keeps an empty `OwnedFd`
        # (-1, closed by nobody) in its place: a field cannot be moved out of
        # the middle of the pair.
        var first = OwnedFd(Int32(-1))
        var second = OwnedFd(Int32(-1))
        swap(first, sockets.first)
        swap(second, sockets.second)
        return UnixStreamPair(UnixStream(first^), UnixStream(second^))

    def fd(self) -> Int32:
        """The descriptor, borrowed: the stream still owns and closes it."""
        return self._socket.fd.raw()

    def is_registered(self) -> Bool:
        """True once a wait has registered the socket with a reactor."""
        return self._socket.registration.__bool__()

    def send[
        S: WakerSink & Movable & Deinitable
    ](
        mut self,
        mut reactor: Reactor[S],
        data: Span[UInt8, _],
        descriptor: Optional[Int32] = None,
    ) raises -> Int:
        """Sends `data`, with `descriptor` riding along when one is given,
        parking on `reactor` while the socket is full. Returns the bytes sent,
        which may be fewer than `len(data)`: the descriptor travels with the
        first byte, so the caller sends the rest with no descriptor. The
        caller keeps its own descriptor.

        Raises as `send_frame` does: EPIPE when the peer closed its end, and
        before any system call for a descriptor with no bytes."""
        while True:
            try:
                return send_frame(self.fd(), data, descriptor)
            except e:
                if not _would_block(String(e)):
                    raise e^
            self._socket.park(reactor, INTEREST_WRITE)

    def recv[
        S: WakerSink & Movable & Deinitable, o: Origin[mut=True]
    ](mut self, mut reactor: Reactor[S], buffer: Span[UInt8, o]) raises -> ReceivedFrame:
        """Receives at most `len(buffer)` bytes into `buffer`, and the
        descriptor that came with them if one did, parking on `reactor` until
        something arrives. A `byte_count` of 0 is the end of the stream.

        Raises as `recv_frame` does: before any system call for an empty
        buffer, and with ETOOMANYREFS when more than one descriptor came."""
        while True:
            try:
                return recv_frame(self.fd(), buffer)
            except e:
                if not _would_block(String(e)):
                    raise e^
            self._socket.park(reactor, INTEREST_READ)


struct UnixStreamPair(Movable):
    """Two `UnixStream`s connected to each other. Each end is taken out once,
    with `take_first` and `take_second`."""

    var _first: Optional[UnixStream]
    var _second: Optional[UnixStream]

    def __init__(out self, var first: UnixStream, var second: UnixStream):
        self._first = Optional[UnixStream](first^)
        self._second = Optional[UnixStream](second^)

    def take_first(mut self) raises -> UnixStream:
        """The first end. Raises when it was already taken."""
        if not self._first:
            raise Error("UnixStreamPair.take_first: the first end was taken")
        return self._first.take()

    def take_second(mut self) raises -> UnixStream:
        """The second end. Raises when it was already taken."""
        if not self._second:
            raise Error("UnixStreamPair.take_second: the second end was taken")
        return self._second.take()


struct UnixListener(Movable):
    """A listening AF_UNIX stream socket, non-blocking, whose accept parks on
    a reactor."""

    var _socket: _ReactorSocket

    def __init__(out self, var fd: OwnedFd) raises:
        """Wraps a listening socket the caller owns (one handed over by
        another process, say), and makes it non-blocking."""
        self._socket = _ReactorSocket(fd^)

    @staticmethod
    def bind(path: String, backlog: Int = 128) raises -> UnixListener:
        """A listener on a new socket file at `path`, with room for `backlog`
        pending connections. Raises as `unix_listen` does: EADDRINUSE when a
        file is already there (it is never removed), and for an empty path or
        one too long for an AF_UNIX address."""
        return UnixListener(unix_listen(path, backlog))

    def fd(self) -> Int32:
        """The descriptor, borrowed: the listener still owns and closes it."""
        return self._socket.fd.raw()

    def is_registered(self) -> Bool:
        """True once an accept has waited and registered the socket with a
        reactor."""
        return self._socket.registration.__bool__()

    def accept[
        S: WakerSink & Movable & Deinitable
    ](mut self, mut reactor: Reactor[S]) raises -> UnixStream:
        """The next connection, parking on `reactor` until one arrives."""
        while True:
            try:
                return UnixStream(unix_accept(self.fd()))
            except e:
                if not _would_block(String(e)):
                    raise e^
            self._socket.park(reactor, INTEREST_READ)
