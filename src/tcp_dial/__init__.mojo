"""`tcp_dial` -- TCP listeners and dials by socket address.

| name | does |
|---|---|
| `listen_tcp` | a `TcpListener` bound to a `SockAddr` of either family, with a backlog (`tcp.mojo`) |
| `dial_tcp` | a `TcpStream` connected to a `SockAddr` of either family on the caller's reactor, with an optional connect deadline (`tcp.mojo`) |

The TCP layer is `async_rt`'s: these pick its IPv4 or IPv6 call. A socket
address is `ip_addr`'s `SockAddr`; a host name is `host_resolve`'s to turn
into one.
"""

from .tcp import dial_tcp, listen_tcp
