# =============================================================================
# test_fixed_window.mojo — the fixed-window budget and the bounded per-key
#   limiter.
# =============================================================================
#
# Every test passes the time itself; none reads a clock. `_T0` is an
# arbitrary instant of a monotonic clock, in microseconds.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from rate_limit import FixedWindow, FixedWindowLimiter


comptime _T0: Int64 = 1_800_000_000_000_000
comptime _S: Int64 = 1_000_000


def _limiter(limit: Int, window_us: Int64) raises -> FixedWindowLimiter:
    return FixedWindowLimiter(FixedWindow(limit, window_us), 1000, 64)


def _refusal(limit: Int, window_us: Int64, max_keys: Int, max_key_bytes: Int) -> String:
    """The text the constructors raise, or "" when they build."""
    try:
        _ = FixedWindowLimiter(FixedWindow(limit, window_us), max_keys, max_key_bytes)
    except e:
        return String(e)
    return String("")


def test_budget_reports_what_it_was_built_with() raises:
    var w = FixedWindow(3, 10 * _S)
    assert_equal(w.limit(), 3)
    assert_equal(w.window_us(), 10 * _S)
    var limiter = FixedWindowLimiter(w, 7, 9)
    assert_equal(limiter.window().limit(), 3)
    assert_equal(limiter.window().window_us(), 10 * _S)
    assert_equal(limiter.max_keys(), 7)
    assert_equal(limiter.max_key_bytes(), 9)
    assert_equal(limiter.held_keys(), 0)


def test_smallest_budget_is_one_request_per_microsecond() raises:
    var limiter = _limiter(1, 1)
    assert_true(limiter.allow("k", _T0), "the one request of the window")
    assert_false(limiter.allow("k", _T0), "a second in the same microsecond")
    assert_true(limiter.allow("k", _T0 + 1), "the next microsecond's window")


def test_limit_below_one_refused() raises:
    var text = "RateLimitError: the limit must be at least 1"
    assert_equal(_refusal(0, 10 * _S, 1, 1), text)
    assert_equal(_refusal(-1, 10 * _S, 1, 1), text)


def test_window_below_one_microsecond_refused() raises:
    var text = "RateLimitError: the window must be at least 1 microsecond"
    assert_equal(_refusal(3, 0, 1, 1), text)
    assert_equal(_refusal(3, -1, 1, 1), text)


def test_bounds_below_one_refused() raises:
    assert_equal(
        _refusal(3, 10 * _S, 0, 1), "RateLimitError: max_keys must be at least 1"
    )
    assert_equal(
        _refusal(3, 10 * _S, 1, 0),
        "RateLimitError: max_key_bytes must be at least 1",
    )
    assert_equal(_refusal(1, 1, 1, 1), "", "the smallest bounds build")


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


def test_time_never_runs_backwards() raises:
    var limiter = _limiter(1, 10 * _S)
    assert_true(limiter.allow("k", _T0), "opens the window at _T0")
    assert_false(limiter.allow("k", _T0 + 9 * _S), "inside the window")
    # An earlier instant counts as the latest one seen (_T0 + 9 s): it neither
    # reopens the window nor holds it open past its end.
    assert_false(limiter.allow("k", _T0 - 3600 * _S), "an earlier instant")
    assert_true(limiter.allow("other", _T0 - 3600 * _S), "a new key opens at _T0 + 9 s")
    assert_true(limiter.allow("k", _T0 + 10 * _S), "k's window ends on time")
    assert_false(
        limiter.allow("other", _T0 + 18 * _S),
        "other's window opened at _T0 + 9 s, the latest instant, not earlier",
    )
    assert_true(limiter.allow("other", _T0 + 19 * _S), "and ends 10 s after it")


def test_key_longer_than_the_bound_refused_and_not_held() raises:
    var limiter = FixedWindowLimiter(FixedWindow(5, 10 * _S), 10, 4)
    assert_true(limiter.allow("abcd", _T0), "a key of exactly max_key_bytes")
    assert_false(limiter.allow("abcde", _T0), "one byte longer is refused")
    assert_false(limiter.allow("abcde", _T0), "every time")
    assert_false(limiter.allow("ééé", _T0), "the bound counts bytes, not letters")
    assert_equal(limiter.held_keys(), 1, "only the key that fits is held")


def test_ended_windows_are_dropped() raises:
    var limiter = _limiter(1, 10 * _S)
    for i in range(5):
        assert_true(limiter.allow("k" + String(i), _T0 + Int64(i) * _S), "opens")
    assert_equal(limiter.held_keys(), 5)
    assert_true(limiter.allow("late", _T0 + 12 * _S), "a request at _T0 + 12 s")
    # k0, k1 and k2 opened at or before _T0 + 2 s, so their windows ended.
    assert_equal(limiter.held_keys(), 3, "k3, k4 and late are left")
    assert_true(limiter.allow("other", _T0 + 30 * _S), "a request at _T0 + 30 s")
    assert_equal(limiter.held_keys(), 1, "only the new key is left")


def test_full_table_drops_the_earliest_window_for_a_new_key() raises:
    var limiter = FixedWindowLimiter(FixedWindow(1, 60 * _S), 3, 64)
    assert_true(limiter.allow("a", _T0), "a opens at _T0")
    assert_true(limiter.allow("b", _T0 + 1 * _S), "b opens at _T0 + 1 s")
    assert_true(limiter.allow("c", _T0 + 2 * _S), "c opens at _T0 + 2 s")
    assert_false(limiter.allow("a", _T0 + 3 * _S), "a is spent")
    # The table is full: d takes the place of a, whose window opened first.
    assert_true(limiter.allow("d", _T0 + 3 * _S), "a new key when full")
    assert_equal(limiter.held_keys(), 3, "never more than max_keys")
    assert_false(limiter.allow("b", _T0 + 4 * _S), "b is still counted")
    assert_false(limiter.allow("c", _T0 + 4 * _S), "c is still counted")
    assert_false(limiter.allow("d", _T0 + 4 * _S), "d is counted")
    # a was dropped, so it comes back with a whole budget (and drops b).
    assert_true(limiter.allow("a", _T0 + 4 * _S), "a starts over")
    assert_true(limiter.allow("b", _T0 + 5 * _S), "b was dropped for a")
    assert_equal(limiter.held_keys(), 3)


def test_many_keys_stay_within_the_bound() raises:
    var limiter = FixedWindowLimiter(FixedWindow(2, 60 * _S), 4, 64)
    # A thousand distinct keys inside one window: the table never grows past
    # four, and the four latest keys are the ones still counted.
    for i in range(1000):
        assert_true(limiter.allow("k" + String(i), _T0), "each new key is allowed")
        assert_true(limiter.held_keys() <= 4, "held keys stay within max_keys")
    for i in range(996, 1000):
        assert_true(limiter.allow("k" + String(i), _T0), "second request")
        assert_false(limiter.allow("k" + String(i), _T0), "third is over 2")


def main() raises:
    test_budget_reports_what_it_was_built_with()
    test_smallest_budget_is_one_request_per_microsecond()
    test_limit_below_one_refused()
    test_window_below_one_microsecond_refused()
    test_bounds_below_one_refused()
    test_requests_past_the_limit_refused()
    test_each_key_has_its_own_budget()
    test_keys_are_compared_byte_for_byte()
    test_window_ends_exactly_window_us_after_it_began()
    test_refused_requests_do_not_extend_the_window()
    test_new_window_begins_at_the_request_that_opens_it()
    test_full_budget_again_after_the_window()
    test_time_never_runs_backwards()
    test_key_longer_than_the_bound_refused_and_not_held()
    test_ended_windows_are_dropped()
    test_full_table_drops_the_earliest_window_for_a_new_key()
    test_many_keys_stay_within_the_bound()
    print("PASS rate_limit test_fixed_window")
