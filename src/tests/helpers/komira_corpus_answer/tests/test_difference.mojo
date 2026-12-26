# The corpus's difference line, and the rule a host holds a cell of an answer
# to (komira_corpus_answer/difference.mojo).
#
# Defects these catch: a difference line that shows a line unescaped or counts
# the final LF wrongly; on the reference host (linux-x86_64), a NaN of the
# other sign or a DOUBLE a few ulp off taken as alike; on another host, a NaN
# of the other sign not taken as alike, a transcendental case's DOUBLE within
# 4 ulp not taken as alike; and on another host anything else taken as alike:
# a DOUBLE 5 ulp off, a DOUBLE 1 ulp off in a case that calls no
# transcendental function, -0.0 for 0.0, -inf for inf, a NaN for a number, an
# integer, a decimal or a text cell that reads as a nearby DOUBLE, a line with
# another cell count, or a header named otherwise.

from std.memory import bitcast
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira_corpus_answer import (
    AnswerRule,
    answer_difference,
    cells_alike,
    corpus_float_text,
    is_reference_host,
)
from komira_plan_harness import is_oracle_host

# ---------------------------------------------------------------------------
# The difference line
# ---------------------------------------------------------------------------


def _diff(got: String, want: String) -> String:
    var d = answer_difference(got, want)
    if d:
        return d.value()
    return String("<equal>")


def test_equal_answers_have_no_difference() raises:
    assert_false(Bool(answer_difference("h\n1\n", "h\n1\n")))
    assert_false(Bool(answer_difference("", "")))


def test_a_header_that_differs_is_shown_alone() raises:
    assert_equal(_diff("x\n1\n", "y\n1\n"), 'header: got "x", want "y"')


def test_a_row_line_that_differs_is_shown_with_its_line_number() raises:
    assert_equal(_diff("h\n1\n2\n", "h\n1\n3\n"), 'line 3: got "2", want "3"')
    assert_equal(_diff("h\n1\n", "h\n2\n"), 'line 2: got "1", want "2"')


def test_a_header_and_a_row_line_that_differ_are_joined_by_semicolon_space() raises:
    assert_equal(_diff("x\n1\n", "y\n2\n"), 'header: got "x", want "y"; line 2: got "1", want "2"')


def test_a_line_one_text_lacks_is_no_line_and_the_final_lf_counts() raises:
    # `h\n1` has no final LF, so its third piece does not exist.
    assert_equal(_diff("h\n1", "h\n1\n"), 'line 3: got no line, want ""')
    assert_equal(_diff("h\n1\n", "h\n1"), 'line 3: got "", want no line')
    assert_equal(_diff("h\n1\n", "h\n1\n2\n"), 'line 3: got "", want "2"')
    assert_equal(_diff("", "h\n"), 'header: got "", want "h"; line 2: got no line, want ""')


def test_a_line_is_shown_as_a_json_string_with_tab_quote_backslash_and_control_bytes_escaped() raises:
    var got = String("h\n") + 'a\tb"c\\d' + chr(1) + chr(8) + chr(12) + "\r" + chr(31) + chr(127) + "é\n"
    assert_equal(
        _diff(got, "h\nz\n"),
        'line 2: got "a\\tb\\"c\\\\d\\u0001\\b\\f\\r\\u001f' + chr(127) + 'é", want "z"',
    )
    assert_equal(_diff("h\n\t\n", "h\n\n"), 'line 2: got "\\t", want ""')


# ---------------------------------------------------------------------------
# The rule a host holds a cell to
# ---------------------------------------------------------------------------

comptime _ACOS = "SELECT k, acos(d) FROM T"
comptime _TWICE = "SELECT k, d * 2 FROM T"


def _other_host(query: String) -> AnswerRule:
    return AnswerRule.of_case(query, False)


def _reference(query: String) -> AnswerRule:
    return AnswerRule.of_case(query, True)


def _one(bits: UInt64) -> String:
    """The corpus spelling of the DOUBLE with these bits."""
    return corpus_float_text(bits, False)


comptime _ONE: UInt64 = 0x3FF0000000000000  # 1.0


def _held(got_cell: String, want_cell: String, query: String, reference: Bool) -> String:
    """The difference line of a one-row answer `k, y` whose `y` is
    `got_cell` beside DuckDB's `want_cell`, under the rule for `query` on the
    reference host or another."""
    var rule = AnswerRule.of_case(query, reference)
    var d = answer_difference(
        "k\ty\n0\t" + got_cell + "\n", "k\ty\n0\t" + want_cell + "\n", rule
    )
    if d:
        return d.value()
    return String("<equal>")


def test_on_the_reference_host_a_nan_of_the_other_sign_differs() raises:
    assert_equal(_held("nan", "-nan", _TWICE, True), 'line 2: got "0\\tnan", want "0\\t-nan"')
    assert_equal(_held("-nan", "nan", _ACOS, True), 'line 2: got "0\\t-nan", want "0\\tnan"')


def test_on_the_reference_host_a_transcendental_double_one_ulp_off_differs() raises:
    var got = _one(_ONE + 1)
    assert_equal(
        _held(got, "1.0", _ACOS, True),
        'line 2: got "0\\t' + got + '", want "0\\t1.0"',
    )


def test_on_another_host_a_nan_is_alike_a_nan_of_either_sign() raises:
    assert_equal(_held("nan", "-nan", _TWICE, False), "<equal>")
    assert_equal(_held("-nan", "nan", _TWICE, False), "<equal>")
    assert_equal(_held("nan", "-nan", _ACOS, False), "<equal>")


def test_on_another_host_a_nan_is_not_alike_a_number_or_an_infinity() raises:
    assert_equal(_held("nan", "1.0", _ACOS, False), 'line 2: got "0\\tnan", want "0\\t1.0"')
    assert_equal(_held("-nan", "-inf", _ACOS, False), 'line 2: got "0\\t-nan", want "0\\t-inf"')
    assert_equal(_held("NaN", "nan", _ACOS, False), 'line 2: got "0\\tNaN", want "0\\tnan"')


def test_on_another_host_a_transcendental_double_within_4_ulps_is_alike() raises:
    assert_equal(_held(_one(_ONE + 4), "1.0", _ACOS, False), "<equal>")
    assert_equal(_held("1.0", _one(_ONE + 4), _ACOS, False), "<equal>")
    assert_equal(_held(_one(_ONE + 1), "1.0", _ACOS, False), "<equal>")
    # Shortest spellings that are no exact decimal of their DOUBLE.
    var tenth: UInt64 = 0x3FB999999999999A  # 0.1
    assert_equal(_held(_one(tenth + 3), "0.1", _ACOS, False), "<equal>")
    assert_equal(_held("-0.8414709848078965", _one(0xBFEAED548F090CEE + 2), _ACOS, False), "<equal>")


def test_on_another_host_a_transcendental_double_5_ulps_off_differs() raises:
    var got = _one(_ONE + 5)
    assert_equal(
        _held(got, "1.0", _ACOS, False),
        'line 2: got "0\\t' + got + '", want "0\\t1.0"',
    )


def test_on_another_host_a_double_1_ulp_off_differs_in_a_case_calling_no_transcendental() raises:
    var got = _one(_ONE + 1)
    assert_equal(
        _held(got, "1.0", _TWICE, False),
        'line 2: got "0\\t' + got + '", want "0\\t1.0"',
    )


def test_on_another_host_signed_zeros_and_infinities_keep_their_sign() raises:
    assert_equal(_held("-0.0", "0.0", _ACOS, False), 'line 2: got "0\\t-0.0", want "0\\t0.0"')
    assert_equal(_held("0.0", "-0.0", _ACOS, False), 'line 2: got "0\\t0.0", want "0\\t-0.0"')
    assert_equal(_held("-inf", "inf", _ACOS, False), 'line 2: got "0\\t-inf", want "0\\tinf"')
    assert_equal(_held("inf", "-inf", _ACOS, False), 'line 2: got "0\\tinf", want "0\\t-inf"')


def test_on_another_host_only_a_double_as_the_corpus_spells_one_takes_the_tolerance() raises:
    # Integers 1 apart read as the same DOUBLE above 2^53; a decimal at its
    # scale is not a shortest spelling; text and the harness's own NULL and
    # NaN spellings are no DOUBLE.
    assert_equal(
        _held("9007199254740993", "9007199254740992", _ACOS, False),
        'line 2: got "0\\t9007199254740993", want "0\\t9007199254740992"',
    )
    assert_equal(_held("1.50", "1.5", _ACOS, False), 'line 2: got "0\\t1.50", want "0\\t1.5"')
    assert_equal(_held("1.5", "1.50", _ACOS, False), 'line 2: got "0\\t1.5", want "0\\t1.50"')
    assert_equal(_held("abc", "abd", _ACOS, False), 'line 2: got "0\\tabc", want "0\\tabd"')
    assert_equal(_held("\\N", "1.0", _ACOS, False), 'line 2: got "0\\t\\\\N", want "0\\t1.0"')


def test_on_another_host_a_line_with_another_cell_count_differs() raises:
    var rule = _other_host(_ACOS)
    var d = answer_difference("k\ty\n0\tnan\textra\n", "k\ty\n0\t-nan\n", rule)
    assert_equal(d.value(), 'line 2: got "0\\tnan\\textra", want "0\\t-nan"')


def test_on_another_host_the_header_is_held_byte_for_byte_and_the_first_line_not_alike_is_shown() raises:
    var rule = _other_host(_ACOS)
    var got = String("k\tacos\n0\tnan\n1\t") + _one(_ONE + 2) + "\n2\t2.0\n"
    var want = String("k\tacos(d)\n0\t-nan\n1\t1.0\n2\t3.0\n")
    assert_equal(
        answer_difference(got, want, rule).value(),
        'header: got "k\\tacos", want "k\\tacos(d)"; line 4: got "2\\t2.0", want "2\\t3.0"',
    )
    assert_equal(
        answer_difference("k\n1\nnan\n", "k\n1\n-nan\n2\n", rule).value(),
        'line 4: got "", want "2"',
    )


def test_cells_alike_holds_each_rule() raises:
    assert_true(cells_alike("1.0", "1.0", AnswerRule()))
    assert_false(cells_alike("nan", "-nan", AnswerRule()))
    assert_true(cells_alike("nan", "-nan", _other_host(_TWICE)))
    assert_false(cells_alike(_one(_ONE + 3), "1.0", _reference(_ACOS)))
    assert_true(cells_alike(_one(_ONE + 3), "1.0", _other_host(_ACOS)))


def test_the_reference_host_is_linux_x86_64_and_a_libm_oracle_host() raises:
    assert_equal(
        is_reference_host(),
        CompilationTarget.is_linux() and CompilationTarget.is_x86(),
    )
    if is_reference_host():
        assert_true(is_oracle_host(), "the reference host runs the oracle's libm")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
