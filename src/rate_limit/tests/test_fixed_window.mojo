# =============================================================================
# test_fixed_window.mojo — the fixed-window budget and the per-key limiter.
# =============================================================================
#
# Every test passes the time itself; none reads a clock. `_T0` is an
# arbitrary instant in microseconds.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from rate_limit import FixedWindow, FixedWindowLimiter


comptime _T0: Int64 = 1_800_000_000_000_000
comptime _S: Int64 = 1_000_000


def _limiter(limit: Int, window_us: Int64) raises -> FixedWindowLimiter:
    return FixedWindowLimiter(FixedWindow(limit, window_us))


def test_budget_reports_what_it_was_built_with() raises:
    var w = FixedWindow(3, 10 * _S)
    assert_equal(w.limit(), 3)
    assert_equal(w.window_us(), 10 * _S)
    var limiter = FixedWindowLimiter(w)
    assert_equal(limiter.window().limit(), 3)
    assert_equal(limiter.window().window_us(), 10 * _S)


def test_smallest_budget_is_one_request_per_microsecond() raises:
    var limiter = _limiter(1, 1)
    assert_true(limiter.allow("k", _T0), "the one request of the window")
    assert_false(limiter.allow("k", _T0), "a second in the same microsecond")
    assert_true(limiter.allow("k", _T0 + 1), "the next microsecond's window")


def test_limit_below_one_refused() raises:
    for limit in [0, -1]:
        var refused = False
        try:
            _ = FixedWindow(limit, 10 * _S)
        except e:
            refused = True
            assert_equal(String(e), "RateLimitError: the limit must be at least 1")
        assert_true(refused, "a limit of " + String(limit) + " is refused")


def test_window_below_one_microsecond_refused() raises:
    for window in [Int64(0), Int64(-1)]:
        var refused = False
        try:
            _ = FixedWindow(3, window)
        except e:
            refused = True
            assert_equal(
                String(e),
                "RateLimitError: the window must be at least 1 microsecond",
            )
        assert_true(refused, "a window of " + String(window) + " is refused")


def test_requests_past_the_limit_refused() raises:
    var limiter = _limiter(3, 10 * _S)
    assert_true(limiter.allow("k", _T0), "request 1")
    assert_true(limiter.allow("k", _T0 + 1), "request 2")
    assert_true(limiter.allow("k", _T0 + 2), "request 3")
    assert_false(limiter.allow("k", _T0 + 3), "request 4 is over the limit")
    assert_false(limiter.allow("k", _T0 + 4), "and so is request 5")


def test_each_key_has_its_own_budget() raises:
    var limiter = _limiter(1, 10 * _S)
    assert_true(limiter.allow("a", _T0), "a's first")
    assert_false(limiter.allow("a", _T0), "a's second")
    assert_true(limiter.allow("b", _T0), "b is not charged for a")
    assert_false(limiter.allow("b", _T0), "b's second")


def test_keys_are_compared_byte_for_byte() raises:
    var limiter = _limiter(1, 10 * _S)
    assert_true(limiter.allow("Key", _T0), "Key")
    assert_true(limiter.allow("key", _T0), "key is another key")
    assert_true(limiter.allow(" key", _T0), "so is a padded one")


def test_window_ends_exactly_window_us_after_it_began() raises:
    var limiter = _limiter(1, 10 * _S)
    assert_true(limiter.allow("k", _T0), "opens the window at _T0")
    assert_false(
        limiter.allow("k", _T0 + 10 * _S - 1),
        "one microsecond before the end is still inside the window",
    )
    assert_true(
        limiter.allow("k", _T0 + 10 * _S),
        "at start + window a new window opens",
    )


def test_refused_requests_do_not_extend_the_window() raises:
    var limiter = _limiter(2, 10 * _S)
    assert_true(limiter.allow("k", _T0), "request 1")
    assert_true(limiter.allow("k", _T0), "request 2")
    # Refused requests all through the window, the last one just before it
    # ends: the window still ends 10 s after _T0, not after them.
    for i in range(1, 10):
        assert_false(limiter.allow("k", _T0 + Int64(i) * _S), "refused")
    assert_false(limiter.allow("k", _T0 + 10 * _S - 1), "refused at the end")
    assert_true(limiter.allow("k", _T0 + 10 * _S), "the window ended on time")
    # The refused requests were not counted: the new window has its whole
    # budget.
    assert_true(limiter.allow("k", _T0 + 10 * _S), "the second of the new window")
    assert_false(limiter.allow("k", _T0 + 10 * _S), "the third is over")


def test_new_window_begins_at_the_request_that_opens_it() raises:
    var limiter = _limiter(1, 10 * _S)
    assert_true(limiter.allow("k", _T0), "window 1 opens at _T0")
    # Idle past the end: the next request opens window 2 at _T0 + 15 s, so it
    # runs to _T0 + 25 s, not to the next multiple of the window.
    assert_true(limiter.allow("k", _T0 + 15 * _S), "window 2 opens at _T0 + 15 s")
    assert_false(limiter.allow("k", _T0 + 20 * _S), "inside window 2")
    assert_false(limiter.allow("k", _T0 + 25 * _S - 1), "still inside window 2")
    assert_true(limiter.allow("k", _T0 + 25 * _S), "window 3")


def test_full_budget_again_after_the_window() raises:
    var limiter = _limiter(3, 10 * _S)
    for _ in range(3):
        assert_true(limiter.allow("k", _T0), "window 1")
    assert_false(limiter.allow("k", _T0), "window 1 is spent")
    for _ in range(3):
        assert_true(limiter.allow("k", _T0 + 11 * _S), "window 2")
    assert_false(limiter.allow("k", _T0 + 11 * _S), "window 2 is spent")


def test_time_before_the_window_start_is_inside_the_window() raises:
    var limiter = _limiter(1, 10 * _S)
    assert_true(limiter.allow("k", _T0), "opens the window at _T0")
    assert_false(
        limiter.allow("k", _T0 - 3600 * _S),
        "a clock stepped back an hour stays in the open window",
    )
    assert_true(limiter.allow("k", _T0 + 10 * _S), "which ends on time")


def main() raises:
    test_budget_reports_what_it_was_built_with()
    test_smallest_budget_is_one_request_per_microsecond()
    test_limit_below_one_refused()
    test_window_below_one_microsecond_refused()
    test_requests_past_the_limit_refused()
    test_each_key_has_its_own_budget()
    test_keys_are_compared_byte_for_byte()
    test_window_ends_exactly_window_us_after_it_began()
    test_refused_requests_do_not_extend_the_window()
    test_new_window_begins_at_the_request_that_opens_it()
    test_full_budget_again_after_the_window()
    test_time_before_the_window_start_is_inside_the_window()
    print("PASS rate_limit test_fixed_window")
