# =============================================================================
# Which SQL scalar functions run through libkomira, and which only bind
# =============================================================================
#
# What each test proves:
#   * test_function_table_is_what_libkomira_measures: every `scalar_fn` case
#     is bound here and run by the published libkomira over the corpus's
#     tables T and E and compared with the answer the pinned DuckDB gave it,
#     the cases the plan codec refuses are credited with their
#     codec_refused.tsv outcome, every refused or unrowed name is probed, and
#     the resulting table (function_coverage.tsv, one line per name of
#     sql_scalar_fn_spec and of the common-analysis list) is exactly the
#     committed file. A function that starts or stops running, a row added or
#     removed, and a case added to the corpus each change a line and fail it;
#     the failure message holds each changed line (`- ` committed, `+ `
#     measured) to apply to the file. Where the oracle runs (linux-x86_64)
#     the table is held byte for byte; elsewhere both tables are first folded
#     on the lines whose every case calls a transcendental function
#     (fold_libm_outcomes), as libm_rule holds such an answer within 4 ulp
#     there.
#   * test_the_codec_refuses_exactly_the_listed_cases: every staged case is
#     bound, encoded and decoded in this process as libkomira would, and the
#     cases the codec refuses, each with its token, are exactly the lines of
#     codec_refused.tsv; the failure message names each case to add and each
#     line to delete.
#   * test_only_a_bound_plan_the_codec_refuses_is_selected: of a case that
#     does not parse, one whose column is not there, one the codec carries
#     and the two committed refusals, only the two are selected, each with
#     the codec's token as the first word of its message.
#   * test_a_codec_refusal_the_list_lacks_fails_by_name: run through
#     libkomira with no list, each committed codec refusal fails the
#     measurement naming the case and libkomira's token.
#   * test_a_listed_case_the_codec_carries_fails_by_name: a case listed as a
#     codec refusal that libkomira answers fails the measurement naming it.
#   * test_every_moved_case_differs_on_the_wrong_row_library: over the
#     wrong-row stand-in, whose every call answers, every case not listed in
#     codec_refused.tsv ends as a difference from DuckDB's answer (`differs`,
#     or `unreadable` where DuckDB's text does not read at the stand-in's
#     column types), never as equal and never as a refusal.
#   * test_the_comparison_is_not_vacuous: a case's own answer compares equal;
#     one changed value, a missing row and an added row do not, in both row
#     orders; a float one step away is equal within ulps and not exactly.
#   * test_timestamp_and_list_answers_are_compared_by_value: a TIMESTAMP
#     answer (date_trunc) and a list-of-strings answer (string_split) compare
#     equal to DuckDB's text; a timestamp one microsecond or one day off, a
#     list item changed, an item split in two, and the list of one empty
#     string read as the empty list do not.
#   * test_probe_names_the_step_that_refused: a name with no row stops at
#     bind, a name that runs answers ok.
#   * test_a_refusal_is_named_by_its_step: a case that does not parse, one
#     that does not bind, and libkomira's refusal of to_hex (to_hex_m) at execute each
#     end as `refused_<step>`; each libkomira step number has its name.
#   * test_every_staged_case_is_run: each case has a SQL text and an answer,
#     and the run covers all of them.

from std.testing import TestSuite, assert_equal, assert_true

from arrow.schema import RecordBatch
from function_coverage_linked.door_measure import (
    case_runs,
    codec_refusals,
    door_outcome,
    door_outcomes,
    door_probe,
    libkomira_step_name,
    measure_through_door,
    with_corpus_tables,
)
from komira_plan_harness import is_oracle_host
from komira_sql_conformance.function_coverage import (
    TABLE_HEADER,
    CodecRefused,
    StagedCase,
    changed_lines,
    compare_answer,
    fold_libm_outcomes,
    read_codec_refused,
    staged_case,
    staged_cases,
)
from komira_sql_door import SqlDoor, open_wrong_row
from runtime_paths import data_path, read_data


def _door() raises -> SqlDoor:
    return with_corpus_tables(SqlDoor.open(workers=2))


def _listed() raises -> List[CodecRefused]:
    return read_codec_refused(read_data("codec_refused.tsv"))


def _batch(mut door: SqlDoor, sql: String) raises -> RecordBatch:
    return door.ask(sql).only_batch()


def _runs_error(cases: List[StagedCase], listed: List[CodecRefused]) raises -> String:
    var door = _door()
    try:
        _ = case_runs(cases, door_outcomes(door, cases), listed)
    except e:
        return String(e)
    return String("")


def test_function_table_is_what_libkomira_measures() raises:
    var door = _door()
    var m = measure_through_door(door, read_data("sql_fn_table.mojo"), _listed())
    var measured = m.table.copy()
    var committed = read_data("function_coverage.tsv")
    var where = String("")
    if not is_oracle_host():
        measured = fold_libm_outcomes(measured, m.libm_names)
        committed = fold_libm_outcomes(committed, m.libm_names)
        where = " (measured off the oracle host: commit a table measured on linux-x86_64)"
    if measured != committed:
        assert_true(
            False,
            "function_coverage.tsv is not what libkomira measures" + where + "; the"
            " lines that change it are\n<<<<\n"
            + changed_lines(committed, measured) + ">>>>",
        )


def test_the_codec_refuses_exactly_the_listed_cases() raises:
    var listed = _listed()
    var found = codec_refusals(_door(), staged_cases())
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


def test_only_a_bound_plan_the_codec_refuses_is_selected() raises:
    var cases = List[StagedCase]()
    cases.append(StagedCase("no_parse", "SELECT k FROM T GROUP k", "", False))
    cases.append(StagedCase("no_column", "SELECT nosuch FROM T", "", False))
    cases.append(staged_case("upper"))
    cases.append(staged_case("last_day_of_make_date"))
    cases.append(staged_case("make_date_null_argument"))
    var found = codec_refusals(_door(), cases)
    assert_equal(len(found), 2)
    assert_equal(found[0].case_name, "last_day_of_make_date")
    assert_equal(found[0].token, "PLAN_WIRE_TOO_DEEP")
    assert_true(found[0].message.startswith("PLAN_WIRE_TOO_DEEP: "), found[0].message)
    assert_equal(found[1].case_name, "make_date_null_argument")
    assert_equal(found[1].token, "PLAN_WIRE_INCOMPARABLE_LITERAL")
    assert_true(found[1].message.startswith("PLAN_WIRE_INCOMPARABLE_LITERAL: "), found[1].message)


def test_a_codec_refusal_the_list_lacks_fails_by_name() raises:
    var listed = _listed()
    assert_true(len(listed) > 0, "codec_refused.tsv lists the cases the codec refuses")
    for i in range(len(listed)):
        var cases = List[StagedCase]()
        cases.append(staged_case(listed[i].case_name))
        var error = _runs_error(cases, List[CodecRefused]())
        assert_true(error.startswith("CODEC_REFUSED_LIST: "), error)
        assert_true(
            ("`" + listed[i].case_name + "` is refused by the plan codec and not listed") in error, error
        )
        assert_true(("<TAB>" + listed[i].token + "<TAB>") in error, error)
        # With its line, the case is credited with the line's outcome.
        var door = _door()
        var one = List[CodecRefused]()
        one.append(listed[i].copy())
        var runs = case_runs(cases, door_outcomes(door, cases), one)
        assert_equal(runs[0].outcome, listed[i].outcome)


def test_a_listed_case_the_codec_carries_fails_by_name() raises:
    var cases = List[StagedCase]()
    cases.append(staged_case("upper"))
    var listed = List[CodecRefused]()
    listed.append(CodecRefused("upper", "PLAN_WIRE_TOO_DEEP", "equal"))
    assert_equal(
        _runs_error(cases, listed),
        "CODEC_REFUSED_LIST: codec_refused.tsv is not what the plan codec does:"
        "\n  `upper` is listed (PLAN_WIRE_TOO_DEEP) and the plan codec carries it, measured equal:"
        " delete its line",
    )


def test_every_moved_case_differs_on_the_wrong_row_library() raises:
    var listed = _listed()
    var door = with_corpus_tables(open_wrong_row(data_path("standin/wrong_row.lib")))
    var cases = staged_cases()
    var moved = 0
    var wrong = String("")
    for i in range(len(cases)):
        var is_listed = False
        for j in range(len(listed)):
            if listed[j].case_name == cases[i].name:
                is_listed = True
        if is_listed:
            continue
        moved += 1
        var m = door_outcome(door, cases[i])
        if m.by_codec:
            wrong += "\n  " + cases[i].name + ": refused by the plan codec: " + m.detail
        elif m.outcome != "differs" and m.outcome != "unreadable":
            wrong += "\n  " + cases[i].name + ": " + m.outcome
    assert_equal(moved, len(cases) - len(listed))
    if wrong.byte_length() > 0:
        assert_true(False, "over the wrong-row stand-in these cases did not end as a difference:" + wrong)


def test_the_comparison_is_not_vacuous() raises:
    var door = _door()
    var batch = _batch(door, "SELECT k, upper(s) FROM T")
    var tsv = read_data("duckdb/upper.tsv")
    assert_equal(compare_answer(batch, tsv, False, 0), "")
    assert_true(compare_answer(batch, tsv.replace("ABC", "ABD"), False, 0) != "", "a value changed")
    assert_true(compare_answer(batch, tsv.replace("12\tABCDEFGH\n", ""), False, 0) != "", "a row missing")
    assert_true(compare_answer(batch, tsv + "99\tZ\n", False, 0) != "", "a row added")
    var by_k = _batch(door, "SELECT k, upper(s) FROM T ORDER BY k")
    assert_true(compare_answer(by_k, tsv, True, 0) != "", "ordered: DuckDB's rows are in text order, not k order")
    assert_equal(compare_answer(by_k, tsv, False, 0), "")
    var sqrt = _batch(door, "SELECT k, sqrt(d) FROM T WHERE k = 2")
    assert_equal(compare_answer(sqrt, "k\tsqrt(d)\n2\t10.0\n", False, 0), "")
    assert_true(
        compare_answer(sqrt, "k\tsqrt(d)\n2\t10.000000000000002\n", False, 0) != "",
        "one step away is not equal exactly",
    )
    assert_equal(compare_answer(sqrt, "k\tsqrt(d)\n2\t10.000000000000002\n", False, 4), "")


def test_timestamp_and_list_answers_are_compared_by_value() raises:
    var door = _door()
    var tb = _batch(door, "SELECT k, date_trunc('hour', t) FROM T")
    var hour = read_data("duckdb/date_trunc_hour.tsv")
    assert_equal(compare_answer(tb, hour, False, 0), "")
    assert_true(
        compare_answer(tb, hour.replace("0\t2015-09-04 12:00:00", "0\t2015-09-04 12:00:00.000001"), False, 0) != "",
        "a timestamp one microsecond off",
    )
    assert_true(
        compare_answer(tb, hour.replace("0\t2015-09-04 12:00:00", "0\t2015-09-05 12:00:00"), False, 0) != "",
        "a timestamp one day off",
    )
    var sb = _batch(door, "SELECT k, string_split(s, ',') FROM T")
    var lists = read_data("duckdb/string_split_comma.tsv")
    assert_equal(compare_answer(sb, lists, False, 0), "")
    assert_true(compare_answer(sb, lists.replace("[a, b]", "[a, c]"), False, 0) != "", "an item changed")
    assert_true(compare_answer(sb, lists.replace("[a, b]", "['a, b']"), False, 0) != "", "two items read as one")
    assert_true(compare_answer(sb, lists.replace("[abc]", "[ab, c]"), False, 0) != "", "one item read as two")
    assert_true(compare_answer(sb, lists.replace("0\t['']", "0\t[]"), False, 0) != "", "[''] is not []")


def test_probe_names_the_step_that_refused() raises:
    var door = _door()
    assert_equal(door_probe(door, "zzz_not_a_function"), "refused_bind")
    assert_equal(door_probe(door, "abs"), "ok")


def test_a_refusal_is_named_by_its_step() raises:
    var door = _door()
    var no_parse = StagedCase("no_parse", "SELECT k FROM T GROUP k", "", False)
    assert_equal(door_outcome(door, no_parse).outcome, "refused_parse")
    var no_bind = StagedCase("no_bind", "SELECT nosuch FROM T", "", False)
    assert_equal(door_outcome(door, no_bind).outcome, "refused_bind")
    var m = door_outcome(door, staged_case("to_hex_m"))
    assert_true(not m.by_codec, m.detail)
    assert_equal(m.outcome, "refused_execute")
    assert_equal(libkomira_step_name(0), "decode")
    assert_equal(libkomira_step_name(1), "parse")
    assert_equal(libkomira_step_name(2), "bind")
    assert_equal(libkomira_step_name(3), "optimize")
    assert_equal(libkomira_step_name(4), "lower")
    assert_equal(libkomira_step_name(5), "execute")
    assert_equal(libkomira_step_name(6), "step_6")
    assert_equal(libkomira_step_name(-1), "step_-1")


def test_every_staged_case_is_run() raises:
    var cases = staged_cases()
    assert_true(len(cases) > 250, "the scalar_fn corpus is staged")
    for i in range(len(cases)):
        assert_true(cases[i].sql.byte_length() > 0, cases[i].name)
        assert_true(cases[i].tsv.byte_length() > 0, cases[i].name)
    var door = _door()
    assert_equal(len(door_outcomes(door, cases)), len(cases))
    assert_true(String(TABLE_HEADER).startswith("#"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
