# =============================================================================
# unix_socket.mojo: AF_UNIX sockets and descriptor passing (SCM_RIGHTS).
# =============================================================================
#
# A connected pair (`unix_socketpair`), a listener on a path (`unix_listen`,
# `unix_accept`), a connection to one (`unix_connect`), and one frame sent or
# received with at most one descriptor riding along (`send_frame`,
# `recv_frame`).
#
# Every socket made here is close-on-exec, and a send on a socket whose peer
# is gone fails with EPIPE instead of raising SIGPIPE (the C shim passes
# MSG_NOSIGNAL on Linux and sets SO_NOSIGPIPE on every socket on macOS). A
# descriptor that arrives is close-on-exec and owned by the `OwnedFd` that
# carries it.
#
# A function here that takes a descriptor as an `Int32` borrows it: the
# caller keeps its owner (an `OwnedFd`, a `FileHandle`) alive across the
# call. Mojo ends a value's life at its last use, so when `owner.raw()` is
# the owner's last use the descriptor is closed before the call runs; end
# the owner's life after the call with `_ = owner^`.
#
# Every failure raises an `Error` naming the call, the system call that
# failed and its errno, as `<strerror text> (errno N)`.
#
# FFI-BOUNDARY: the `komira_*` functions are defined in
# native/komira_libc_posix.c. They take and return integers, except two: the
# NUL-terminated path of `unix_listen` and `unix_connect`, which the caller's
# `String` owns and the C side reads during the call only; and the byte
# buffers of `send_frame` and `recv_frame`, which the caller's span owns and
# the kernel reads or writes during the call only. No pointer is kept past a
# call. A descriptor the C side returns is owned by the `OwnedFd` it is
# wrapped in here, which closes it.
# =============================================================================

from std.ffi import external_call

from libc.errno_text import errno_text
from libc.owned_fd import OwnedFd


struct SocketKind(Equatable, ImplicitlyCopyable, Movable):
    """The kind of an AF_UNIX socket pair: `STREAM` (a byte stream; a
    descriptor travels with the first byte of the frame it was sent with) or
    `DATAGRAM` (each frame is one datagram, and its boundaries hold)."""

    var _datagram: Int32

    comptime STREAM = SocketKind(0)
    comptime DATAGRAM = SocketKind(1)

    def __init__(out self, datagram: Int32):
        self._datagram = datagram

    def __eq__(self, other: Self) -> Bool:
        return self._datagram == other._datagram

    def __ne__(self, other: Self) -> Bool:
        return self._datagram != other._datagram


struct SocketPair(Movable):
    """The two connected ends of `unix_socketpair`. Each end closes when it
    is dropped."""

    var first: OwnedFd
    var second: OwnedFd

    def __init__(out self, var first: OwnedFd, var second: OwnedFd):
        self.first = first^
        self.second = second^


struct ReceivedFrame(Movable):
    """What one `recv_frame` took in: `byte_count` bytes in the caller's
    buffer (0 means the peer closed its end), and the descriptor that came
    with them, if one did."""

    var byte_count: Int
    var descriptor: Optional[OwnedFd]

    def __init__(out self, byte_count: Int, var descriptor: Optional[OwnedFd]):
        self.byte_count = byte_count
        self.descriptor = descriptor^


def _high_half(packed: Int64) -> Int32:
    """The high 32 bits of a non-negative packed result of the C shim."""
    return (packed >> 32).cast[DType.int32]()


def _low_half(packed: Int64) -> Int32:
    """The low 32 bits of a non-negative packed result of the C shim."""
    return (packed & 0xFFFFFFFF).cast[DType.int32]()


def unix_socketpair(kind: SocketKind = SocketKind.STREAM) raises -> SocketPair:
    """A connected pair of AF_UNIX sockets of `kind`.

    Raises when `socketpair(2)` fails (for example, the process is out of
    descriptors), naming the errno.
    """
    var packed = external_call["komira_unix_socketpair", Int64](kind._datagram)
    if packed < 0:
        raise Error(
            "unix_socketpair: socketpair(2) failed: " + errno_text(Int(-packed))
        )
    return SocketPair(OwnedFd(_high_half(packed)), OwnedFd(_low_half(packed)))


def unix_listen(path: String, backlog: Int = 128) raises -> OwnedFd:
    """A stream socket bound to `path` and listening, with room for `backlog`
    pending connections.

    A file that already exists at `path` is refused (EADDRINUSE), never
    removed: the caller decides whether an old socket file may go. An empty
    path is refused (EINVAL), and so is a path too long for an AF_UNIX
    address (ENAMETOOLONG: 107 bytes on Linux, 103 on macOS); a relative
    path is resolved against the working directory.
    """
    var p = path
    # SAFETY: `p` owns this NUL-terminated buffer and outlives the call; the
    # C side copies the path into the address and keeps no pointer.
    var fd = external_call["komira_unix_listen", Int32](
        p.as_c_string_slice().unsafe_ptr(), Int32(backlog)
    )
    if fd < 0:
        raise Error(
            "unix_listen('" + path + "'): " + errno_text(Int(-fd))
        )
    return OwnedFd(fd)


def unix_connect(path: String) raises -> OwnedFd:
    """A stream socket connected to the listener at `path`.

    Raises naming the errno when no socket listens there (ENOENT for a
    missing path, ECONNREFUSED for a socket file nobody listens on), and for
    the empty and too-long paths `unix_listen` refuses.
    """
    var p = path
    # SAFETY: `p` owns this NUL-terminated buffer and outlives the call; the
    # C side copies the path into the address and keeps no pointer.
    var fd = external_call["komira_unix_connect", Int32](
        p.as_c_string_slice().unsafe_ptr()
    )
    if fd < 0:
        raise Error(
            "unix_connect('" + path + "'): " + errno_text(Int(-fd))
        )
    return OwnedFd(fd)


def unix_accept(listener: Int32) raises -> OwnedFd:
    """The next connection of the listening socket `listener`; blocks until
    one arrives when `listener` is blocking.

    Raises naming the errno when `listener` does not listen (EINVAL) or is
    not a socket (ENOTSOCK).
    """
    var fd = external_call["komira_unix_accept", Int32](listener)
    if fd < 0:
        raise Error("unix_accept: accept(2) failed: " + errno_text(Int(-fd)))
    return OwnedFd(fd)


def send_frame(
    sock: Int32, data: Span[UInt8, _], descriptor: Optional[Int32] = None
) raises -> Int:
    """Send `data` on `sock` in one `sendmsg(2)`, with `descriptor` as an
    SCM_RIGHTS descriptor when one is given. The caller keeps its own
    descriptor; the peer gets a new one for the same open file.

    Returns the bytes sent. On a stream socket that is non-blocking it may be
    fewer than `len(data)`; the descriptor travels with the first byte, so the
    caller sends the rest with no descriptor. A blocking socket waits for
    room.

    Raises before any system call when a descriptor comes with no bytes (a
    descriptor has to ride on at most one frame, and an empty stream frame is
    no frame at all) or the descriptor is negative; raises naming the errno
    when `sendmsg(2)` fails: EBADF for a descriptor that is not open, EPIPE
    when the peer closed its end, EAGAIN when a non-blocking socket is full.
    """
    var fd = Int32(-1)
    if descriptor:
        fd = descriptor.value()
        if fd < 0:
            raise Error(
                "send_frame: descriptor "
                + String(fd)
                + " is not a descriptor; send no descriptor instead"
            )
        if len(data) == 0:
            raise Error(
                "send_frame: a descriptor needs at least one byte to travel with"
            )
    # SAFETY: `data` borrows the caller's bytes, which its origin keeps alive
    # across the call; the kernel copies them and keeps no pointer.
    var n = external_call["komira_send_with_fd", Int64](
        sock, data.unsafe_ptr(), UInt64(len(data)), fd
    )
    if n < 0:
        raise Error("send_frame: sendmsg(2) failed: " + errno_text(Int(-n)))
    return Int(n)


def recv_frame[o: Origin[mut=True]](
    sock: Int32, buffer: Span[UInt8, o]
) raises -> ReceivedFrame:
    """Receive one frame from `sock` into `buffer`: at most `len(buffer)`
    bytes, and the descriptor that came with them, if one did. A frame sent
    with no descriptor gets none.

    A stream socket has no frame boundaries: the descriptor arrives with the
    receive that takes the first byte of the frame it was sent with, and one
    receive may take the end of one frame and the start of the next. A
    receiver that reads each frame with a buffer of exactly its length (a
    length-prefixed protocol) gets each frame's descriptor with that frame. A
    datagram socket keeps each frame whole. `byte_count` 0 means the peer
    closed its end (on a datagram socket it can also be an empty datagram).

    Raises before any system call for an empty buffer (a descriptor cannot
    arrive with no bytes). Raises naming the errno when `recvmsg(2)` fails
    (ENOTSOCK for a descriptor that is not a socket, EAGAIN when a
    non-blocking socket has nothing), and with ETOOMANYREFS when the frame
    carried more than one descriptor: every one of them is closed, and the
    frame's bytes are consumed.
    """
    if len(buffer) == 0:
        raise Error("recv_frame: the buffer is empty")
    # SAFETY: `buffer` borrows the caller's mutable bytes, which its origin
    # keeps alive across the call; the kernel writes at most `len(buffer)`
    # bytes into them and keeps no pointer.
    var packed = external_call["komira_recv_with_fd", Int64](
        sock, buffer.unsafe_ptr(), UInt64(len(buffer))
    )
    if packed < 0:
        raise Error(
            "recv_frame: recvmsg(2) failed: " + errno_text(Int(-packed))
        )
    var fd_plus_one = _high_half(packed)
    var byte_count = Int(_low_half(packed))
    if fd_plus_one == 0:
        return ReceivedFrame(byte_count, None)
    return ReceivedFrame(byte_count, OwnedFd(fd_plus_one - 1))
