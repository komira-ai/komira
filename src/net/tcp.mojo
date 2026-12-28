# =============================================================================
# net.tcp — socket addresses as text, and TCP listeners and dials by address
# =============================================================================
# `parse_sock_addr` reads the text of a listen or dial address, and
# `listen_tcp` / `dial_tcp` take a `SockAddr` of either family to
# `async_rt`'s `TcpListener.bind` / `bind_v6` and `TcpStream.connect` /
# `connect_v6`. No lookup happens here: a socket address is an IP address and
# a port, never a host name.
# =============================================================================

from async_rt.ops.waker_sink import WakerSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.tcp_stream import TcpListener, TcpStream

from .dns import _AF_INET, IpAddr, SockAddr
from .ip_text import _parse_ipv4_strict, _parse_ipv6_octets, _parse_port


def parse_sock_addr(text: String) raises -> SockAddr:
    """The socket address `text` names: `A.B.C.D:PORT` (four decimal octets
    without leading zeros) or `[IPV6]:PORT` (an RFC 4291 address in
    brackets, no zone id), with a port of 0 to 65535. This is the grammar
    Rust's `SocketAddr` parser takes; no host name, no default port.

    Raises `net: malformed socket address '<text>'` on anything else."""
    var b = text.as_bytes()
    var n = len(b)
    if n > 0 and b[0] == UInt8(ord("[")):
        var close = -1
        for i in range(1, n):
            if b[i] == UInt8(ord("]")):
                close = i
                break
        if close > 0 and close + 1 < n and b[close + 1] == UInt8(ord(":")):
            var v6 = _parse_ipv6_octets(b, 1, close)
            var port = _parse_port(b, close + 2, n)
            if v6 and port >= 0:
                return SockAddr(IpAddr.from_v6(v6.value()), UInt16(port))
    else:
        var colon = -1
        for i in range(n):
            if b[i] == UInt8(ord(":")):
                colon = i
        if colon > 0:
            var v4 = _parse_ipv4_strict(b, 0, colon)
            var port = _parse_port(b, colon + 1, n)
            if v4 >= 0 and port >= 0:
                return SockAddr(IpAddr(_AF_INET, UInt32(v4)), UInt16(port))
    raise Error("net: malformed socket address '" + text + "'")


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
