# =============================================================================
# limiter.mojo — the two budgets of a sign-in service: one per client address
#   and one per email address.
# =============================================================================
#
# `RateLimiter` holds two `FixedWindowLimiter`s (fixed_window.mojo):
#
#   * per client address — `allow_address(address, now_us)`. The address is
#     the caller's to find (for example the first hop of `X-Forwarded-For`)
#     and is the key byte for byte. A request with no address passes the
#     empty string, so every such request shares one budget.
#   * per email — `allow_email(email, now_us)`, the stricter budget. The key
#     is the email with leading and trailing spaces and tabs trimmed and
#     `A`-`Z` folded to `a`-`z`, so neither casing nor padding buys a second
#     budget. Nothing else is changed: other whitespace stays, and letters
#     outside ASCII are not folded. The key is only a counter key; it is
#     never the stored identity.
#
# The two budgets are counted apart: a request charged to both counts once in
# each. `RateLimitConfig.defaults()` is 30 requests per 60 s per address and 8
# per 60 s per email.
# =============================================================================

from .fixed_window import FixedWindow, FixedWindowLimiter


comptime _SECOND_US: Int64 = 1_000_000


struct RateLimitConfig(ImplicitlyCopyable, Movable):
    """The per-address and per-email budgets."""

    var address: FixedWindow
    var email: FixedWindow

    def __init__(out self, address: FixedWindow, email: FixedWindow):
        self.address = address
        self.email = email

    @staticmethod
    def defaults() raises -> RateLimitConfig:
        """30 requests per 60 seconds per client address and 8 per 60 seconds
        per email: a person signs up once and signs in a few times, and an
        automated guesser is held to a few guesses a minute per account."""
        return RateLimitConfig(
            address=FixedWindow(30, 60 * _SECOND_US),
            email=FixedWindow(8, 60 * _SECOND_US),
        )


struct RateLimiter(Movable):
    """A per-address and a per-email fixed-window limiter, in memory."""

    var _config: RateLimitConfig
    var _address: FixedWindowLimiter
    var _email: FixedWindowLimiter

    def __init__(out self, config: RateLimitConfig):
        self._config = config
        self._address = FixedWindowLimiter(config.address)
        self._email = FixedWindowLimiter(config.email)

    def config(self) -> RateLimitConfig:
        """The budgets this limiter enforces."""
        return self._config

    def allow_address(mut self, address: String, now_us: Int64) -> Bool:
        """Charge one request from `address` (the empty string when the
        request has none) at `now_us`. False when the address is over its
        budget; a refused request is not counted."""
        return self._address.allow(address, now_us)

    def allow_email(mut self, email: String, now_us: Int64) -> Bool:
        """Charge one request naming `email` at `now_us`, keyed by the
        trimmed, ASCII-lowercased email. False when that email is over its
        budget; a refused request is not counted."""
        return self._email.allow(_email_key(email), now_us)


def _is_trimmed(b: UInt8) -> Bool:
    # A space or a tab.
    return b == UInt8(32) or b == UInt8(9)


def _email_key(email: String) -> String:
    """`email` without leading and trailing spaces and tabs, with `A`-`Z`
    folded to `a`-`z`."""
    var b = email.as_bytes()
    var lo = 0
    var hi = len(b)
    while lo < hi and _is_trimmed(b[lo]):
        lo += 1
    while hi > lo and _is_trimmed(b[hi - 1]):
        hi -= 1
    var out = List[UInt8](capacity=hi - lo)
    for i in range(lo, hi):
        var c = b[i]
        if c >= UInt8(65) and c <= UInt8(90):
            c += UInt8(32)
        out.append(c)
    # `out` is valid UTF-8: it is `email` (a String, so valid UTF-8) cut at
    # ASCII bytes, with ASCII letters replaced by ASCII letters; no byte of a
    # multi-byte sequence is touched.
    return String(unsafe_from_utf8=out^)
