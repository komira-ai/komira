# =============================================================================
# rate_limit — bounded in-memory fixed-window rate limiting.
# =============================================================================
#
#   * `FixedWindow(limit, window_us)` — a budget: at most `limit` requests
#     per `window_us` microseconds, refused when built if either is below 1
#     (fixed_window.mojo).
#   * `FixedWindowLimiter(window, max_keys, max_key_bytes)` — a counter per
#     key against one budget; `allow(key, now_us)` answers whether the request
#     is inside it. A refused request is not counted and does not extend the
#     window. Ended windows are dropped, at most `max_keys` keys are held (the
#     earliest-opened window goes first) and a longer key than
#     `max_key_bytes` is refused (fixed_window.mojo).
#   * `address_key(address)` — the key a client address is counted under: an
#     IPv6 address's /64, an IPv4-mapped address's IPv4 form, anything else
#     as given (address_key.mojo).
#   * `ClientAddress(trusted_proxies)` — the client address: the transport's
#     peer, or the `X-Forwarded-For` hop the outermost operator-run proxy
#     appended (client_address.mojo).
#   * `RateLimitConfig` and `RateLimiter` — a sign-in service's budgets per
#     client address (an IPv6 address counted by its /64, an IPv4-mapped one
#     by its IPv4 address; address_key.mojo) and per address and email
#     (trimmed of ASCII whitespace and U+00A0, `A`-`Z` folded), with
#     `RateLimitConfig.defaults()` at 30 and 8 requests per 60 s
#     (limiter.mojo).
#
# The caller passes a monotonic clock's time; nothing reads a clock. The state
# is per instance: limiters in two processes count apart.
#
# Dep closure: the standard library only.
# =============================================================================

from .address_key import address_key
from .client_address import ClientAddress
from .fixed_window import FixedWindow, FixedWindowLimiter
from .limiter import RateLimitConfig, RateLimiter
