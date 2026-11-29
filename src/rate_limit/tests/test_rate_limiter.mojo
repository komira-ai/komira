# =============================================================================
# test_rate_limiter.mojo — the per-address and per-email budgets of
#   `RateLimiter` at their defaults: 30 per 60 s per address, 8 per 60 s per
#   email.
# =============================================================================
#
# Every test passes the time itself; none reads a clock. Addresses are from
# the documentation ranges (RFC 5737, RFC 3849) and emails from `.example`.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from rate_limit import FixedWindow, RateLimitConfig, RateLimiter


comptime _T0: Int64 = 1_800_000_000_000_000
comptime _S: Int64 = 1_000_000


def _defaults() raises -> RateLimiter:
    return RateLimiter(RateLimitConfig.defaults())


def test_defaults_are_30_per_address_and_8_per_email_per_minute() raises:
    var config = _defaults().config()
    assert_equal(config.address.limit(), 30)
    assert_equal(config.address.window_us(), 60 * _S)
    assert_equal(config.email.limit(), 8)
    assert_equal(config.email.window_us(), 60 * _S)


def test_config_holds_the_budgets_it_was_given() raises:
    var config = RateLimitConfig(
        address=FixedWindow(5, 7 * _S), email=FixedWindow(2, 3 * _S)
    )
    var limiter = RateLimiter(config)
    assert_equal(limiter.config().address.limit(), 5)
    assert_equal(limiter.config().address.window_us(), 7 * _S)
    assert_equal(limiter.config().email.limit(), 2)
    assert_equal(limiter.config().email.window_us(), 3 * _S)
    assert_true(limiter.allow_email("a@x.example", _T0), "email 1")
    assert_true(limiter.allow_email("a@x.example", _T0), "email 2")
    assert_false(limiter.allow_email("a@x.example", _T0), "email 3 is over 2")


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


def test_address_is_the_key_byte_for_byte() raises:
    var config = RateLimitConfig(
        address=FixedWindow(1, 60 * _S), email=FixedWindow(1, 60 * _S)
    )
    var limiter = RateLimiter(config)
    assert_true(limiter.allow_address("2001:DB8::1", _T0), "upper case")
    assert_true(
        limiter.allow_address("2001:db8::1", _T0),
        "the address is not normalized: lower case is another key",
    )


def test_9th_request_per_email_refused() raises:
    var limiter = _defaults()
    for i in range(8):
        assert_true(
            limiter.allow_email("person@mail.example", _T0),
            "attempt " + String(i + 1) + " of 8",
        )
    assert_false(limiter.allow_email("person@mail.example", _T0), "the 9th")
    assert_true(
        limiter.allow_email("other@mail.example", _T0),
        "another email has its own 8",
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
            limiter.allow_email(spellings[i % 4], _T0),
            "attempt " + String(i + 1) + " of 8 across spellings",
        )
    for s in spellings:
        assert_false(limiter.allow_email(s, _T0), "every casing is spent: " + s)


def test_email_spaces_and_tabs_trimmed() raises:
    var config = RateLimitConfig(
        address=FixedWindow(1, 60 * _S), email=FixedWindow(1, 60 * _S)
    )
    var limiter = RateLimiter(config)
    assert_true(limiter.allow_email(" \tPerson@mail.example\t ", _T0), "padded")
    assert_false(
        limiter.allow_email("person@mail.example", _T0),
        "the bare email shares the padded one's budget",
    )
    assert_true(
        limiter.allow_email("person @mail.example", _T0),
        "a space inside the email is kept",
    )


def test_email_other_whitespace_kept() raises:
    var config = RateLimitConfig(
        address=FixedWindow(1, 60 * _S), email=FixedWindow(1, 60 * _S)
    )
    var limiter = RateLimiter(config)
    assert_true(limiter.allow_email("person@mail.example", _T0), "bare")
    assert_true(
        limiter.allow_email("person@mail.example\n", _T0),
        "only spaces and tabs are trimmed: a newline makes another key",
    )
    assert_true(
        limiter.allow_email("\rperson@mail.example", _T0),
        "and so does a carriage return",
    )


def test_email_letters_outside_ascii_not_folded() raises:
    var config = RateLimitConfig(
        address=FixedWindow(1, 60 * _S), email=FixedWindow(1, 60 * _S)
    )
    var limiter = RateLimiter(config)
    assert_true(limiter.allow_email("Élise@mail.example", _T0), "É")
    assert_true(
        limiter.allow_email("élise@mail.example", _T0),
        "only A-Z fold: é is another key than É",
    )
    assert_false(
        limiter.allow_email("Élise@MAIL.example", _T0),
        "the ASCII letters around É still fold onto the first key",
    )


def test_blank_emails_share_one_bucket() raises:
    var config = RateLimitConfig(
        address=FixedWindow(1, 60 * _S), email=FixedWindow(1, 60 * _S)
    )
    var limiter = RateLimiter(config)
    assert_true(limiter.allow_email("", _T0), "the empty email")
    assert_false(
        limiter.allow_email(" \t ", _T0),
        "an email of spaces and tabs trims to the same empty key",
    )


def test_email_window_resets() raises:
    var limiter = _defaults()
    for _ in range(8):
        _ = limiter.allow_email("person@mail.example", _T0)
    assert_false(limiter.allow_email("person@mail.example", _T0 + 59 * _S), "spent")
    assert_true(
        limiter.allow_email("person@mail.example", _T0 + 60 * _S), "a new minute"
    )


def test_address_and_email_budgets_counted_apart() raises:
    var limiter = _defaults()
    for _ in range(8):
        _ = limiter.allow_email("person@mail.example", _T0)
    assert_false(limiter.allow_email("person@mail.example", _T0), "email spent")
    assert_true(
        limiter.allow_address("192.0.2.10", _T0),
        "the address budget is untouched by the email's",
    )
    for _ in range(29):
        _ = limiter.allow_address("192.0.2.10", _T0)
    assert_false(limiter.allow_address("192.0.2.10", _T0), "address spent")
    assert_true(
        limiter.allow_email("other@mail.example", _T0),
        "the email budget is untouched by the address's",
    )
    assert_true(
        limiter.allow_address("person@mail.example", _T0),
        "the same text as an address is a separate key",
    )


def main() raises:
    test_defaults_are_30_per_address_and_8_per_email_per_minute()
    test_config_holds_the_budgets_it_was_given()
    test_31st_request_per_address_refused()
    test_refused_address_request_does_not_extend_the_window()
    test_address_window_resets()
    test_requests_without_an_address_share_one_bucket()
    test_address_is_the_key_byte_for_byte()
    test_9th_request_per_email_refused()
    test_email_casing_shares_one_budget()
    test_email_spaces_and_tabs_trimmed()
    test_email_other_whitespace_kept()
    test_email_letters_outside_ascii_not_folded()
    test_blank_emails_share_one_bucket()
    test_email_window_resets()
    test_address_and_email_budgets_counted_apart()
    print("PASS rate_limit test_rate_limiter")
