"""`ip_addr` -- IP addresses and socket addresses as values and as text.

| name | does |
|---|---|
| `IpAddr` | an IPv4 or IPv6 address with its family: `v4_be` (network byte order) or `v6` (16 bytes), `is_ipv4`, `is_ipv6`, `from_v6` (`addr.mojo`) |
| `SockAddr` | an `IpAddr` and a port in host byte order (`addr.mojo`) |
| `parse_ip_literal` | a host that is an IPv4 or IPv6 literal or a loopback alias as an `IpAddr`, `None` for a host that needs a lookup, a raise for a malformed literal (`literal.mojo`) |
| `parse_sock_addr` | `A.B.C.D:PORT` or `[IPV6]:PORT` as a `SockAddr` (`literal.mojo`) |

No function here makes a system call: a host name is `host_resolve`'s, and a
listener or a dial is `tcp_dial`'s.
"""

from .addr import IpAddr, SockAddr
from .literal import parse_ip_literal, parse_sock_addr
