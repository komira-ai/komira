# rate_limit

In-memory fixed-window rate limiting, one limiter per process. The caller passes the time in microseconds, so
nothing reads a clock and a test drives the windows directly.

- `FixedWindow(limit, window_us)` is a budget: at most `limit` requests per `window_us` microseconds. It raises
  `RateLimitError: the limit must be at least 1` or `RateLimitError: the window must be at least 1 microsecond`,
  so a budget that refuses everything or allows everything cannot be built.
- `FixedWindowLimiter(window)` keeps a counter per key. `allow(key, now_us)` returns `True` and counts the request
  when it is inside the key's budget, and `False` otherwise. Keys are compared byte for byte.
- `RateLimiter(config)` holds the two budgets of a sign-in service. `allow_address(address, now_us)` counts per
  client address; `allow_email(email, now_us)` counts per email. `RateLimitConfig.defaults()` is 30 requests per
  60 seconds per address and 8 per 60 seconds per email.

## The window

A key's window opens at the first request that finds no open window for it, and ends `window_us` after that
request. Inside it the first `limit` requests are allowed. A refused request is not counted and does not move the
window, so a caller that keeps sending cannot keep its own window open: it gets a whole new budget when the window
that refused it ends.

```mojo
from rate_limit import FixedWindow, FixedWindowLimiter
from std.testing import assert_false, assert_true

var S = Int64(1_000_000)
var t0 = Int64(1_800_000_000) * S
var limiter = FixedWindowLimiter(FixedWindow(2, 10 * S))
assert_true(limiter.allow("k", t0))
assert_true(limiter.allow("k", t0 + 1 * S))
assert_false(limiter.allow("k", t0 + 2 * S))  # over the limit
assert_false(limiter.allow("k", t0 + 10 * S - 1))  # refused requests did not extend the window
assert_true(limiter.allow("k", t0 + 10 * S))  # a new window, with its whole budget
assert_true(limiter.allow("other", t0))  # every key has its own budget
```

A time before the window's start (a wall clock stepped back) counts inside the open window. The limiter keeps
one counter per key it has seen and drops none, and limiters in two processes count apart.

## Per address and per email

The client address is the caller's to find, for example the first hop of `X-Forwarded-For`. It is the key as
given; a request without an address passes the empty string, so all such requests share one budget.

The per-email key is the email with leading and trailing spaces and tabs removed and `A`-`Z` folded to `a`-`z`,
so casing and padding do not buy a second budget. Nothing else changes: other whitespace stays, and letters
outside ASCII are not folded. The key is only a counter key, never the stored identity. The two budgets are
counted apart: a request charged to both counts once in each.

```mojo
from rate_limit import FixedWindow, RateLimitConfig, RateLimiter
from std.testing import assert_equal, assert_false, assert_true

var now = Int64(1_800_000_000_000_000)
var limiter = RateLimiter(RateLimitConfig.defaults())
assert_equal(limiter.config().address.limit(), 30)
assert_equal(limiter.config().email.limit(), 8)

for _ in range(30):
    assert_true(limiter.allow_address("192.0.2.10", now))
assert_false(limiter.allow_address("192.0.2.10", now))  # the 31st
assert_true(limiter.allow_address("", now))  # no address: one shared budget

for _ in range(8):
    assert_true(limiter.allow_email("Person@Mail.example", now))
assert_false(limiter.allow_email(" person@mail.example\t", now))  # the same budget

var strict = RateLimiter(
    RateLimitConfig(
        address=FixedWindow(100, 60_000_000), email=FixedWindow(3, 60_000_000)
    )
)
assert_equal(strict.config().email.limit(), 3)
```

The limiter has no lock: the owner serializes its calls, for example one limiter per serving thread. `allow`,
`allow_address` and `allow_email` cannot fail.
