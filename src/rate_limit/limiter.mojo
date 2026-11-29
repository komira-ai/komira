# =============================================================================
# limiter.mojo — the budgets of a sign-in service: one per client address and
#   one per pair of client address and email.
# =============================================================================
#
# `RateLimiter` holds two `FixedWindowLimiter`s (fixed_window.mojo):
#
#   * per client address — `allow_address(address, now_us)`, for every public
#     route. The address comes from the transport or from the hop an
#     operator-run proxy appended (`ClientAddress`, client_address.mojo),
#     never from a value the client wrote. It is counted under
#     `address_key` (address_key.mojo): an IPv6 address by its /64, an
#     IPv4-mapped one by its IPv4 address, anything else as given. A request
#     with no address passes the empty string, so every such request shares
#     one budget. An address longer than 64 bytes is refused.
#   * per address and email — `allow_address_email(address, email_key,
#     now_us)`, the stricter budget for the routes that name an email. Keying
#     it by the pair means requests from other addresses never spend it, so
#     nobody can lock a person out of their account by failing from elsewhere;
#     the per-address budget bounds how many emails one address can try. The
#     email key is the email as `directory`'s `normalize_email` gives it, the
#     one normalizer of the login packages, and is used byte for byte: this
#     package defines no email normalization of its own. A key longer than 254
#     bytes (RFC 5321's longest path) is refused.
#
# A caller charges `allow_address` first and the pair only when the address
# was allowed. `RateLimitConfig.defaults()` is 30 requests per 60 s per
# address and 8 per 60 s per address and email, with at most 100000 keys in
# each limiter.
# =============================================================================

from .address_key import address_key
from .fixed_window import FixedWindow, FixedWindowLimiter


comptime _SECOND_US: Int64 = 1_000_000
# The longest address counted: an IPv6 address in text is at most 45 bytes,
# and a zone identifier may follow it.
comptime _MAX_ADDRESS_BYTES = 64
# The longest email key counted: RFC 5321 section 4.5.3.1.3 limits a path to
# 256 octets, angle brackets included.
comptime _MAX_EMAIL_BYTES = 254


struct RateLimitConfig(ImplicitlyCopyable, Movable):
    """The per-address and per-address-and-email budgets, and how many keys
    each limiter holds at most."""

    var address: FixedWindow
    var address_email: FixedWindow
    var max_keys: Int

    def __init__(
        out self, address: FixedWindow, address_email: FixedWindow, max_keys: Int
    ):
        self.address = address
        self.address_email = address_email
        self.max_keys = max_keys

    @staticmethod
    def defaults() raises -> RateLimitConfig:
        """30 requests per 60 seconds per client address and 8 per 60 seconds
        per address and email, at most 100000 keys per limiter."""
        return RateLimitConfig(
            address=FixedWindow(30, 60 * _SECOND_US),
            address_email=FixedWindow(8, 60 * _SECOND_US),
            max_keys=100_000,
        )


struct RateLimiter(Movable):
    """A per-address and a per-address-and-email fixed-window limiter, in
    memory."""

    var _config: RateLimitConfig
    var _address: FixedWindowLimiter
    var _address_email: FixedWindowLimiter

    def __init__(out self, config: RateLimitConfig) raises:
        """Raises `RateLimitError: max_keys must be at least 1`."""
        self._config = config
        self._address = FixedWindowLimiter(
            config.address, config.max_keys, _MAX_ADDRESS_BYTES
        )
        # The pair key is the address's length, `:`, the address and the email
        # key (`_pair_key`).
        self._address_email = FixedWindowLimiter(
            config.address_email,
            config.max_keys,
            3 + _MAX_ADDRESS_BYTES + _MAX_EMAIL_BYTES,
        )

    def config(self) -> RateLimitConfig:
        """The budgets this limiter enforces."""
        return self._config

    def allow_address(mut self, address: String, now_us: Int64) -> Bool:
        """Charge one request from `address` (the empty string when the
        request has none) at `now_us`, a monotonic clock's microseconds. False
        when the address is over its budget or longer than 64 bytes; a refused
        request is not counted. The address is counted under `address_key`."""
        if len(address.as_bytes()) > _MAX_ADDRESS_BYTES:
            return False
        return self._address.allow(address_key(address), now_us)

    def allow_address_email(
        mut self, address: String, email_key: String, now_us: Int64
    ) -> Bool:
        """Charge one request from `address` naming the email whose key is
        `email_key` (`directory`'s `normalize_email` of it) at `now_us`, keyed
        by `address_key(address)` and `email_key` byte for byte. False when
        that pair is over its budget, or the address is longer than 64 bytes or
        the email key longer than 254; a refused request is not counted."""
        if len(address.as_bytes()) > _MAX_ADDRESS_BYTES:
            return False
        if len(email_key.as_bytes()) > _MAX_EMAIL_BYTES:
            return False
        return self._address_email.allow(
            _pair_key(address_key(address), email_key), now_us
        )


def _pair_key(address: String, email_key: String) -> String:
    """The address's byte length, `:`, the address and the email key: the
    length keeps two different pairs from joining into one string."""
    return String(len(address.as_bytes())) + ":" + address + email_key

