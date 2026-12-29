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
# another cell count, or a header named otherwise; and a listed line of
# differences.tsv taken as held by a line that is not it, but where the
# host's rule makes the listed row line alike, or not taken as held there.

from std.memory import bitcast
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira_corpus_answer import (
    AnswerRule,
    answer_difference,
    cells_alike,
    corpus_float_text,
    is_reference_host,
    listed_difference_holds,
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


# ---------------------------------------------------------------------------
# A listed line held
# ---------------------------------------------------------------------------

comptime _COS = "SELECT k, cos(d) FROM T"
comptime _HEADER = String('header: got "k\\tmath_fn", want "k\\tcos(d)"')
comptime _WANT = String("k\tcos(d)\n9\t1.0\n")


def _math_fn(cell: String) -> String:
    """An answer whose header names its column otherwise and whose one row
    holds `cell`."""
    return String("k\tmath_fn\n9\t") + cell + "\n"


def _listed(ulps: Int) -> String:
    """The reference host's line for an answer `ulps` past DuckDB's 1.0."""
    return answer_difference(_math_fn(_one(_ONE + UInt64(ulps))), _WANT).value()


def test_a_line_holds_the_listed_line_it_equals() raises:
    var listed = _listed(1)
    assert_true(listed_difference_holds(listed, listed, _reference(_COS)))
    assert_true(listed_difference_holds(listed, listed, _other_host(_COS)))
    assert_true(listed_difference_holds(_HEADER, _HEADER, _reference(_COS)))


def test_on_the_reference_host_only_the_listed_line_holds() raises:
    var rule = _reference(_COS)
    assert_false(listed_difference_holds(_HEADER, _listed(1), rule))
    assert_false(listed_difference_holds("", 'line 2: got "1", want "1.0"', rule))
    assert_false(listed_difference_holds(_listed(1), _HEADER, rule))


def test_off_it_the_listed_line_less_a_row_part_the_rule_makes_alike_holds() raises:
    var rule = _other_host(_COS)
    # This host answers DuckDB's 1.0 exactly where the reference host was
    # 1 ulp off: only the header differs, the listed line's header part.
    assert_true(listed_difference_holds(_HEADER, _listed(1), rule))
    assert_true(listed_difference_holds(_HEADER, _listed(4), rule))
    # A listed line with no header part is held by no line at all.
    var row_only = answer_difference("k\n" + _one(_ONE + 1) + "\n", "k\n1.0\n").value()
    assert_true(listed_difference_holds("", row_only, rule))
    assert_false(listed_difference_holds(_HEADER, row_only, rule))


def test_off_it_a_row_part_the_rule_does_not_make_alike_still_holds_only_itself() raises:
    var rule = _other_host(_COS)
    # 5 ulp is past the rule; a case calling no transcendental function
    # has no ulps to give.
    assert_false(listed_difference_holds(_HEADER, _listed(5), rule))
    assert_false(listed_difference_holds(_HEADER, _listed(1), _other_host(_TWICE)))
    # The header part left must be the listed one, word for word.
    assert_false(
        listed_difference_holds('header: got "k\\tcos", want "k\\tcos(d)"', _listed(1), rule)
    )
    # A row line still not alike is not the listed line: it does not hold.
    assert_false(listed_difference_holds(_HEADER + '; line 20: got "x", want "y"', _listed(1), rule))
    # A listed line with no row part is held only by itself.
    assert_false(listed_difference_holds("", _HEADER, rule))
    # A row one answer lacks is never alike.
    assert_false(listed_difference_holds("", 'line 3: got no line, want ""', rule))
    assert_false(listed_difference_holds("", 'line 3: got "", want no line', rule))


def test_a_row_part_is_read_as_the_json_strings_the_line_shows() raises:
    var rule = _other_host(_COS)
    # Every escape the line writes reads back as its byte: the two sides
    # are the same row line, so it is alike.
    var esc = String('"a\\tb\\"c\\\\d\\u0001\\b\\f\\r\\u001f"')
    assert_true(listed_difference_holds("", "line 2: got " + esc + ", want " + esc, rule))
    # A row line read with an escape lost is another line, not alike.
    assert_false(listed_difference_holds("", 'line 2: got "a\\tb", want "a b"', rule))


def test_a_listed_line_this_module_does_not_write_holds_only_itself() raises:
    var rule = _other_host(_COS)
    var bad: List[String] = [
        'header: got "x", want "y"',
        'header: got "x", want "y"; ',
        'header: got x, want "y"; line 2: got "1", want "1"',
        'header: got "x" want "y"; line 2: got "1", want "1"',
        'header: got "x", want y; line 2: got "1", want "1"',
        'header: got "x", want "y" line 2: got "1", want "1"',
        'row 2: got "1", want "1"',
        'line : got "1", want "1"',
        'line 2 got "1", want "1"',
        'line 2: got 1, want "1"',
        'line 2: got "1" want "1"',
        'line 2: got "1", want 1',
        'line 2: got "1", want "1" and more',
        'line 2: got "1", want "1',
        'line 2: got "1", want "1\\',
        'line 2: got "\\q", want "\\q"',
        'line 2: got "\\u01ab", want "\\u01ab"',
        'line 2: got "\\u0g01", want "\\u0g01"',
        'line 2: got "\\u00g1", want "\\u00g1"',
        'line 2: got "\\u001g", want "\\u001g"',
        'line 2: got "\\u00AB", want "\\u00AB"',
        'line 2: got "\\u00ab", want "\\u00ab"',
        'line 2: got "\\u00a',
        "",
    ]
    for i in range(len(bad)):
        assert_false(listed_difference_holds("x", bad[i], rule), bad[i])
        assert_true(listed_difference_holds(bad[i], bad[i], rule), bad[i])


def test_the_reference_host_is_linux_x86_64_and_a_libm_oracle_host() raises:
    assert_equal(
        is_reference_host(),
        CompilationTarget.is_linux() and CompilationTarget.is_x86(),
    )
    if is_reference_host():
        assert_true(is_oracle_host(), "the reference host runs the oracle's libm")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
