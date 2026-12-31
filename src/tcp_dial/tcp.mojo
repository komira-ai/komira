# =============================================================================
# tcp_dial.tcp — TCP listeners and dials by socket address
# =============================================================================
# `listen_tcp` and `dial_tcp` take a `SockAddr` (ip_addr) of either family
# to `async_rt`'s `TcpListener.bind` / `bind_v6` and `TcpStream.connect` /
# `connect_v6`. No lookup happens here: a socket address is an IP address and
# a port, never a host name.
# =============================================================================

from async_rt.ops.waker_sink import WakerSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.tcp_stream import TcpListener, TcpStream
from ip_addr import SockAddr


def listen_tcp(addr: SockAddr, backlog: Int32) raises -> TcpListener:
    """A TCP listener bound to `addr`, IPv4 or IPv6, with `backlog`: the
    listener `TcpListener.bind` or `TcpListener.bind_v6` makes. Port 0 asks
    the kernel for a free port; `local_port()` reads it back."""
    if addr.ip.is_ipv6():
        return TcpListener.bind_v6(addr.ip.v6, addr.port, backlog)
    return TcpListener.bind(addr.ip.v4_be, addr.port, backlog)


def dial_tcp[
    S: WakerSink & Movable & Deinitable,
](
    mut reactor: Reactor[S],
    addr: SockAddr,
    connect_timeout_us: Int32 = Int32(0),
) raises -> TcpStream:
    """A TCP connection to `addr`, IPv4 or IPv6: `TcpStream.connect` or
    `TcpStream.connect_v6` on `reactor`, with their deadline
    (`connect_timeout_us`; 0 or less takes the default) and errors."""
    if addr.ip.is_ipv6():
        return TcpStream.connect_v6[S](
            reactor, addr.ip.v6, addr.port, connect_timeout_us
        )
    return TcpStream.connect[S](
        reactor, addr.ip.v4_be, addr.port, connect_timeout_us
    )
