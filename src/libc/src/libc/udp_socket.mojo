# =============================================================================
# udp_socket.mojo: IPv4 UDP sockets, with broadcast and a bound interface
# =============================================================================
#
# `udp_bind` makes a UDP socket bound to an address and port (`UdpEndpoint`),
# the way a DHCP or TFTP server binds its sockets:
#
# - a socket bound to a named port (not 0) gets SO_REUSEADDR, so it shares
#   that port with another socket bound to it at another address (a host's
#   own DHCP client does not stop the server); a socket bound to port 0 takes
#   the port the kernel chooses and shares it with no other socket (with
#   SO_REUSEADDR Linux could hand it a port another such socket holds, and a
#   datagram to that port would reach only one of the two);
# - `broadcast` lets it send to a broadcast address (SO_BROADCAST); without
#   it such a send is refused with EACCES;
# - `interface` makes it take only the packets of that interface
#   (SO_BINDTODEVICE, Linux only: macOS refuses it with ENOSYS). A name that
#   cannot name an interface (empty, longer than 15 bytes, which the kernel
#   would cut short and so could bind another interface, or holding a NUL
#   byte) is refused with EINVAL before any call.
#
# The socket is blocking and close-on-exec, owned by the `OwnedFd` returned;
# async_rt's `UdpSocket` makes it non-blocking and parks on its reactor.
# `udp_send_to` sends one datagram, `udp_recv_from` receives one (the rest of
# a datagram longer than the buffer is dropped, as recvfrom(2) drops it) and
# names its sender, `udp_local` says where a socket is bound.
#
# A function here that takes a descriptor as an `Int32` borrows it: the
# caller keeps its owner alive across the call (`_ = owner^` after it). Every
# failure raises a `SysError` naming the call and its arguments:
# "udp_send_to(fd 5, 127.255.255.255:9): EACCES (errno 13)".
#
# FFI-BOUNDARY: `komira_udp_bind`, `komira_udp_local`, `komira_udp_send_to`
# and `komira_udp_recv_from` are defined in native/komira_libc_datagram.c.
# They take integers (an address as its 32 bits in host order, a port), and
# buffers the calling function owns for the duration of the call: the bytes
# of the interface name with their length (a `String` local), the bytes to
# send or receive (the caller's span), and the two slots an address is
# written to (a `List` local, freed when the function returns). The C side
# keeps no pointer past the call. A descriptor it returns is owned by the
# `OwnedFd` it is wrapped in here, which closes it.
# =============================================================================

from std.ffi import external_call

from libc.owned_fd import OwnedFd
from libc.sys_error import SysError, _check_no_nul, _einval, _fd_name


comptime _IFNAME_MAX = 15
"""The longest interface name, in bytes (IFNAMSIZ less its NUL)."""


struct Ipv4Address(Equatable, ImplicitlyCopyable, Movable, Writable):
    """An IPv4 address, made from its four octets in order:
    `Ipv4Address(127, 0, 0, 1)`. It writes as `a.b.c.d`."""

    var bits: UInt32
    """The address as one number, the first octet highest: 127.0.0.1 is
    0x7F000001."""

    comptime ANY = Ipv4Address(0, 0, 0, 0)
    """0.0.0.0: a socket bound to it takes the datagrams of every address."""
    comptime LOOPBACK = Ipv4Address(127, 0, 0, 1)
    comptime BROADCAST = Ipv4Address(255, 255, 255, 255)
    """The limited broadcast address, which a DHCP server answers a client
    that has no address yet on."""

    def __init__(out self, a: UInt8, b: UInt8, c: UInt8, d: UInt8):
        self.bits = (
            (UInt32(a) << 24) | (UInt32(b) << 16) | (UInt32(c) << 8) | UInt32(d)
        )

    def __init__(out self, *, bits: UInt32):
        """The address whose number is `bits`, the first octet highest."""
        self.bits = bits

    def __eq__(self, other: Self) -> Bool:
        return self.bits == other.bits

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            Int((self.bits >> 24) & 0xFF),
            ".",
            Int((self.bits >> 16) & 0xFF),
            ".",
            Int((self.bits >> 8) & 0xFF),
            ".",
            Int(self.bits & 0xFF),
        )


struct UdpEndpoint(Equatable, ImplicitlyCopyable, Movable, Writable):
    """An IPv4 address and a UDP port. It writes as `a.b.c.d:port`."""

    var address: Ipv4Address
    var port: UInt16

    def __init__(out self, address: Ipv4Address, port: UInt16):
        self.address = address
        self.port = port

    def __eq__(self, other: Self) -> Bool:
        return self.address == other.address and self.port == other.port

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.address, ":", Int(self.port))


struct ReceivedDatagram(ImplicitlyCopyable, Movable):
    """What one `udp_recv_from` took in: `byte_count` bytes in the caller's
    buffer, from `sender`."""

    var byte_count: Int
    var sender: UdpEndpoint

    def __init__(out self, byte_count: Int, sender: UdpEndpoint):
        self.byte_count = byte_count
        self.sender = sender


def _endpoint(slots: List[Int64]) -> UdpEndpoint:
    """The endpoint the C side wrote to `slots`: the address, then the
    port, both in host order."""
    return UdpEndpoint(
        Ipv4Address(bits=UInt32(slots[0])), UInt16(Int(slots[1]))
    )


def udp_bind(
    at: UdpEndpoint, broadcast: Bool = False, interface: Optional[String] = None
) raises SysError -> OwnedFd:
    """A blocking UDP socket bound to `at`: with SO_REUSEADDR when `at.port`
    is not 0, SO_BROADCAST when `broadcast`, and on `interface` only when one
    is given (SO_BINDTODEVICE).

    Raises a `SysError` naming the endpoint, the flag and the interface:
    EADDRINUSE for a port another socket holds, EACCES for a port below 1024
    without the privilege to bind it, ENODEV for an interface the host does
    not have, EPERM where the kernel lets only CAP_NET_RAW bind to an
    interface; EINVAL before any call for an interface name that is empty,
    longer than 15 bytes or holding a NUL byte; ENOSYS on macOS for any
    interface.
    """
    var call = "udp_bind(" + String(at)
    if broadcast:
        call += ", broadcast"
    var name = String()
    if interface:
        name = interface.value()
        _check_no_nul("udp_bind", "the interface name", name)
        call += ", interface '" + name + "'"
    call += ")"
    if interface:
        if name.byte_length() == 0:
            raise SysError(call + ": the interface name is empty", _einval())
        if name.byte_length() > _IFNAME_MAX:
            raise SysError(
                call + ": the interface name is longer than 15 bytes", _einval()
            )
    # SAFETY: `name` is a local that outlives the call; the C side copies its
    # `byte_length()` bytes and keeps no pointer.
    var fd = external_call["komira_udp_bind", Int32](
        at.address.bits,
        Int32(Int(at.port)),
        Int32(1) if broadcast else Int32(0),
        name.unsafe_ptr(),
        Int64(name.byte_length()),
    )
    if fd < 0:
        raise SysError(call, -fd)
    return OwnedFd(fd)


def udp_local(fd: Int32) raises SysError -> UdpEndpoint:
    """The address and port the socket `fd` is bound to (getsockname(2)): the
    port the kernel chose for a socket bound to port 0.

    Raises a `SysError` (EBADF for a descriptor that is not open, ENOTSOCK
    for one that is no socket).
    """
    var slots = List[Int64](length=2, fill=Int64(0))
    # SAFETY: `slots` is a local of two slots that outlives the call, which
    # writes them and keeps no pointer.
    var rc = external_call["komira_udp_local", Int32](fd, slots.unsafe_ptr())
    if rc < 0:
        raise SysError("udp_local(" + _fd_name(fd) + ")", -rc)
    return _endpoint(slots)


def udp_send_to(
    fd: Int32, data: Span[UInt8, _], to: UdpEndpoint
) raises SysError -> Int:
    """Send `data` from the socket `fd` to `to` as one datagram; returns the
    bytes sent, all of them. An empty `data` is a datagram of no bytes.

    Raises a `SysError` naming the socket and `to`: EACCES for a broadcast
    address from a socket bound without `broadcast`, EAGAIN when a
    non-blocking socket has no room, EMSGSIZE for more bytes than a datagram
    holds, EBADF.
    """
    # SAFETY: `data` borrows the caller's bytes, which its origin keeps alive
    # across the call; the kernel copies them and keeps no pointer.
    var n = external_call["komira_udp_send_to", Int64](
        fd, data.unsafe_ptr(), UInt64(len(data)), to.address.bits, Int32(Int(to.port))
    )
    if n < 0:
        raise SysError(
            "udp_send_to(" + _fd_name(fd) + ", " + String(to) + ")",
            Int32(-n),
        )
    return Int(n)


def udp_recv_from[
    o: Origin[mut=True]
](fd: Int32, buffer: Span[UInt8, o]) raises SysError -> ReceivedDatagram:
    """Receive one datagram on the socket `fd` into `buffer`: at most
    `len(buffer)` bytes, the rest of a longer datagram dropped; the result
    names the sender. A blocking socket waits for a datagram.

    Raises a `SysError` naming the socket: EAGAIN when a non-blocking socket
    has nothing, EBADF, ENOTSOCK.
    """
    var slots = List[Int64](length=2, fill=Int64(0))
    # SAFETY: `buffer` borrows the caller's mutable bytes, which its origin
    # keeps alive across the call, and `slots` is a local of two slots that
    # outlives it; the kernel writes at most `len(buffer)` bytes, the C side
    # writes the two slots, and neither keeps a pointer.
    var n = external_call["komira_udp_recv_from", Int64](
        fd, buffer.unsafe_ptr(), UInt64(len(buffer)), slots.unsafe_ptr()
    )
    if n < 0:
        raise SysError("udp_recv_from(" + _fd_name(fd) + ")", Int32(-n))
    return ReceivedDatagram(Int(n), _endpoint(slots))
