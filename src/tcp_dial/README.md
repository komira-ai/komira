# tcp_dial

TCP listeners and dials by socket address: bind or dial an `ip_addr`
`SockAddr` of either family. The TCP layer is `async_rt`'s; this package only
picks its IPv4 or IPv6 call, so a caller that holds a `SockAddr` (read from
text by `ip_addr`'s `parse_sock_addr`, or resolved from a host name by
`host_resolve`) never branches on the family itself. No lookup happens here:
a socket address is an IP address and a port, never a host name.

- `listen_tcp(addr, backlog)` is a `TcpListener` bound to `addr` through
  `async_rt`'s `TcpListener.bind` (IPv4) or `bind_v6` (IPv6), with
  `backlog`. Port 0 asks the kernel for a free port; `local_port()` reads
  it back.
- `dial_tcp[S](reactor, addr, connect_timeout_us)` is a `TcpStream`
  connected to `addr` on the caller's reactor, through `TcpStream.connect`
  or `connect_v6`, with their deadline (`connect_timeout_us`; 0 or less,
  the default, takes theirs) and their errors.

## Examples

A socket address in text, bound and dialled on IPv6 loopback:

```mojo module
from std.testing import assert_true
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from ip_addr import SockAddr, parse_sock_addr
from tcp_dial import dial_tcp, listen_tcp


def main() raises:
    var at = parse_sock_addr("[::1]:0")
    assert_true(at.ip.is_ipv6())

    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var listener = listen_tcp(at, backlog=Int32(1))
    assert_true(listener.local_port() > UInt16(0))
    var client = dial_tcp[NoopSink](reactor, SockAddr(at.ip, listener.local_port()))
    var server = listener.accept[NoopSink](reactor)
    _ = server^
    _ = client^
    _ = listener^
    _ = rt^
```
