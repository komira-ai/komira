"""`host_resolve` -- host names to connect targets.

| name | does |
|---|---|
| `resolve_host` | a host and a port as a list of `SockAddr`: an IP literal as its one target with no lookup, else one target per A record `getaddrinfo` gives (`resolve.mojo`) |
| `resolve_host_be` | the first target's IPv4 address in network byte order; raises on an IPv6 literal (`resolve.mojo`) |

`getaddrinfo` is a blocking call made on the calling thread: never call these
on a reactor thread with a host that is not a literal. Names resolve to IPv4
only. The address types are `ip_addr`'s.
"""

from .resolve import resolve_host, resolve_host_be
