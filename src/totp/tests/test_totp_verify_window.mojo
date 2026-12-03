# =============================================================================
# test_totp_verify_window.mojo — totp_verify accepts one step either side and
# nothing further.
# =============================================================================
#
# The seed is RFC 6238's SHA-256 seed; at 1111111111 s the current step is
# 37037037 (1111111110..1111111139 s). The codes of steps -2 to +2 around it
# are five distinct values (pinned below, computed with an independent
# HMAC-SHA256), so each refusal is a real refusal. What each case catches:
# - steps -1, 0 and +1 accepted, steps -2 and +2 refused: a window of zero, of
#   two, or one-sided;
# - the window is in steps, not seconds: at the first and the last second of
#   the step the same codes are accepted and refused;
# - near time zero no step before counter 0 is tried: step -1's code is
#   refused at 0..29 s, while steps 0 and 1 are accepted;
# - exact match only: a code without its leading zero, with a seventh digit,
#   a space, a sign, the empty string and 000000 are refused;
# - another secret's current code is refused;
# - TOTP_SKEW_STEPS says one.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from totp import TOTP_SKEW_STEPS, totp_generate, totp_verify


def _rfc_seed() -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(String("12345678901234567890123456789012").as_bytes()))
    return out^


comptime T: Int64 = 1111111111
comptime STEP_START: Int64 = 1111111110
comptime STEP_END: Int64 = 1111111139

# The codes of steps -2, -1, 0, +1 and +2 around T.
comptime CODE_M2: String = "122905"
comptime CODE_M1: String = "084774"
comptime CODE_0: String = "062674"
comptime CODE_P1: String = "267535"
comptime CODE_P2: String = "096086"


def test_pinned_codes_are_the_neighbouring_steps() raises:
    var seed = _rfc_seed()
    assert_equal(totp_generate(Span(seed), T - 60), CODE_M2)
    assert_equal(totp_generate(Span(seed), T - 30), CODE_M1)
    assert_equal(totp_generate(Span(seed), T), CODE_0)
    assert_equal(totp_generate(Span(seed), T + 30), CODE_P1)
    assert_equal(totp_generate(Span(seed), T + 60), CODE_P2)


def _check_window_at(t: Int64) raises:
    var seed = _rfc_seed()
    assert_true(totp_verify(Span(seed), CODE_M1, t))
    assert_true(totp_verify(Span(seed), CODE_0, t))
    assert_true(totp_verify(Span(seed), CODE_P1, t))
    assert_false(totp_verify(Span(seed), CODE_M2, t))
    assert_false(totp_verify(Span(seed), CODE_P2, t))


def test_one_step_either_side_accepted_two_refused() raises:
    _check_window_at(T)
    assert_equal(TOTP_SKEW_STEPS, Int64(1))


def test_window_is_in_steps_not_seconds() raises:
    _check_window_at(STEP_START)
    _check_window_at(STEP_END)
    # One second later the window has moved a step: -1 is now refused and +2
    # accepted.
    var seed = _rfc_seed()
    assert_false(totp_verify(Span(seed), CODE_M1, STEP_END + 1))
    assert_true(totp_verify(Span(seed), CODE_P2, STEP_END + 1))


def test_no_step_before_counter_zero() raises:
    var seed = _rfc_seed()
    # Steps -1, 0 and 1 have codes 635627, 920136 and 119246.
    assert_false(totp_verify(Span(seed), "635627", Int64(0)))
    assert_false(totp_verify(Span(seed), "635627", Int64(29)))
    assert_true(totp_verify(Span(seed), "920136", Int64(0)))
    assert_true(totp_verify(Span(seed), "119246", Int64(29)))


def test_exact_match_only() raises:
    var seed = _rfc_seed()
    # CODE_M1 is 084774.
    assert_false(totp_verify(Span(seed), "84774", T))
    assert_false(totp_verify(Span(seed), "0847740", T))
    assert_false(totp_verify(Span(seed), "084774 ", T))
    assert_false(totp_verify(Span(seed), " 084774", T))
    assert_false(totp_verify(Span(seed), "+62674", T))
    assert_false(totp_verify(Span(seed), "", T))
    assert_false(totp_verify(Span(seed), "000000", T))


def test_another_secret_refused() raises:
    var other = List[UInt8]()
    other.extend(Span(String("another secret of twenty").as_bytes()))
    var seed = _rfc_seed()
    assert_equal(totp_generate(Span(other), T), "212577")
    assert_true(totp_verify(Span(other), "212577", T))
    assert_false(totp_verify(Span(seed), "212577", T))
    assert_false(totp_verify(Span(other), CODE_0, T))


def main() raises:
    test_pinned_codes_are_the_neighbouring_steps()
    test_one_step_either_side_accepted_two_refused()
    test_window_is_in_steps_not_seconds()
    test_no_step_before_counter_zero()
    test_exact_match_only()
    test_another_secret_refused()
    print("PASS totp test_totp_verify_window")
