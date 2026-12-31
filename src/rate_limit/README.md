# rate_limit

Bounded in-memory fixed-window rate limiting. The caller passes the time in microseconds of a monotonic clock
(for example `clock.now_ns() // 1000`), so nothing reads a clock and a test drives the windows directly.

- `FixedWindow(limit, window_us)` is a budget: at most `limit` requests per `window_us` microseconds. It raises
  `RateLimitError: the limit must be at least 1` or `RateLimitError: the window must be at least 1 microsecond`,
  so a budget that refuses everything or allows everything cannot be built.
- `FixedWindowLimiter(window, max_keys, max_key_bytes)` keeps a counter per key. `allow(key, now_us)` returns
  `True` and counts the request when it is inside the key's budget, and `False` otherwise. Keys are compared byte
  for byte.
- `ClientAddress(trusted_proxies)` says where a request's client address comes from, and `check` is the operator's
  startup check of that number. `address_key(address)` is the key the address is counted under, and
  `network_key(address)` the key of its network.
- `RateLimiter(config)` holds the budgets of a sign-in service: `allow_address(address, now_us)` per client
  address and per IPv6 /48, for every public request, and `allow_address_and_email(address, email_key, now_us)`,
  for a request that names an email, which charges those two and then the budgets per address and email and per
  email. `RateLimitConfig.defaults()` is, per 60 seconds, 30 requests per address, 300 per /48, 8 per address and
  email, and 10 per email.

## The window

A key's window opens at the first request that finds no open window for it, and ends `window_us` after that
request. Inside it the first `limit` requests are allowed. A refused request is not counted and does not move the
window, so a caller that keeps sending cannot keep its own window open: it gets a whole new budget when the window
that refused it ends.

```mojo module
from rate_limit import FixedWindow, FixedWindowLimiter
from std.testing import assert_equal, assert_false, assert_true


def main() raises:
    var S = Int64(1_000_000)
    var t0 = Int64(5_000) * S  # a monotonic clock's microseconds
    var limiter = FixedWindowLimiter(FixedWindow(2, 10 * S), max_keys=1000, max_key_bytes=64)
    assert_true(limiter.allow("k", t0))
    assert_true(limiter.allow("k", t0 + 1 * S))
    assert_false(limiter.allow("k", t0 + 2 * S))  # over the limit
    assert_false(limiter.allow("k", t0 + 10 * S - 1))  # refused requests did not extend the window
    assert_true(limiter.allow("k", t0 + 10 * S))  # a new window, with its whole budget
    assert_true(limiter.allow("other", t0 + 10 * S))  # every key has its own budget
    assert_equal(limiter.held_keys(), 2)
```

A fixed window counts each window apart, so a caller can send `limit` requests at the end of one window and
`limit` more at the start of the next: up to twice the limit inside one `window_us` that spans a boundary.

The limiter uses the latest instant it has been given. An earlier `now_us` counts as that latest instant, so time
never runs backwards inside the limiter; with a wall clock, a step back would hold windows open until the clock
caught up, which is why the time must come from a monotonic clock.

## Bounded memory

Keys are chosen by whoever sends the requests, so the table is bounded:

- a key longer than `max_key_bytes` is refused and never stored;
- a key whose window has ended is dropped before the next request is charged;
- at most `max_keys` keys are held. A new key that finds the table full first drops the key whose window opened
  earliest; that key's counter is lost, and it starts from a whole budget when it comes back. Dropping a key only
  gives that key a fresh budget, and filling the table takes `max_keys` requests from distinct keys in one window.

Each drop is O(1) amortized: windows all have the same length, so they end in the order they opened in.

## The client address

The per-address key must be an address the client cannot choose. Every `X-Forwarded-For` hop the client sends is
its own text; a proxy appends the address it received the request from at the right-hand end. `ClientAddress(0)`
answers the transport's peer address and never reads the header. `ClientAddress(n)`, behind `n` proxies the
operator runs, answers the `n`-th hop from the right, the one the outermost of them appended; a header with fewer
hops answers the peer. Several `X-Forwarded-For` lines are passed joined by commas, in the order received.

**Set `trusted_proxies` to exactly the number of proxies in front of the service.** A wrong number puts every
client in one bucket, so 30 requests a minute from everyone together refuse every sign-in:

- 0 behind a proxy answers the proxy's own address for every request;
- too few answers the address an inner proxy appended, again the same for every request;
- too many answers the peer, a proxy, for a request whose client sent no `X-Forwarded-For`, and a hop the client
  wrote itself for one that did, so a client that sends one chooses its own budget.

Check it at startup. Send one request from an address you know through the service's public endpoint, every proxy
on the way, and pass what the service received to `check(peer, forwarded_for, client)`. It answers the empty
string when the request is counted as `client` itself (compared as one address, so an IPv6 address may be
spelled either way, but another address of its /64 is not `client`); otherwise a sentence that says what the request is
counted as and which `trusted_proxies` would count it right (0 when `client` is the peer, otherwise the position
from the right of the right-most hop that is `client`), or that none would. Refuse to serve on a non-empty answer.

## Per address and network, per address and email, and per email

`allow_address` is charged for every public request. The address is at most 64 bytes and is counted under
`address_key(address)`. One client holds many text forms of addresses: an IPv6 network gives each subscriber at
least a /64 to rotate through, and an IPv4 address can be written as an IPv4-mapped IPv6 one. So an IPv6 address
(a `%zone` suffix dropped) is counted by its /64, written `2001:db8:0:1::/64`; an IPv4-mapped one by its IPv4 form;
and anything else (an IPv4 address, text that is not IPv6) as given. A site is commonly given a /48, whose 65536
/64s one client can also rotate through, so an IPv6 address is charged to its /48 as well, under
`network_key(address)`, written `2001:db8:1::/48`. Every other address is its own network and has no second
budget. A request without an address passes the empty string, so all such requests share one budget. A request is
refused when either budget is spent.

`allow_address_and_email` is the one call for a request that names an email. It charges, in order, the address
and its /48 as `allow_address` does, the pair of address and email, and the email; each only when the ones before
it allowed the request, so a refused request is not counted by the budgets after the one that refused it.
Charging the address first is what bounds the pair and email tables: a key there is only created by a request its
address and /48 allowed, so one address or /48 cannot name enough emails to fill a table, drop its own spent pair key
and get a fresh budget.

The pair budget is the stricter one per address. Keying it by the pair means that failures from other addresses
never spend it, so nobody can lock a person out by failing from elsewhere; the per-address budget bounds how many
emails one address can try.

The email budget is a slow-down across every address, after OWASP's advice to slow sign-in to one account rather
than lock it. While an email's budget is spent, each network (an IPv6 /48, any other address itself) still gets
one request per window for that email. So the requests against one email in a window are at most the email's
budget plus one per network: a thousand /64s of one /48 get 11 a minute at the defaults, not 8 each. And the
person is never locked out: an attacker who keeps the email's budget spent from elsewhere leaves the person's
network its one request a window, and every budget is whole again when its window ends. That one request is
shared by everyone on the network, so guesses from the person's own network (one IPv4 address behind a carrier's
NAT, or one site's /48) hold the person to the requests the guesser leaves.

The email key is the email as `directory`'s `normalize_email` gives it (ASCII whitespace trimmed, `A`-`Z` folded
to `a`-`z`), the one email normalizer of the login packages; the limiter uses it byte for byte and defines no
normalization of its own, so a caller that passes an email unnormalized gets a budget per spelling. An email key
is at most 254 bytes. A longer address or email key is refused, and a longer email key after its address was
charged. A key is only a counter key, never the stored identity. The budgets are counted apart: a request charged
to several counts once in each.

Under a flood each budget's table stays within `max_keys` keys, so `held_keys()`, the sum over the tables, stays
within that bound times the number of tables. Requests from many addresses or /48s (about `max_keys` divided by a
budget's limit of them) can still fill a table: then the earliest-opened windows are dropped, and a dropped key,
the attacker's or the person's, starts again from a whole budget.

```mojo module
from rate_limit import ClientAddress, FixedWindow, RateLimitConfig, RateLimiter, address_key, network_key
from std.testing import assert_equal, assert_false, assert_true


def main() raises:
    var now = Int64(5_000_000_000)
    var source = ClientAddress(1)  # one proxy the operator runs
    var limiter = RateLimiter(RateLimitConfig.defaults())
    assert_equal(limiter.config().address.limit(), 30)
    assert_equal(limiter.config().address_email.limit(), 8)

    for i in range(30):
        var header = "198.51.100." + String(i) + ", 192.0.2.10"  # the client wrote the first hop
        assert_true(limiter.allow_address(source.of("203.0.113.5", header), now))
    assert_false(limiter.allow_address(source.of("203.0.113.5", "203.0.113.99, 192.0.2.10"), now))

    for _ in range(8):
        assert_true(limiter.allow_address_and_email("198.51.100.7", "person@mail.example", now))
    assert_false(limiter.allow_address_and_email("198.51.100.7", "person@mail.example", now))  # the 9th
    assert_true(limiter.allow_address_and_email("198.51.100.8", "person@mail.example", now))  # another address
    assert_true(limiter.allow_address_and_email("198.51.100.9", "person@mail.example", now))  # the email's 10th
    assert_true(limiter.allow_address_and_email("198.51.100.10", "person@mail.example", now))  # the network's one
    assert_false(limiter.allow_address_and_email("198.51.100.10", "person@mail.example", now))  # slowed

    assert_equal(address_key("2001:DB8:0:1::7"), "2001:db8:0:1::/64")  # one key for the whole /64
    assert_equal(network_key("2001:DB8:1:2::7"), "2001:db8:1::/48")  # and one network for the /48
    assert_equal(address_key("::ffff:192.0.2.10"), "192.0.2.10")

    # The startup check: a request sent from 192.0.2.10 through two proxies, the inner one the peer.
    assert_equal(ClientAddress(2).check("203.0.113.6", "192.0.2.10, 203.0.113.5", "192.0.2.10"), "")
    assert_equal(
        ClientAddress(1).check("203.0.113.6", "192.0.2.10, 203.0.113.5", "192.0.2.10"),
        "trusted_proxies is 1: a request from 192.0.2.10 is counted as 203.0.113.5; set trusted_proxies to 2",
    )

    var strict = RateLimiter(
        RateLimitConfig(
            address=FixedWindow(100, 60_000_000),
            network=FixedWindow(1_000, 60_000_000),
            address_email=FixedWindow(3, 60_000_000),
            email=FixedWindow(5, 60_000_000),
            max_keys=10_000,
        )
    )
    assert_equal(strict.config().max_keys, 10_000)
    assert_equal(strict.held_keys(), 0)
```

## Each process counts apart

The state is in memory and per instance: two processes, or two limiters, each give a client its own budget. The
limiter has no lock; the owner serializes its calls, for example one limiter per serving thread. `allow`,
`allow_address`, `allow_address_and_email` and `check` cannot fail.
