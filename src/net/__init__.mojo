"""`net` -- host resolution above the socket layer.

The DNS resolver (`net.dns`): `parse_ip_literal` (IPv4 and IPv6 literal
fast path), `resolve_host` and `resolve_host_be` (IPv4 `getaddrinfo` on the
calling thread, before any reactor `connect`), and the `IpAddr` / `SockAddr`
value types. Socket addresses (`net.tcp`): `parse_sock_addr`, and
`listen_tcp` / `dial_tcp`, which bind or dial a `SockAddr` of either family.
Consumers import directly via `from net.dns import <name>` and
`from net.tcp import <name>`.

The TCP layer stays in `async_rt`; `net.tcp` picks its IPv4 or IPv6 call.
"""
