# =============================================================================
# runtime/udp_socket.mojo -- IPv4 UDP sockets on the reactor
# =============================================================================
#
# `UdpSocket` is a UDP socket bound to an address and port, optionally with
# broadcast and to one interface (the sockets of a DHCP or TFTP server); it
# sends one datagram to an endpoint and receives one with its sender.
#
# The socket and every system call are libc's (`libc.udp_socket`, which holds
# the FFI for them, and says what a bind to a named port, to port 0, with
# broadcast and to an interface does): this module adds no foreign call. What
# it adds is the reactor, as `UnixStream` does (runtime/unix_stream.mojo,
# whose `_ReactorSocket` it shares): the socket is switched to non-blocking
# when it is wrapped, and a send or receive that would block registers the
# socket with the caller's reactor and parks on it, then tries again. The
# registration is made on the first wait and kept until the socket is dropped.
# One socket waits on one reactor, and a wait is one `poll_completions(-1)`
# whose completions are not read, with the same consequences as for
# `UnixStream`.
#
# A failure other than "would block" (EAGAIN) is raised with libc's text:
# `<call>(<arguments>): <NAME> (errno N)`.
#
# A dropped socket deregisters from its reactor and closes its descriptor.
# =============================================================================

from libc.owned_fd import OwnedFd
from libc.sys_error import Errno
from libc.udp_socket import (
    ReceivedDatagram,
    UdpEndpoint,
    udp_bind,
    udp_local,
    udp_recv_from,
    udp_send_to,
)

from async_rt.ops.waker_sink import WakerSink
from async_rt.reactor.completion_queue import INTEREST_READ, INTEREST_WRITE
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.unix_stream import _ReactorSocket


struct UdpSocket(Movable):
    """One IPv4 UDP socket, non-blocking, whose waits park on a reactor."""

    var _socket: _ReactorSocket

    def __init__(out self, var fd: OwnedFd) raises:
        """Wraps a UDP socket the caller owns (one `udp_bind` made, say), and
        makes it non-blocking. Raises when the descriptor cannot be
        switched."""
        self._socket = _ReactorSocket(fd^)

    @staticmethod
    def bind(
        at: UdpEndpoint,
        broadcast: Bool = False,
        interface: Optional[String] = None,
    ) raises -> UdpSocket:
        """A socket bound to `at`, which may send to a broadcast address when
        `broadcast`, and takes only the packets of `interface` when one is
        given. Raises as `udp_bind` does: EADDRINUSE for a port another
        socket holds, ENODEV for an interface the host does not have, EINVAL
        for an interface name that cannot name one, ENOSYS on macOS for any
        interface."""
        return UdpSocket(udp_bind(at, broadcast, interface))

    def fd(self) -> Int32:
        """The descriptor, borrowed: the socket still owns and closes it."""
        return self._socket.fd.raw()

    def local(self) raises -> UdpEndpoint:
        """The address and port the socket is bound to: the port the kernel
        chose for a socket bound to port 0."""
        return udp_local(self.fd())

    def is_registered(self) -> Bool:
        """True once a wait has registered the socket with a reactor."""
        return self._socket.registration.__bool__()

    def send_to[
        S: WakerSink & Movable & Deinitable
    ](
        mut self, mut reactor: Reactor[S], data: Span[UInt8, _], to: UdpEndpoint
    ) raises -> Int:
        """Sends `data` to `to` as one datagram, parking on `reactor` while
        the socket has no room. Returns the bytes sent, all of them.

        Raises as `udp_send_to` does: EACCES for a broadcast address from a
        socket bound without `broadcast`, EMSGSIZE for more bytes than a
        datagram holds."""
        while True:
            try:
                return udp_send_to(self.fd(), data, to)
            except e:
                if not (e.errno == Errno.EAGAIN):
                    raise Error(e)
            self._socket.park(reactor, INTEREST_WRITE)

    def recv_from[
        S: WakerSink & Movable & Deinitable, o: Origin[mut=True]
    ](mut self, mut reactor: Reactor[S], buffer: Span[UInt8, o]) raises -> ReceivedDatagram:
        """Receives one datagram into `buffer`, parking on `reactor` until
        one arrives: at most `len(buffer)` bytes, the rest of a longer
        datagram dropped. The result names the sender.

        Raises as `udp_recv_from` does: ENOTSOCK for a descriptor that is no
        socket."""
        while True:
            try:
                return udp_recv_from(self.fd(), buffer)
            except e:
                if not (e.errno == Errno.EAGAIN):
                    raise Error(e)
            self._socket.park(reactor, INTEREST_READ)
