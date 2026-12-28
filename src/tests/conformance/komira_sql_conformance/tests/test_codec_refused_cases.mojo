# =============================================================================
# The scalar_fn cases the plan codec refuses, run through run_sql
# =============================================================================
#
# What each test proves:
#   * test_the_codec_refuses_exactly_the_listed_cases: every staged case is
#     bound, encoded and decoded here as libkomira would, and the cases the
#     codec refuses, each with its token, are exactly the lines of
#     codec_refused.tsv; the failure message names each case to add and each
#     line to delete.
#   * test_each_listed_case_answers_through_run_sql_as_its_line_says: each
#     listed case runs through run_sql over the corpus's tables T and E and
#     ends as its line's outcome says (DuckDB's answer, compared as the
#     function coverage table compares it).
#   * test_only_a_bound_plan_the_codec_refuses_is_selected: of a case that
#     does not parse, one whose column is not there, one the codec carries
#     and the two committed refusals, only the two are selected, each with
#     the codec's token as the first word of its message.

from std.testing import TestSuite, assert_equal, assert_true

from function_coverage_lowered.engine_measure import (
    codec_refusals,
    engine_outcome,
    new_context,
)
from komira_sql_conformance.function_coverage import (
    StagedCase,
    read_codec_refused,
    staged_case,
    staged_cases,
)
from runtime_paths import read_data


def test_the_codec_refuses_exactly_the_listed_cases() raises:
    var listed = read_codec_refused(read_data("codec_refused.tsv"))
    var found = codec_refusals(staged_cases())
    var missing = String("")
    for i in range(len(found)):
        var listed_as = String("")
        for j in range(len(listed)):
            if listed[j].case_name == found[i].case_name:
                listed_as = listed[j].token
        if listed_as != found[i].token:
            missing += "\n  add `" + found[i].case_name + "` as " + found[i].token + ": " + found[i].message
    for j in range(len(listed)):
        var refused = False
        for i in range(len(found)):
            if found[i].case_name == listed[j].case_name and found[i].token == listed[j].token:
                refused = True
        if not refused:
            missing += "\n  delete `" + listed[j].case_name + "` (" + listed[j].token + "): the codec does not refuse it so"
    if missing.byte_length() > 0:
        assert_true(False, "codec_refused.tsv is not the cases the plan codec refuses:" + missing)


def test_each_listed_case_answers_through_run_sql_as_its_line_says() raises:
    var listed = read_codec_refused(read_data("codec_refused.tsv"))
    var ctx = new_context()
    for i in range(len(listed)):
        var outcome = engine_outcome(ctx, staged_case(listed[i].case_name))
        assert_equal(outcome, listed[i].outcome, listed[i].case_name + " through run_sql")


def test_only_a_bound_plan_the_codec_refuses_is_selected() raises:
    var cases = List[StagedCase]()
    cases.append(StagedCase("no_parse", "SELECT k FROM T GROUP k", "", False))
    cases.append(StagedCase("no_column", "SELECT nosuch FROM T", "", False))
    cases.append(staged_case("upper"))
    cases.append(staged_case("last_day_of_make_date"))
    cases.append(staged_case("make_date_null_argument"))
    var found = codec_refusals(cases)
    assert_equal(len(found), 2)
    assert_equal(found[0].case_name, "last_day_of_make_date")
    assert_equal(found[0].token, "PLAN_WIRE_TOO_DEEP")
    assert_true(found[0].message.startswith("PLAN_WIRE_TOO_DEEP: "), found[0].message)
    assert_equal(found[1].case_name, "make_date_null_argument")
    assert_equal(found[1].token, "PLAN_WIRE_INCOMPARABLE_LITERAL")
    assert_true(found[1].message.startswith("PLAN_WIRE_INCOMPARABLE_LITERAL: "), found[1].message)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
