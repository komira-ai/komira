# =============================================================================
# limiter.mojo — the budgets of a sign-in service: per client address, per
#   network, per pair of client address and email, and per email.
# =============================================================================
#
# `RateLimiter` holds one `FixedWindowLimiter` (fixed_window.mojo) per budget:
#
#   * per client address — charged by `allow_address(address, now_us)`, for
#     every public route. The address comes from the transport or from the hop
#     an operator-run proxy appended (`ClientAddress`, client_address.mojo),
#     never from a value the client wrote. It is counted under `address_key`
#     (address_key.mojo): an IPv6 address by its /64, an IPv4-mapped one by
#     its IPv4 address, anything else as given. A request with no address
#     passes the empty string, so every such request shares one budget. An
#     address longer than 64 bytes is refused.
#   * per network — an IPv6 address is also charged to its /48
#     (`network_key`), so a client rotating through the /64s of one site's
#     /48 shares one budget. Other addresses have no network budget: their
#     network is the address itself.
#   * per address and email — the stricter budget for the routes that name an
#     email, charged by `allow_address_and_email(address, email_key, now_us)`
#     after the two above allowed the request. Keying it by the pair means
#     requests from other addresses never spend it, so nobody can lock a
#     person out of their account by failing from elsewhere; the per-address
#     budget bounds how many emails one address can try.
#   * per email — a slow-down across every address, charged after the pair
#     allowed the request. While the email's budget is spent, each network
#     (an IPv6 /48, any other address itself) still gets one request per
#     window for that email: the guesses against one email stay bounded, and
#     the person, whose network the guesses come from only if they share it,
#     is slowed and never locked out.
#
# `allow_address_and_email` is the one way to charge the email budgets, so the
# pair and email tables only grow with requests the address and network
# budgets allowed: one address or /48 cannot fill a table, drop its own key
# and get a fresh budget. Many of them (about `max_keys` divided by a budget's
# limit) can, and then the earliest-opened keys are dropped and start again
# from a whole budget.
#
# The email key is the email as `directory`'s `normalize_email` gives it, the
# one normalizer of the login packages, and is used byte for byte: this
# package defines no email normalization of its own. A key longer than 254
# bytes (RFC 5321's longest path) is refused.
#
# `RateLimitConfig.defaults()` is 30 requests per 60 s per address, 300 per
# network, 8 per address and email and 10 per email, with at most 100000 keys
# in each budget's table.
# =============================================================================

from .address_key import address_key, network_key
from .fixed_window import FixedWindow, FixedWindowLimiter


comptime _SECOND_US: Int64 = 1_000_000
# The longest address counted: an IPv6 address in text is at most 45 bytes,
# and a zone identifier may follow it.
comptime _MAX_ADDRESS_BYTES = 64
# The longest email key counted: RFC 5321 section 4.5.3.1.3 limits a path to
# 256 octets, angle brackets included.
comptime _MAX_EMAIL_BYTES = 254
# The longest pair key: the address's length (at most two digits), `:`, the
# address and the email key (`_pair_key`).
comptime _MAX_PAIR_BYTES = 3 + _MAX_ADDRESS_BYTES + _MAX_EMAIL_BYTES


struct RateLimitConfig(ImplicitlyCopyable, Movable):
    """The budgets per address, per network, per address and email and per
    email, and how many keys each budget's table holds at most."""

    var address: FixedWindow
    var network: FixedWindow
    var address_email: FixedWindow
    var email: FixedWindow
    var max_keys: Int

    def __init__(
        out self,
        address: FixedWindow,
        network: FixedWindow,
        address_email: FixedWindow,
        email: FixedWindow,
        max_keys: Int,
    ):
        self.address = address
        self.network = network
        self.address_email = address_email
        self.email = email
        self.max_keys = max_keys

    @staticmethod
    def defaults() raises -> RateLimitConfig:
        """Per 60 seconds: 30 requests per client address, 300 per IPv6 /48,
        8 per address and email and 10 per email; at most 100000 keys per
        budget's table."""
        return RateLimitConfig(
            address=FixedWindow(30, 60 * _SECOND_US),
            network=FixedWindow(300, 60 * _SECOND_US),
            address_email=FixedWindow(8, 60 * _SECOND_US),
            email=FixedWindow(10, 60 * _SECOND_US),
            max_keys=100_000,
        )


struct RateLimiter(Movable):
    """The per-address, per-network, per-address-and-email and per-email
    fixed-window limiters of a sign-in service, in memory."""

    var _config: RateLimitConfig
    var _address: FixedWindowLimiter
    var _network: FixedWindowLimiter
    var _address_email: FixedWindowLimiter
    var _email: FixedWindowLimiter
    # The one request per window per network and email allowed while the
    # email's budget is spent.
    var _network_email: FixedWindowLimiter

    def __init__(out self, config: RateLimitConfig) raises:
        """Raises `RateLimitError: max_keys must be at least 1`."""
        self._config = config
        var n = config.max_keys
        self._address = FixedWindowLimiter(config.address, n, _MAX_ADDRESS_BYTES)
        self._network = FixedWindowLimiter(config.network, n, _MAX_ADDRESS_BYTES)
        self._address_email = FixedWindowLimiter(
            config.address_email, n, _MAX_PAIR_BYTES
        )
        self._email = FixedWindowLimiter(config.email, n, _MAX_EMAIL_BYTES)
        self._network_email = FixedWindowLimiter(
            FixedWindow(1, config.email.window_us()), n, _MAX_PAIR_BYTES
        )

    def config(self) -> RateLimitConfig:
        """The budgets this limiter enforces."""
        return self._config

    def held_keys(self) -> Int:
        """How many keys have a counter now, over every budget's table; each
        table holds at most `config().max_keys`."""
        return (
            self._address.held_keys()
            + self._network.held_keys()
            + self._address_email.held_keys()
            + self._email.held_keys()
            + self._network_email.held_keys()
        )

    def allow_address(mut self, address: String, now_us: Int64) -> Bool:
        """Charge one request from `address` (the empty string when the
        request has none) at `now_us`, a monotonic clock's microseconds, to
        `address_key(address)` and, for an IPv6 address, to its /48. False
        when either is over its budget or the address is longer than 64
        bytes; a budget that refused the request did not count it."""
        if len(address.as_bytes()) > _MAX_ADDRESS_BYTES:
            return False
        var key = address_key(address)
        if not self._address.allow(key, now_us):
            return False
        var network = network_key(address)
        if network == key:
            return True
        return self._network.allow(network, now_us)

    def allow_address_and_email(
        mut self, address: String, email_key: String, now_us: Int64
    ) -> Bool:
        """Charge one request from `address` naming the email whose key is
        `email_key` (`directory`'s `normalize_email` of it) at `now_us`: first
        as `allow_address` does, then to the pair of `address_key(address)` and
        `email_key` (byte for byte), then to the email. Each budget is charged
        only when the ones before it allowed the request. False when the
        address or network budget refused it, the email key is longer than
        254 bytes, the pair is over its budget, or the email is over its
        budget and the network already had its one request of the window for
        that email."""
        if not self.allow_address(address, now_us):
            return False
        if len(email_key.as_bytes()) > _MAX_EMAIL_BYTES:
            return False
        if not self._address_email.allow(
            _pair_key(address_key(address), email_key), now_us
        ):
            return False
        if self._email.allow(email_key, now_us):
            return True
        return self._network_email.allow(
            _pair_key(network_key(address), email_key), now_us
        )


def _pair_key(address: String, email_key: String) -> String:
    """The address's byte length, `:`, the address and the email key: the
    length keeps two different pairs from joining into one string."""
    return String(len(address.as_bytes())) + ":" + address + email_key
