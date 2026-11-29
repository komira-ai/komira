# rate_limit

Bounded in-memory fixed-window rate limiting. The caller passes the time in microseconds of a monotonic clock
(for example `clock.now_ns() // 1000`), so nothing reads a clock and a test drives the windows directly.

- `FixedWindow(limit, window_us)` is a budget: at most `limit` requests per `window_us` microseconds. It raises
  `RateLimitError: the limit must be at least 1` or `RateLimitError: the window must be at least 1 microsecond`,
  so a budget that refuses everything or allows everything cannot be built.
- `FixedWindowLimiter(window, max_keys, max_key_bytes)` keeps a counter per key. `allow(key, now_us)` returns
  `True` and counts the request when it is inside the key's budget, and `False` otherwise. Keys are compared byte
  for byte.
- `ClientAddress(trusted_proxies)` says where a request's client address comes from, and `address_key(address)`
  is the key it is counted under.
- `RateLimiter(config)` holds the budgets of a sign-in service: `allow_address(address, now_us)` per client
  address, and `allow_address_email(address, email_key, now_us)` per address and email. `RateLimitConfig.defaults()`
  is 30 requests per 60 seconds per address and 8 per 60 seconds per address and email.

## The window

A key's window opens at the first request that finds no open window for it, and ends `window_us` after that
request. Inside it the first `limit` requests are allowed. A refused request is not counted and does not move the
window, so a caller that keeps sending cannot keep its own window open: it gets a whole new budget when the window
that refused it ends.

```mojo
from rate_limit import FixedWindow, FixedWindowLimiter
from std.testing import assert_equal, assert_false, assert_true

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

## Per address, and per address and email

`allow_address` is charged for every public request. `allow_address_email` is the stricter budget for the
requests that name an email, charged after `allow_address` allowed the request. Keying it by the pair means that
failures from other addresses never spend it, so nobody can lock a person out by failing from elsewhere; the
per-address budget bounds how many emails one address can try.

The address is at most 64 bytes and is counted under `address_key(address)`. One client holds many text forms of
addresses: an IPv6 network gives each subscriber at least a /64 to rotate through, and an IPv4 address can be
written as an IPv4-mapped IPv6 one. So an IPv6 address (a `%zone` suffix dropped) is counted by its /64, written
`2001:db8:0:1::/64`; an IPv4-mapped one by its IPv4 form; and anything else (an IPv4 address, text that is not
IPv6) as given. A request without an address passes the empty string, so all such requests share one budget.
The email key is the email as `directory`'s `normalize_email` gives it (ASCII whitespace trimmed, `A`-`Z` folded
to `a`-`z`), the one email normalizer of the login packages; the limiter uses it byte for byte and defines no
normalization of its own, so a caller that passes an email unnormalized gets a budget per spelling. An email key
is at most 254 bytes. A longer address or email key is refused. The key is only a counter key, never
the stored identity. The budgets are counted apart: a request charged to both counts once in each.

```mojo
from rate_limit import ClientAddress, FixedWindow, RateLimitConfig, RateLimiter, address_key
from std.testing import assert_equal, assert_false, assert_true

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
    assert_true(limiter.allow_address_email("198.51.100.7", "person@mail.example", now))
assert_false(limiter.allow_address_email("198.51.100.7", "person@mail.example", now))  # the 9th
assert_true(limiter.allow_address_email("198.51.100.8", "person@mail.example", now))  # another address

assert_equal(address_key("2001:DB8:0:1::7"), "2001:db8:0:1::/64")  # one key for the whole /64
assert_equal(address_key("::ffff:192.0.2.10"), "192.0.2.10")

var strict = RateLimiter(
    RateLimitConfig(
        address=FixedWindow(100, 60_000_000),
        address_email=FixedWindow(3, 60_000_000),
        max_keys=10_000,
    )
)
assert_equal(strict.config().max_keys, 10_000)
```

## Each process counts apart

The state is in memory and per instance: two processes, or two limiters, each give a client its own budget. The
limiter has no lock; the owner serializes its calls, for example one limiter per serving thread. `allow`,
`allow_address` and `allow_address_email` cannot fail.
