# =============================================================================
# test_rate_limiter.mojo — the budgets of `RateLimiter`: at their defaults,
#   per 60 s, 30 per address, 300 per IPv6 /48, 8 per address and email and 10
#   per email, with one request per network per window once the email's are
#   spent; and its tables kept bounded under a flood.
# =============================================================================
#
# Every test passes the time itself; none reads a clock. Addresses are from
# the documentation ranges (RFC 5737, RFC 3849) and emails from `.example`.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from directory import normalize_email
from rate_limit import FixedWindow, RateLimitConfig, RateLimiter


comptime _T0: Int64 = 1_800_000_000_000_000
comptime _S: Int64 = 1_000_000


def _repeat(s: String, n: Int) -> String:
    var out = String("")
    for _ in range(n):
        out += s
    return out^


def _defaults() raises -> RateLimiter:
    return RateLimiter(RateLimitConfig.defaults())


def _config(
    address: Int, pair: Int, email: Int, max_keys: Int
) raises -> RateLimitConfig:
    """The given budgets per minute, and a network budget of 1000."""
    return RateLimitConfig(
        address=FixedWindow(address, 60 * _S),
        network=FixedWindow(1000, 60 * _S),
        address_email=FixedWindow(pair, 60 * _S),
        email=FixedWindow(email, 60 * _S),
        max_keys=max_keys,
    )


def _pairs_of_one() raises -> RateLimiter:
    """One request per minute per pair; the other budgets out of reach."""
    return RateLimiter(_config(100, 1, 100, 100))


def test_defaults_per_minute() raises:
    var config = _defaults().config()
    assert_equal(config.address.limit(), 30)
    assert_equal(config.address.window_us(), 60 * _S)
    assert_equal(config.network.limit(), 300)
    assert_equal(config.network.window_us(), 60 * _S)
    assert_equal(config.address_email.limit(), 8)
    assert_equal(config.address_email.window_us(), 60 * _S)
    assert_equal(config.email.limit(), 10)
    assert_equal(config.email.window_us(), 60 * _S)
    assert_equal(config.max_keys, 100_000)


def test_config_holds_the_budgets_it_was_given() raises:
    var config = RateLimitConfig(
        address=FixedWindow(5, 7 * _S),
        network=FixedWindow(6, 11 * _S),
        address_email=FixedWindow(2, 3 * _S),
        email=FixedWindow(4, 13 * _S),
        max_keys=9,
    )
    var limiter = RateLimiter(config)
    assert_equal(limiter.config().address.limit(), 5)
    assert_equal(limiter.config().address.window_us(), 7 * _S)
    assert_equal(limiter.config().network.limit(), 6)
    assert_equal(limiter.config().network.window_us(), 11 * _S)
    assert_equal(limiter.config().address_email.limit(), 2)
    assert_equal(limiter.config().address_email.window_us(), 3 * _S)
    assert_equal(limiter.config().email.limit(), 4)
    assert_equal(limiter.config().email.window_us(), 13 * _S)
    assert_equal(limiter.config().max_keys, 9)
    assert_equal(limiter.held_keys(), 0)
    assert_true(limiter.allow_address_and_email("192.0.2.10", "a@x.example", _T0), "1")
    assert_true(limiter.allow_address_and_email("192.0.2.10", "a@x.example", _T0), "2")
    assert_false(
        limiter.allow_address_and_email("192.0.2.10", "a@x.example", _T0), "3 is over 2"
    )


def test_max_keys_below_one_refused() raises:
    var refused = String("")
    try:
        _ = RateLimiter(_config(1, 1, 1, 0))
    except e:
        refused = String(e)
    assert_equal(refused, "RateLimitError: max_keys must be at least 1")


def test_31st_request_per_address_refused() raises:
    var limiter = _defaults()
    for i in range(30):
        assert_true(
            limiter.allow_address("192.0.2.10", _T0 + Int64(i)),
            "request " + String(i + 1) + " of 30",
        )
    assert_false(limiter.allow_address("192.0.2.10", _T0 + 30), "the 31st")
    assert_true(
        limiter.allow_address("192.0.2.11", _T0 + 30),
        "another address has its own 30",
    )


def test_refused_address_request_does_not_extend_the_window() raises:
    var limiter = _defaults()
    for _ in range(30):
        assert_true(limiter.allow_address("192.0.2.10", _T0), "the 30")
    for i in range(31, 60):
        assert_false(
            limiter.allow_address("192.0.2.10", _T0 + Int64(i) * _S),
            "refused all through the minute",
        )
    assert_false(
        limiter.allow_address("192.0.2.10", _T0 + 60 * _S - 1), "and at its end"
    )
    # The window is the one opened at _T0; the refusals did not move it and
    # were not counted.
    for _ in range(30):
        assert_true(
            limiter.allow_address("192.0.2.10", _T0 + 60 * _S),
            "a whole new budget at _T0 + 60 s",
        )
    assert_false(limiter.allow_address("192.0.2.10", _T0 + 60 * _S), "31st again")


def test_address_window_resets() raises:
    var limiter = _defaults()
    for _ in range(30):
        _ = limiter.allow_address("198.51.100.4", _T0)
    assert_false(limiter.allow_address("198.51.100.4", _T0 + 59 * _S), "spent")
    assert_true(
        limiter.allow_address("198.51.100.4", _T0 + 61 * _S), "after the minute"
    )


def test_requests_without_an_address_share_one_bucket() raises:
    var limiter = _defaults()
    for i in range(30):
        assert_true(
            limiter.allow_address("", _T0),
            "request " + String(i + 1) + " with no address",
        )
    assert_false(limiter.allow_address("", _T0), "the 31st with no address")
    assert_true(
        limiter.allow_address("203.0.113.7", _T0),
        "a request with an address is not charged for them",
    )


def test_address_that_is_not_ipv6_is_the_key_byte_for_byte() raises:
    var limiter = _pairs_of_one()
    assert_true(limiter.allow_address("Peer-A", _T0), "upper case")
    assert_true(
        limiter.allow_address("peer-a", _T0),
        "text that is not IPv6 is not normalized: lower case is another key",
    )
    assert_true(limiter.allow_address("192.0.2.1", _T0), "an IPv4 address")
    assert_true(limiter.allow_address("192.0.2.01", _T0), "is kept as written")


def test_address_longer_than_64_bytes_refused() raises:
    var limiter = _defaults()
    var longest = _repeat("a", 64)
    assert_true(limiter.allow_address(longest, _T0), "64 bytes is counted")
    assert_false(limiter.allow_address(longest + "a", _T0), "65 is refused")
    assert_true(
        limiter.allow_address_and_email(longest, "p@mail.example", _T0),
        "a 64-byte address in a pair is counted",
    )
    assert_false(
        limiter.allow_address_and_email(longest + "a", "p@mail.example", _T0),
        "a 65-byte address in a pair is refused",
    )


def test_9th_request_per_address_and_email_refused() raises:
    var limiter = _defaults()
    for i in range(8):
        assert_true(
            limiter.allow_address_and_email("192.0.2.10", "person@mail.example", _T0),
            "attempt " + String(i + 1) + " of 8",
        )
    assert_false(
        limiter.allow_address_and_email("192.0.2.10", "person@mail.example", _T0),
        "the 9th",
    )
    assert_true(
        limiter.allow_address_and_email("192.0.2.10", "other@mail.example", _T0),
        "another email from the same address has its own 8",
    )


def test_failures_from_other_addresses_do_not_lock_the_email_out() raises:
    var limiter = _defaults()
    # Attempts against one email from forty addresses, eight each: every pair
    # is spent, and so is the email's own budget.
    for a in range(40):
        var attacker = "198.51.100." + String(a)
        for _ in range(8):
            _ = limiter.allow_address_and_email(attacker, "person@mail.example", _T0)
        assert_false(
            limiter.allow_address_and_email(attacker, "person@mail.example", _T0),
            "each attacking address is held to 8",
        )
    # The person signs in from their own address in the same minute.
    assert_true(
        limiter.allow_address_and_email("192.0.2.10", "person@mail.example", _T0),
        "the person's own address still has its whole budget",
    )


def test_email_casing_shares_one_budget() raises:
    var limiter = _defaults()
    var spellings = [
        "person@mail.example",
        "Person@mail.example",
        "PERSON@MAIL.EXAMPLE",
        "pErSoN@MaIl.ExAmPlE",
    ]
    for i in range(8):
        assert_true(
            limiter.allow_address_and_email(
                "192.0.2.10", normalize_email(spellings[i % 4]), _T0
            ),
            "attempt " + String(i + 1) + " of 8 across spellings",
        )
    for s in spellings:
        assert_false(
            limiter.allow_address_and_email("192.0.2.10", normalize_email(s), _T0),
            "every casing is spent: " + s,
        )


def test_email_whitespace_trimmed_by_the_shared_normalizer() raises:
    var limiter = _pairs_of_one()
    var a = "192.0.2.10"
    assert_true(
        limiter.allow_address_and_email(a, normalize_email("person@mail.example"), _T0),
        "bare",
    )
    for padded in [
        String(" \tPerson@mail.example\t "),
        "person@mail.example" + chr(13) + chr(10),
        chr(10) + "person@mail.example",
    ]:
        assert_false(
            limiter.allow_address_and_email(a, normalize_email(padded), _T0),
            "padding shares the bare email's budget",
        )
    assert_true(
        limiter.allow_address_and_email(a, normalize_email("person @mail.example"), _T0),
        "a space inside the email is kept",
    )


def test_email_key_is_used_byte_for_byte() raises:
    var limiter = _pairs_of_one()
    var a = "192.0.2.10"
    assert_true(limiter.allow_address_and_email(a, "person@mail.example", _T0), "key")
    assert_true(
        limiter.allow_address_and_email(a, "Person@mail.example", _T0),
        "the limiter does not normalize: an unnormalized key is another key",
    )
    assert_true(
        limiter.allow_address_and_email(a, " person@mail.example", _T0),
        "nor does it trim",
    )


def test_email_letters_outside_ascii_not_folded() raises:
    var limiter = _pairs_of_one()
    var a = "192.0.2.10"
    assert_true(
        limiter.allow_address_and_email(a, normalize_email("Élise@mail.example"), _T0),
        "É",
    )
    assert_true(
        limiter.allow_address_and_email(a, normalize_email("élise@mail.example"), _T0),
        "the shared normalizer folds only A-Z: é is another key than É",
    )
    assert_false(
        limiter.allow_address_and_email(a, normalize_email("Élise@MAIL.example"), _T0),
        "the ASCII letters around É still fold onto the first key",
    )


def test_blank_emails_share_one_bucket() raises:
    var limiter = _pairs_of_one()
    assert_true(
        limiter.allow_address_and_email("192.0.2.10", normalize_email(""), _T0), "empty"
    )
    assert_false(
        limiter.allow_address_and_email("192.0.2.10", normalize_email(" \t "), _T0),
        "an email of whitespace normalizes to the same empty key",
    )


def test_email_key_longer_than_254_bytes_refused() raises:
    var limiter = _defaults()
    var local = _repeat("a", 241)
    var email = local + "@mail.example"  # 254 bytes
    assert_true(limiter.allow_address_and_email("192.0.2.10", email, _T0), "254 bytes")
    assert_true(
        limiter.allow_address_and_email(
            "192.0.2.10", normalize_email("  " + email + "  "), _T0
        ),
        "the bound is on the normalized key",
    )
    assert_false(
        limiter.allow_address_and_email("192.0.2.10", "a" + email, _T0), "255 bytes"
    )


def test_pairs_of_different_split_are_different_keys() raises:
    var limiter = _pairs_of_one()
    assert_true(limiter.allow_address_and_email("1", "2@mail.example", _T0), "1 + 2@")
    assert_true(
        limiter.allow_address_and_email("12", "@mail.example", _T0),
        "12 + @ joins to the same text and is another pair",
    )


def test_email_window_resets() raises:
    var limiter = _defaults()
    for _ in range(8):
        _ = limiter.allow_address_and_email("192.0.2.10", "person@mail.example", _T0)
    assert_false(
        limiter.allow_address_and_email("192.0.2.10", "person@mail.example", _T0 + 59 * _S),
        "spent",
    )
    assert_true(
        limiter.allow_address_and_email("192.0.2.10", "person@mail.example", _T0 + 60 * _S),
        "a new minute",
    )


def test_each_request_naming_an_email_is_charged_to_its_address_once() raises:
    var limiter = _defaults()
    for _ in range(8):
        _ = limiter.allow_address_and_email("192.0.2.10", "person@mail.example", _T0)
    assert_false(
        limiter.allow_address_and_email("192.0.2.10", "person@mail.example", _T0),
        "pair spent; this 9th request is charged to the address too",
    )
    for i in range(21):
        assert_true(
            limiter.allow_address("192.0.2.10", _T0),
            "address request " + String(i + 10) + " of 30",
        )
    assert_false(limiter.allow_address("192.0.2.10", _T0), "address spent")
    assert_false(
        limiter.allow_address_and_email("192.0.2.10", "other@mail.example", _T0),
        "a request naming another email is refused by the spent address",
    )


def test_address_requests_do_not_spend_the_pair_budget() raises:
    var limiter = _defaults()
    for _ in range(20):
        assert_true(limiter.allow_address("192.0.2.10", _T0), "plain requests")
    for i in range(8):
        assert_true(
            limiter.allow_address_and_email("192.0.2.10", "person@mail.example", _T0),
            "the pair's whole 8 after them: " + String(i + 1),
        )
    assert_false(
        limiter.allow_address_and_email("192.0.2.10", "person@mail.example", _T0),
        "the 9th",
    )


def test_refused_address_charges_no_email_budget() raises:
    var limiter = RateLimiter(
        RateLimitConfig(
            address=FixedWindow(2, 10 * _S),
            network=FixedWindow(1000, 10 * _S),
            address_email=FixedWindow(2, 60 * _S),
            email=FixedWindow(2, 60 * _S),
            max_keys=100,
        )
    )
    assert_true(limiter.allow_address("192.0.2.10", _T0), "1 of 2")
    assert_true(limiter.allow_address("192.0.2.10", _T0), "2 of 2")
    for i in range(5):
        assert_false(
            limiter.allow_address_and_email(
                "192.0.2.10", "person" + String(i) + "@mail.example", _T0
            ),
            "refused by the address budget",
        )
    assert_equal(
        limiter.held_keys(), 1, "only the address key: no pair or email stored"
    )
    # The address budget is open again; the pair and email windows are not
    # over, and nothing was charged to them.
    assert_true(
        limiter.allow_address_and_email("192.0.2.10", "person0@mail.example", _T0 + 10 * _S),
        "pair 1 of 2",
    )
    assert_true(
        limiter.allow_address_and_email("192.0.2.10", "person0@mail.example", _T0 + 10 * _S),
        "pair 2 of 2",
    )
    assert_false(
        limiter.allow_address_and_email("192.0.2.10", "person0@mail.example", _T0 + 20 * _S),
        "the pair is spent within its minute",
    )


def test_one_source_cannot_drop_its_own_pair_key() raises:
    # The tables hold 10 keys, more than the 5 requests one address may send in
    # a window: naming other emails from it cannot fill the pair table.
    var limiter = RateLimiter(_config(5, 2, 100, 10))
    var a = "198.51.100.7"
    assert_true(limiter.allow_address_and_email(a, "person@mail.example", _T0), "1")
    assert_true(limiter.allow_address_and_email(a, "person@mail.example", _T0), "2")
    assert_false(
        limiter.allow_address_and_email(a, "person@mail.example", _T0), "pair spent"
    )
    var allowed = 0
    for i in range(50):
        if limiter.allow_address_and_email(
            a, "other" + String(i) + "@mail.example", _T0 + Int64(i)
        ):
            allowed += 1
    assert_equal(allowed, 2, "the address's last 2 of 5 name other emails")
    # One address key, the pair keys of person and of the two other emails,
    # and their three email keys: the table of 10 never filled, so nothing
    # was dropped.
    assert_equal(limiter.held_keys(), 7, "the spent pair key is still held")


def test_rotating_64s_of_one_48_get_the_email_budget_and_one_more() raises:
    var limiter = _defaults()
    var allowed = 0
    for i in range(1000):
        # The decimal digits of 0 to 999 are a fourth group of hex digits.
        if limiter.allow_address_and_email(
            "2001:db8:1:" + String(i) + "::1", "person@mail.example", _T0
        ):
            allowed += 1
    assert_equal(
        allowed,
        11,
        "a thousand /64s of one /48 get the email's 10 and the network's 1",
    )
    assert_true(
        limiter.allow_address_and_email("192.0.2.10", "person@mail.example", _T0),
        "the person, from their own network, is not locked out",
    )
    assert_false(
        limiter.allow_address_and_email("192.0.2.10", "person@mail.example", _T0),
        "but slowed to one request in this window",
    )
    assert_true(
        limiter.allow_address_and_email("192.0.2.10", "person@mail.example", _T0 + 60 * _S),
        "the next window has the email's budget again",
    )


def test_email_budget_spans_addresses_then_one_per_network() raises:
    var limiter = _defaults()
    for i in range(10):
        assert_true(
            limiter.allow_address_and_email(
                "198.51.100." + String(i), "person@mail.example", _T0
            ),
            "email request " + String(i + 1) + " of 10, from its own address",
        )
    assert_true(
        limiter.allow_address_and_email("198.51.100.50", "person@mail.example", _T0),
        "the email is spent: a new network has its one",
    )
    assert_false(
        limiter.allow_address_and_email("198.51.100.50", "person@mail.example", _T0),
        "and only one",
    )
    assert_true(
        limiter.allow_address_and_email("198.51.100.0", "person@mail.example", _T0),
        "an address that had one of the email's 10 still has its network's one",
    )
    assert_false(
        limiter.allow_address_and_email("198.51.100.0", "person@mail.example", _T0),
        "and then no more in this window",
    )
    assert_true(
        limiter.allow_address_and_email("198.51.100.51", "person@mail.example", _T0),
        "another network has its own one",
    )
    assert_true(
        limiter.allow_address_and_email("198.51.100.50", "other@mail.example", _T0),
        "another email has its own budget",
    )
    assert_true(
        limiter.allow_address_and_email(
            "198.51.100.50", "person@mail.example", _T0 + 60 * _S
        ),
        "the next window has the email's budget again",
    )


def test_email_slow_down_never_locks_the_person_out() raises:
    var limiter = _defaults()
    for minute in range(3):
        var now = _T0 + Int64(minute) * 60 * _S
        # A flood against one email from two hundred addresses.
        for a in range(200):
            _ = limiter.allow_address_and_email(
                "198.51.100." + String(a), "person@mail.example", now
            )
        assert_true(
            limiter.allow_address_and_email("192.0.2.10", "person@mail.example", now),
            "the person gets a request in minute " + String(minute + 1),
        )


def test_email_key_over_254_bytes_still_charges_the_address() raises:
    var limiter = RateLimiter(_config(1, 100, 100, 100))
    var email = "a" + _repeat("a", 241) + "@mail.example"  # 255 bytes
    assert_false(
        limiter.allow_address_and_email("192.0.2.10", email, _T0), "255 bytes"
    )
    assert_false(
        limiter.allow_address("192.0.2.10", _T0),
        "the refused request was charged to its address",
    )
    assert_equal(limiter.held_keys(), 1, "the address key only")


def test_flood_keeps_the_tables_bounded_and_the_person_whole() raises:
    # Tables of 8 keys, flooded by 750 addresses of the three documentation
    # /24s, each naming its own email.
    var max_keys = 8
    var limiter = RateLimiter(_config(30, 8, 10, max_keys))
    var person = "192.0.2.10"
    for i in range(3):
        assert_true(
            limiter.allow_address_and_email(person, "person@mail.example", _T0),
            "the person's attempt " + String(i + 1),
        )
    var nets = ["192.0.2.", "198.51.100.", "203.0.113."]
    for i in range(750):
        var a = nets[i // 250] + String(i % 250)
        assert_true(
            limiter.allow_address_and_email(
                a, "x" + String(i) + "@mail.example", _T0 + Int64(i)
            ),
            "each flooding request is a new key in every table",
        )
        assert_true(
            limiter.held_keys() <= 5 * max_keys,
            "held keys stay within each table's bound",
        )
    # Each request charged a new address, pair and email key; no IPv6 network
    # and no email over its budget.
    assert_equal(limiter.held_keys(), 3 * max_keys)
    # The flood dropped the person's keys, the earliest windows: dropping a
    # key only gives it a whole budget again.
    for i in range(8):
        assert_true(
            limiter.allow_address_and_email(person, "person@mail.example", _T0 + 750),
            "the person's whole pair budget again: " + String(i + 1) + " of 8",
        )
    assert_false(
        limiter.allow_address_and_email(person, "person@mail.example", _T0 + 750),
        "and no more",
    )
    assert_equal(limiter.held_keys(), 3 * max_keys, "still bounded")


def main() raises:
    test_defaults_per_minute()
    test_config_holds_the_budgets_it_was_given()
    test_max_keys_below_one_refused()
    test_31st_request_per_address_refused()
    test_refused_address_request_does_not_extend_the_window()
    test_address_window_resets()
    test_requests_without_an_address_share_one_bucket()
    test_address_that_is_not_ipv6_is_the_key_byte_for_byte()
    test_address_longer_than_64_bytes_refused()
    test_9th_request_per_address_and_email_refused()
    test_failures_from_other_addresses_do_not_lock_the_email_out()
    test_email_casing_shares_one_budget()
    test_email_whitespace_trimmed_by_the_shared_normalizer()
    test_email_key_is_used_byte_for_byte()
    test_email_letters_outside_ascii_not_folded()
    test_blank_emails_share_one_bucket()
    test_email_key_longer_than_254_bytes_refused()
    test_pairs_of_different_split_are_different_keys()
    test_email_window_resets()
    test_each_request_naming_an_email_is_charged_to_its_address_once()
    test_address_requests_do_not_spend_the_pair_budget()
    test_refused_address_charges_no_email_budget()
    test_one_source_cannot_drop_its_own_pair_key()
    test_rotating_64s_of_one_48_get_the_email_budget_and_one_more()
    test_email_budget_spans_addresses_then_one_per_network()
    test_email_slow_down_never_locks_the_person_out()
    test_email_key_over_254_bytes_still_charges_the_address()
    test_flood_keeps_the_tables_bounded_and_the_person_whole()
    print("PASS rate_limit test_rate_limiter")
