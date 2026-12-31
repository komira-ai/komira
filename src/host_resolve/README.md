# host_resolve

Host names to connect targets: turn a host string and a port into the
`SockAddr`s that `async_rt`'s sockets take. An IP literal is read by
`ip_addr`'s `parse_ip_literal` and is its own target, with no lookup; any
other host is resolved by libc's `getaddrinfo` on the calling thread. The
address types are `ip_addr`'s, and a listener or a dial is `tcp_dial`'s.

- `resolve_host(host, port)` returns a literal (IPv4 or IPv6) as one target
  without a lookup; otherwise it calls `getaddrinfo` on the calling thread
  (a blocking call: never call it on a reactor thread) and returns one
  `SockAddr` per A record. It raises on a malformed literal, an unknown
  name, a lookup failure or no A record; the message of a lookup failure
  starts with its class: `DnsError[NXDOMAIN]`, `DnsError[TRANSIENT]`,
  `DnsError[RESOLVE_FAILED]` or `DnsError[NO_IPV4_RECORD]`.
- `resolve_host_be(host, port)` is the first target's IPv4 address in
  network byte order, the `ip_be` that `async_rt`'s IPv4 calls take; it
  raises on an IPv6 literal.

Names resolve to IPv4 only: no AAAA lookups, no SRV records, no caching.

## Examples

`resolve_host` on a literal returns it as the only target and does not call
`getaddrinfo`:

```mojo module
from std.testing import assert_equal
from host_resolve import resolve_host, resolve_host_be


def main() raises:
    var targets = resolve_host("198.51.100.7", 8080)
    assert_equal(len(targets), 1)
    assert_equal(targets[0].port, 8080)
    assert_equal(targets[0].ip.v4_be, 0x076433C6)
    assert_equal(resolve_host_be("127.0.0.1", 5432), 0x0100007F)
```

An IPv6 literal is a target too, but not an IPv4 address, and a malformed
literal is refused before any lookup:

```mojo module
from std.testing import assert_equal, assert_raises, assert_true
from host_resolve import resolve_host, resolve_host_be


def main() raises:
    var targets = resolve_host("[2001:db8::7]", 443)
    assert_equal(len(targets), 1)
    assert_true(targets[0].ip.is_ipv6())
    assert_equal(Int(targets[0].ip.v6[15]), 7)

    with assert_raises(contains="is an IPv6 address"):
        _ = resolve_host_be("::1", 80)
    with assert_raises(contains="malformed IPv6 literal"):
        _ = resolve_host("2001:db8::g", 443)
```
