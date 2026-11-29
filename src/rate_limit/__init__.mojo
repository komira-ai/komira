# =============================================================================
# rate_limit — in-memory fixed-window rate limiting.
# =============================================================================
#
#   * `FixedWindow(limit, window_us)` — a budget: at most `limit` requests
#     per `window_us` microseconds, refused when built if either is below 1
#     (fixed_window.mojo).
#   * `FixedWindowLimiter(window)` — a counter per key against one budget;
#     `allow(key, now_us)` answers whether the request is inside it. A refused
#     request is not counted and does not extend the window
#     (fixed_window.mojo).
#   * `RateLimitConfig` and `RateLimiter` — a sign-in service's two budgets,
#     per client address and per email (trimmed and ASCII-lowercased), with
#     `RateLimitConfig.defaults()` at 30 and 8 requests per 60 s
#     (limiter.mojo).
#
# The caller passes the time; nothing reads a clock. The state is per
# instance: limiters in two processes count apart.
#
# Dep closure: the standard library only.
# =============================================================================

from .fixed_window import FixedWindow, FixedWindowLimiter
from .limiter import RateLimitConfig, RateLimiter
