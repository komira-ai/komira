# =============================================================================
# test_rate_limiter.mojo — the per-address and per-address-and-email budgets
#   of `RateLimiter`: at their defaults 30 per 60 s per address and 8 per 60 s
#   per address and email.
# =============================================================================
#
# Every test passes the time itself; none reads a clock. Addresses are from
# the documentation ranges (RFC 5737, RFC 3849) and emails from `.example`.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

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


def _one_each() raises -> RateLimiter:
    """One request per minute per address and per pair."""
    return RateLimiter(
        RateLimitConfig(
            address=FixedWindow(1, 60 * _S),
            address_email=FixedWindow(1, 60 * _S),
            max_keys=100,
        )
    )


def test_defaults_are_30_per_address_and_8_per_pair_per_minute() raises:
    var config = _defaults().config()
    assert_equal(config.address.limit(), 30)
    assert_equal(config.address.window_us(), 60 * _S)
    assert_equal(config.address_email.limit(), 8)
    assert_equal(config.address_email.window_us(), 60 * _S)
    assert_equal(config.max_keys, 100_000)


def test_config_holds_the_budgets_it_was_given() raises:
    var config = RateLimitConfig(
        address=FixedWindow(5, 7 * _S),
        address_email=FixedWindow(2, 3 * _S),
        max_keys=9,
    )
    var limiter = RateLimiter(config)
    assert_equal(limiter.config().address.limit(), 5)
    assert_equal(limiter.config().address.window_us(), 7 * _S)
    assert_equal(limiter.config().address_email.limit(), 2)
    assert_equal(limiter.config().address_email.window_us(), 3 * _S)
    assert_equal(limiter.config().max_keys, 9)
    assert_true(limiter.allow_address_email("192.0.2.10", "a@x.example", _T0), "1")
    assert_true(limiter.allow_address_email("192.0.2.10", "a@x.example", _T0), "2")
    assert_false(
        limiter.allow_address_email("192.0.2.10", "a@x.example", _T0), "3 is over 2"
    )


def test_max_keys_below_one_refused() raises:
    var refused = String("")
    try:
        _ = RateLimiter(
            RateLimitConfig(
                address=FixedWindow(1, 1), address_email=FixedWindow(1, 1), max_keys=0
            )
        )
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
    var limiter = _one_each()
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
        limiter.allow_address_email(longest, "p@mail.example", _T0),
        "a 64-byte address in a pair is counted",
    )
    assert_false(
        limiter.allow_address_email(longest + "a", "p@mail.example", _T0),
        "a 65-byte address in a pair is refused",
    )


def test_9th_request_per_address_and_email_refused() raises:
    var limiter = _defaults()
    for i in range(8):
        assert_true(
            limiter.allow_address_email("192.0.2.10", "person@mail.example", _T0),
            "attempt " + String(i + 1) + " of 8",
        )
    assert_false(
        limiter.allow_address_email("192.0.2.10", "person@mail.example", _T0),
        "the 9th",
    )
    assert_true(
        limiter.allow_address_email("192.0.2.10", "other@mail.example", _T0),
        "another email from the same address has its own 8",
    )


def test_failures_from_other_addresses_do_not_lock_the_email_out() raises:
    var limiter = _defaults()
    # Attempts against one email from forty addresses, eight each: every pair
    # is spent.
    for a in range(40):
        var attacker = "198.51.100." + String(a)
        for _ in range(8):
            _ = limiter.allow_address_email(attacker, "person@mail.example", _T0)
        assert_false(
            limiter.allow_address_email(attacker, "person@mail.example", _T0),
            "each attacking address is held to 8",
        )
    # The person signs in from their own address in the same minute.
    assert_true(
        limiter.allow_address_email("192.0.2.10", "person@mail.example", _T0),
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
            limiter.allow_address_email("192.0.2.10", spellings[i % 4], _T0),
            "attempt " + String(i + 1) + " of 8 across spellings",
        )
    for s in spellings:
        assert_false(
            limiter.allow_address_email("192.0.2.10", s, _T0),
            "every casing is spent: " + s,
        )


def test_email_whitespace_and_no_break_spaces_trimmed() raises:
    var limiter = _one_each()
    var a = "192.0.2.10"
    assert_true(limiter.allow_address_email(a, "person@mail.example", _T0), "bare")
    var nbsp = chr(0xA0)  # U+00A0, two bytes in UTF-8
    for padded in [
        String(" \tPerson@mail.example\t "),
        "person@mail.example" + chr(13) + chr(10),
        chr(10) + chr(11) + chr(12) + "person@mail.example",
        nbsp + "person@mail.example" + nbsp,
        " " + nbsp + " person@mail.example " + nbsp + chr(13),
    ]:
        assert_false(
            limiter.allow_address_email(a, padded, _T0),
            "padding shares the bare email's budget",
        )
    assert_true(
        limiter.allow_address_email(a, "person @mail.example", _T0),
        "a space inside the email is kept",
    )


def test_email_other_bytes_at_the_ends_kept() raises:
    var limiter = _one_each()
    var a = "192.0.2.10"
    assert_true(limiter.allow_address_email(a, "person@mail.example", _T0), "bare")
    assert_true(
        limiter.allow_address_email(a, chr(0xA9) + "person@mail.example", _T0),
        "a leading two-byte letter that is not U+00A0 is kept",
    )
    assert_true(
        limiter.allow_address_email(a, "person@mail.example" + chr(0xA9), _T0),
        "so is a trailing one",
    )
    assert_true(
        limiter.allow_address_email(a, chr(0xA9), _T0),
        "a lone two-byte character that is not U+00A0 is kept",
    )
    assert_false(
        limiter.allow_address_email(a, " " + chr(0xA9) + " ", _T0),
        "and shares its budget once trimmed",
    )
    assert_true(limiter.allow_address_email(a, "X", _T0), "a one-byte email")
    assert_false(limiter.allow_address_email(a, "x", _T0), "folds onto X")


def test_email_letters_outside_ascii_not_folded() raises:
    var limiter = _one_each()
    var a = "192.0.2.10"
    assert_true(limiter.allow_address_email(a, "Élise@mail.example", _T0), "É")
    assert_true(
        limiter.allow_address_email(a, "élise@mail.example", _T0),
        "only A-Z fold: é is another key than É",
    )
    assert_false(
        limiter.allow_address_email(a, "Élise@MAIL.example", _T0),
        "the ASCII letters around É still fold onto the first key",
    )


def test_blank_emails_share_one_bucket() raises:
    var limiter = _one_each()
    assert_true(limiter.allow_address_email("192.0.2.10", "", _T0), "empty")
    assert_false(
        limiter.allow_address_email("192.0.2.10", " \t" + chr(0xA0) + " ", _T0),
        "an email of whitespace trims to the same empty key",
    )


def test_email_key_longer_than_254_bytes_refused() raises:
    var limiter = _defaults()
    var local = _repeat("a", 241)
    var email = local + "@mail.example"  # 254 bytes
    assert_true(limiter.allow_address_email("192.0.2.10", email, _T0), "254 bytes")
    assert_true(
        limiter.allow_address_email("192.0.2.10", "  " + email + "  ", _T0),
        "the length is the trimmed key's",
    )
    assert_false(
        limiter.allow_address_email("192.0.2.10", "a" + email, _T0), "255 bytes"
    )


def test_pairs_of_different_split_are_different_keys() raises:
    var limiter = _one_each()
    assert_true(limiter.allow_address_email("1", "2@mail.example", _T0), "1 + 2@")
    assert_true(
        limiter.allow_address_email("12", "@mail.example", _T0),
        "12 + @ joins to the same text and is another pair",
    )


def test_email_window_resets() raises:
    var limiter = _defaults()
    for _ in range(8):
        _ = limiter.allow_address_email("192.0.2.10", "person@mail.example", _T0)
    assert_false(
        limiter.allow_address_email("192.0.2.10", "person@mail.example", _T0 + 59 * _S),
        "spent",
    )
    assert_true(
        limiter.allow_address_email("192.0.2.10", "person@mail.example", _T0 + 60 * _S),
        "a new minute",
    )


def test_address_and_pair_budgets_counted_apart() raises:
    var limiter = _defaults()
    for _ in range(8):
        _ = limiter.allow_address_email("192.0.2.10", "person@mail.example", _T0)
    assert_false(
        limiter.allow_address_email("192.0.2.10", "person@mail.example", _T0),
        "pair spent",
    )
    for _ in range(30):
        assert_true(
            limiter.allow_address("192.0.2.10", _T0),
            "the address budget is untouched by the pair's",
        )
    assert_false(limiter.allow_address("192.0.2.10", _T0), "address spent")
    assert_true(
        limiter.allow_address_email("192.0.2.10", "other@mail.example", _T0),
        "the pair budget is untouched by the address's",
    )


def main() raises:
    test_defaults_are_30_per_address_and_8_per_pair_per_minute()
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
    test_email_whitespace_and_no_break_spaces_trimmed()
    test_email_other_bytes_at_the_ends_kept()
    test_email_letters_outside_ascii_not_folded()
    test_blank_emails_share_one_bucket()
    test_email_key_longer_than_254_bytes_refused()
    test_pairs_of_different_split_are_different_keys()
    test_email_window_resets()
    test_address_and_pair_budgets_counted_apart()
    print("PASS rate_limit test_rate_limiter")
