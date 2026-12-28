# =============================================================================
# unix_datagram.mojo: one datagram to an AF_UNIX datagram socket
# =============================================================================
#
# `unix_datagram_send` sends one datagram to the socket at a `UnixAddress`,
# the way a service tells systemd it is ready (`READY=1` to the socket systemd
# names): from a new unbound socket, closed at once, that never waits. A
# receiver whose queue is full answers EAGAIN, so a notice cannot hang the
# start that sends it. `unix_datagram_bind` makes the socket that receives
# such datagrams (a blocking one, read with `recv_frame` of
# `libc.unix_socket`).
#
# An address is a path, or on Linux an abstract name (systemd writes one as
# `@name`; the name lives in the network namespace, not the file system).
# macOS has no abstract names and refuses them with ENOSYS. An empty address
# is refused with EINVAL, one too long for an AF_UNIX address with
# ENAMETOOLONG (a path holds at most 107 bytes on Linux and 103 on macOS),
# and a path holding a NUL byte, which C would read as its end, with EINVAL
# before any call.
#
# Every socket made here is close-on-exec, and a send to a peer that is gone
# fails rather than raising SIGPIPE. Every failure raises a `SysError` naming
# the call and the address: "unix_datagram_send('/run/notify'): ENOENT
# (errno 2)".
#
# FFI-BOUNDARY: `komira_unix_dgram_bind` and `komira_unix_dgram_send` are
# defined in native/komira_libc_datagram.c. They take the bytes of the name
# with their length (a `String` the calling function holds), a flag, and for
# a send the bytes to send (the caller's span); the C side copies the name
# into the address and the kernel copies the bytes during the call, and
# neither keeps a pointer. The socket a send makes is closed by the C side
# before it returns; a descriptor a bind returns is owned by the `OwnedFd` it
# is wrapped in here, which closes it.
# =============================================================================

from std.ffi import external_call

from libc.owned_fd import OwnedFd
from libc.sys_error import SysError, _check_no_nul


struct UnixAddress(Copyable, Equatable, Movable, Writable):
    """The address of an AF_UNIX socket: a path (`UnixAddress.path`), or an
    abstract name (`UnixAddress.abstract_name`, Linux only). It writes as
    `'path'` or `'@name'`."""

    var name: String
    """The path, or the abstract name without its `@`."""
    var abstract: Bool
    """True for an abstract name."""

    def __init__(out self, name: String, abstract: Bool):
        self.name = name
        self.abstract = abstract

    @staticmethod
    def path(path: String) -> UnixAddress:
        """The socket file at `path`, relative to the working directory
        unless it starts with `/`."""
        return UnixAddress(path, False)

    @staticmethod
    def abstract_name(name: String) -> UnixAddress:
        """The abstract name `name` (what systemd writes as `@name`), which
        may hold any byte."""
        return UnixAddress(name, True)

    def __eq__(self, other: Self) -> Bool:
        return self.abstract == other.abstract and self.name == other.name

    def write_to(self, mut writer: Some[Writer]):
        if self.abstract:
            writer.write("'@", self.name, "'")
        else:
            writer.write("'", self.name, "'")


def _checked(call: String, address: UnixAddress) raises SysError -> String:
    """`<call>(<address>)`, after refusing a path that holds a NUL byte."""
    if not address.abstract:
        _check_no_nul(call, "the path", address.name)
    return call + "(" + String(address) + ")"


def unix_datagram_bind(address: UnixAddress) raises SysError -> OwnedFd:
    """A blocking AF_UNIX datagram socket bound to `address`, to read the
    datagrams sent there with `recv_frame`.

    A file already at the path is refused (EADDRINUSE), never removed: the
    caller decides whether an old socket file may go. Raises a `SysError`
    naming the address, also for the addresses this module refuses (above).
    """
    var call = _checked("unix_datagram_bind", address)
    var name = address.name
    # SAFETY: `name` is a local that outlives the call; the C side copies its
    # `byte_length()` bytes into the address and keeps no pointer.
    var fd = external_call["komira_unix_dgram_bind", Int32](
        name.unsafe_ptr(),
        UInt64(name.byte_length()),
        Int32(1) if address.abstract else Int32(0),
    )
    if fd < 0:
        raise SysError(call, -fd)
    return OwnedFd(fd)


def unix_datagram_send(
    address: UnixAddress, data: Span[UInt8, _]
) raises SysError -> Int:
    """Send `data` as one datagram to the socket at `address`, without
    waiting; returns the bytes sent, all of them.

    Raises a `SysError` naming the address: ENOENT for a path where no file
    is; ECONNREFUSED for a file no socket is bound to on Linux, where macOS
    answers ENOTSOCK for a file that is no socket; EAGAIN when the
    receiver's queue is full (ENOBUFS on macOS); and the refusals of the
    addresses this module refuses (above).
    """
    var call = _checked("unix_datagram_send", address)
    var name = address.name
    # SAFETY: `name` is a local and `data` borrows the caller's bytes, both
    # alive across the call; the C side copies the name into the address and
    # the kernel copies the bytes, and neither keeps a pointer.
    var n = external_call["komira_unix_dgram_send", Int64](
        name.unsafe_ptr(),
        UInt64(name.byte_length()),
        Int32(1) if address.abstract else Int32(0),
        data.unsafe_ptr(),
        UInt64(len(data)),
    )
    if n < 0:
        raise SysError(call, Int32(-n))
    return Int(n)
