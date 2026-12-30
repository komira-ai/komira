# =============================================================================
# The function coverage table's text, with nothing run
# =============================================================================
#
# What each test proves:
#   * test_a_libm_fold_sums_exact_and_within_4_ulps: on a listed line,
#     `equal` and `equal_within_4_ulps` become one `equal` count in label
#     order, mixed with `differs` and alone; `differs` alone, a probe outcome,
#     an unlisted line, the comment lines and the trailing newline are
#     unchanged; a count that is not a number is refused.
#   * test_libm_lines_are_the_names_only_libm_cases_credit: a name credited
#     by cases that each call a transcendental function is listed, one also
#     credited by a case that calls none is not, and no case lists nothing.
#   * test_a_changed_table_names_each_changed_line: a changed line is its
#     committed and its measured text, an added line and a dropped line are
#     each named, and an equal table names none.
#   * test_make_date_last_day_make_timestamp_equal_duckdb: in the committed
#     function_coverage.tsv the lines of make_date, last_day and
#     make_timestamp each read equal:n, n being the number of staged cases
#     that call the name.
#   * test_the_ladder_reader_reads_each_row_shape: aliases share a line, a
#     refusal row names its family, an inline reason is named, a name held in
#     a constant is kept, and a source without the function, a row without a
#     SqlFnSpec call and a call with one argument are refused by name.
#   * test_called_names_are_the_identifiers_before_a_parenthesis: a case's
#     function names, each once, in order; a digit-led run is no name.
#   * test_a_refusal_token_is_its_leading_upper_case_name: the token of a
#     codec message is the word before its first `: `; a message whose first
#     word is not upper-case letters, digits and underscores, one with no
#     `: ` and one that starts with `: ` have none.
#   * test_the_codec_list_reads_its_lines_and_refuses_bad_ones: the
#     committed codec_refused.tsv reads as its two cases, each `equal`;
#     comments and empty lines are skipped; a line of two fields, one with an
#     empty field, a line out of byte order and a repeated case are each
#     refused with the line.
#   * test_a_listed_refusal_is_credited_with_its_outcome: a case the codec
#     refuses with the listed token takes the listed outcome; a case it
#     carries keeps its measured one.
#   * test_every_break_of_the_list_is_named: a codec refusal the list lacks,
#     a listed case the codec carries, a case listed under another token and
#     a listed name that is no case are each named, all in one message, word
#     for word; a codec refusal whose message names no token is still a
#     refusal the list lacks, never a carried case; a measurement count that
#     is not the case count is refused.
#   * test_the_table_counts_outcomes_and_probes_by_line: a line's outcome is
#     the count of each outcome of the cases that call it, sorted; a probed
#     line takes its probe; a name held in a constant is `internal`; a row no
#     case calls is `no_case`; a common name with no row is a probed NO_ROW
#     line; the libm names come with the table; probes that are not one per
#     line are refused.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira_sql_conformance.function_coverage import (
    TABLE_HEADER,
    CaseRun,
    CodecRefused,
    DoorMeasured,
    NameLine,
    called_names,
    case_names,
    changed_lines,
    coverage_table,
    credited_outcomes,
    fold_libm_outcomes,
    ladder_rows,
    libm_line_names,
    read_codec_refused,
    refusal_token,
)
from runtime_paths import read_data


def _raised(text: String) -> String:
    """What `read_codec_refused(text)` raises; "" when it reads."""
    try:
        _ = read_codec_refused(text)
    except e:
        return String(e)
    return String("")


def test_a_libm_fold_sums_exact_and_within_4_ulps() raises:
    var table = (
        "# a comment\tequal_within_4_ulps:1\n"
        "sin\tFNK_MATH_FN\t-\tyes\t1\tequal_within_4_ulps:1\n"
        "cos\tFNK_MATH_FN\t-\tyes\t3\tequal:1,equal_within_4_ulps:2\n"
        "ln\tFNK_MATH_FN\t-\tyes\t3\tdiffers:1,equal:1,equal_within_4_ulps:1\n"
        "exp\tFNK_MATH_FN\t-\tyes\t1\tdiffers:1\n"
        "nextafter\tFNK_REFUSED\t_R_MATH2\t-\t1\tprobe:refused_bind\n"
        "tan\tFNK_MATH_FN\t-\tyes\t1\tequal_within_4_ulps:1\n"
    )
    var names: List[String] = ["sin", "cos", "ln", "exp", "nextafter"]
    assert_equal(
        fold_libm_outcomes(table, names),
        "# a comment\tequal_within_4_ulps:1\n"
        "sin\tFNK_MATH_FN\t-\tyes\t1\tequal:1\n"
        "cos\tFNK_MATH_FN\t-\tyes\t3\tequal:3\n"
        "ln\tFNK_MATH_FN\t-\tyes\t3\tdiffers:1,equal:2\n"
        "exp\tFNK_MATH_FN\t-\tyes\t1\tdiffers:1\n"
        "nextafter\tFNK_REFUSED\t_R_MATH2\t-\t1\tprobe:refused_bind\n"
        "tan\tFNK_MATH_FN\t-\tyes\t1\tequal_within_4_ulps:1\n",
    )
    assert_equal(fold_libm_outcomes(table, List[String]()), table)
    var caught = False
    try:
        _ = fold_libm_outcomes("sin\tFNK_MATH_FN\t-\tyes\t1\tequal:x\n", names)
    except:
        caught = True
    assert_true(caught, "an equal count that is not a number is refused")


def test_libm_lines_are_the_names_only_libm_cases_credit() raises:
    var runs = List[CaseRun]()
    runs.append(CaseRun("sin", ["sin", "round"], True, "equal"))
    runs.append(CaseRun("cos", ["cos"], True, "equal_within_4_ulps"))
    runs.append(CaseRun("round", ["round"], False, "equal"))
    runs.append(CaseRun("sin_again", ["sin"], True, "equal"))
    var names = libm_line_names(runs)
    assert_equal(len(names), 2)
    assert_equal(names[0], "sin")
    assert_equal(names[1], "cos")
    assert_equal(len(libm_line_names(List[CaseRun]())), 0)


def test_a_changed_table_names_each_changed_line() raises:
    var committed = "# h\na\tFNK_X\tno_case\nb\tFNK_X\tequal:1\nc\tFNK_X\tequal:1\n"
    var measured = "# h\na\tFNK_X\tequal:2\nb\tFNK_X\tequal:1\nd\tFNK_X\tdiffers:1\n"
    assert_equal(
        changed_lines(committed, measured),
        "- a\tFNK_X\tno_case\n+ a\tFNK_X\tequal:2\n+ d\tFNK_X\tdiffers:1\n- c\tFNK_X\tequal:1\n",
    )
    assert_equal(changed_lines(committed, committed), "")


def _table_line(table: String, name: String) -> String:
    """The line of `table` for `name`, or an empty string."""
    for line in table.split("\n"):
        if String(line).startswith(name + "\t"):
            return String(line)
    return String("")


def _staged_cases_calling(name: String) raises -> Int:
    var n = 0
    var names = case_names()
    for i in range(len(names)):
        var query = String("")
        for line in read_data("sql/" + names[i] + ".sql").split("\n"):
            if not String(line).startswith("--"):
                query += String(line) + "\n"
        var calls = called_names(query)
        for j in range(len(calls)):
            if calls[j] == name:
                n += 1
                break
    return n


def test_make_date_last_day_make_timestamp_equal_duckdb() raises:
    var committed = read_data("function_coverage.tsv")
    var wanted = List[String]()
    wanted.append("make_date")
    wanted.append("last_day")
    wanted.append("make_timestamp")
    for i in range(len(wanted)):
        var line = _table_line(committed, wanted[i])
        var n = _staged_cases_calling(wanted[i])
        assert_true(n > 0, wanted[i] + " has staged cases")
        var fields = line.split("\t")
        var outcome = String(fields[len(fields) - 1]) if len(fields) > 0 else String("")
        if outcome != "equal:" + String(n):
            assert_true(
                False,
                wanted[i]
                + " is not equal to DuckDB over its "
                + String(n)
                + " staged cases in function_coverage.tsv; its line is: "
                + line,
            )


def _def_source(rows: String) -> String:
    return (
        "x\ndef sql_scalar_fn_spec(name: String) -> SqlFnSpec:\n"
        + rows
        + "    return SqlFnSpec()\ndef sql_date_part_unit(name: String):\n"
    )


def test_the_ladder_reader_reads_each_row_shape() raises:
    var rows = ladder_rows(
        _def_source(
            "    if name == \"upper\" or name == \"ucase\": return SqlFnSpec(FNK_STRING_FN, STRFN_UPPER, 1, 1)\n"
            "    # if name == \"commented\": return SqlFnSpec(FNK_STRING_FN, X, 1, 1)\n"
            "    if name == \"nextafter\": return SqlFnSpec(FNK_REFUSED, _R_MATH2)\n"
            "    if name == \"odd\": return SqlFnSpec(FNK_REFUSED, \"inline reason\")\n"
            "    if name == CAST_DESUGAR_NAME: return SqlFnSpec(FNK_DESUGAR, DSG_CAST, 1, 2)\n"
        )
    )
    assert_equal(len(rows), 4)
    assert_equal(len(rows[0].names), 2)
    assert_equal(rows[0].names[0], "upper")
    assert_equal(rows[0].names[1], "ucase")
    assert_equal(rows[0].kind, "FNK_STRING_FN")
    assert_equal(rows[0].family, "-")
    assert_equal(rows[1].names[0], "nextafter")
    assert_equal(rows[1].kind, "FNK_REFUSED")
    assert_equal(rows[1].family, "_R_MATH2")
    assert_equal(rows[2].family, "inline")
    assert_equal(rows[3].names[0], "$CAST_DESUGAR_NAME")
    assert_equal(rows[3].kind, "FNK_DESUGAR")

    var caught = False
    try:
        _ = ladder_rows("no table here")
    except e:
        caught = "sql_scalar_fn_spec is not in the source text" in String(e)
    assert_true(caught, "a source without the function is refused")
    caught = False
    try:
        _ = ladder_rows(_def_source("    if name == \"x\": return 1\n"))
    except e:
        caught = "a row without a SqlFnSpec call" in String(e)
    assert_true(caught, "a row without a SqlFnSpec call is refused")
    caught = False
    try:
        _ = ladder_rows(_def_source("    if name == \"x\": return SqlFnSpec()\n"))
    except e:
        caught = "one argument" in String(e)
    assert_true(caught, "a call with one argument is refused")


def test_called_names_are_the_identifiers_before_a_parenthesis() raises:
    var names = called_names(
        "SELECT k, Date_Part('dow', t), upper(s), upper(u), 2(x), a_1(y) FROM T WHERE k IN(1,2)"
    )
    assert_equal(len(names), 4)
    assert_equal(names[0], "date_part")
    assert_equal(names[1], "upper")
    assert_equal(names[2], "a_1")
    assert_equal(names[3], "in")
    assert_equal(len(called_names("SELECT k FROM T")), 0)


def test_a_refusal_token_is_its_leading_upper_case_name() raises:
    assert_equal(refusal_token("PLAN_WIRE_TOO_DEEP: this message nests: deeply"), "PLAN_WIRE_TOO_DEEP")
    assert_equal(refusal_token("X9_Y: z"), "X9_Y")
    assert_equal(refusal_token("SQL bind error: no column"), "")
    assert_equal(refusal_token("Plan_Wire: lower case"), "")
    assert_equal(refusal_token("PLAN_WIRE_TOO_DEEP"), "")
    assert_equal(refusal_token(": PLAN_WIRE_TOO_DEEP"), "")


def test_the_codec_list_reads_its_lines_and_refuses_bad_ones() raises:
    var committed = read_codec_refused(read_data("codec_refused.tsv"))
    assert_equal(len(committed), 2)
    assert_equal(committed[0].case_name, "last_day_of_make_date")
    assert_equal(committed[0].token, "PLAN_WIRE_TOO_DEEP")
    assert_equal(committed[0].outcome, "equal")
    assert_equal(committed[1].case_name, "make_date_null_argument")
    assert_equal(committed[1].token, "PLAN_WIRE_INCOMPARABLE_LITERAL")
    assert_equal(committed[1].outcome, "equal")
    var read = read_codec_refused("# a\tcomment\n\na\tT_A\tequal\nb\tT_B\tdiffers\n")
    assert_equal(len(read), 2)
    assert_equal(read[1].case_name, "b")
    assert_equal(read[1].outcome, "differs")
    assert_equal(len(read_codec_refused("")), 0)
    assert_equal(
        _raised("a\tT_A\n"),
        "CODEC_REFUSED_LINE: not case, refusal and outcome, tab-separated: a\tT_A",
    )
    assert_equal(
        _raised("a\t\tequal\n"),
        "CODEC_REFUSED_LINE: not case, refusal and outcome, tab-separated: a\t\tequal",
    )
    assert_equal(
        _raised("b\tT_B\tequal\na\tT_A\tequal\n"),
        "CODEC_REFUSED_LINE: not after `b` in byte order: a\tT_A\tequal",
    )
    assert_equal(
        _raised("a\tT_A\tequal\na\tT_B\tequal\n"),
        "CODEC_REFUSED_LINE: not after `a` in byte order: a\tT_B\tequal",
    )


def _names() -> List[String]:
    return ["deep", "plain", "literal"]


def _measured() -> List[DoorMeasured]:
    var out = List[DoorMeasured]()
    out.append(DoorMeasured(codec="PLAN_WIRE_TOO_DEEP", detail="PLAN_WIRE_TOO_DEEP: nests"))
    out.append(DoorMeasured("differs"))
    out.append(DoorMeasured(codec="PLAN_WIRE_INCOMPARABLE_LITERAL", detail="PLAN_WIRE_INCOMPARABLE_LITERAL: null"))
    return out^


def _credit_error(listed: List[CodecRefused]) -> String:
    try:
        _ = credited_outcomes(_names(), _measured(), listed)
    except e:
        return String(e)
    return String("")


def test_a_listed_refusal_is_credited_with_its_outcome() raises:
    var listed = List[CodecRefused]()
    listed.append(CodecRefused("deep", "PLAN_WIRE_TOO_DEEP", "equal"))
    listed.append(CodecRefused("literal", "PLAN_WIRE_INCOMPARABLE_LITERAL", "equal_within_4_ulps"))
    var outcomes = credited_outcomes(_names(), _measured(), listed)
    assert_equal(len(outcomes), 3)
    assert_equal(outcomes[0], "equal")
    assert_equal(outcomes[1], "differs")
    assert_equal(outcomes[2], "equal_within_4_ulps")


def test_every_break_of_the_list_is_named() raises:
    var listed = List[CodecRefused]()
    listed.append(CodecRefused("gone", "PLAN_WIRE_TOO_DEEP", "equal"))
    listed.append(CodecRefused("literal", "PLAN_WIRE_TOO_DEEP", "equal"))
    listed.append(CodecRefused("plain", "PLAN_WIRE_TOO_DEEP", "equal"))
    assert_equal(
        _credit_error(listed),
        "CODEC_REFUSED_LIST: codec_refused.tsv is not what the plan codec does:"
        "\n  `deep` is refused by the plan codec and not listed, so nothing runs it: PLAN_WIRE_TOO_DEEP: nests"
        "\n    add the line `deep<TAB>PLAN_WIRE_TOO_DEEP<TAB><its outcome through run_sql>`,"
        " which src/sql_shell/sql_run/tests/test_sql_run_beside_run_plan.mojo runs"
        "\n  `plain` is listed (PLAN_WIRE_TOO_DEEP) and the plan codec carries it, measured differs:"
        " delete its line"
        "\n  `literal` is listed as PLAN_WIRE_TOO_DEEP and the plan codec refuses it as"
        " PLAN_WIRE_INCOMPARABLE_LITERAL: PLAN_WIRE_INCOMPARABLE_LITERAL: null"
        "\n  `gone` is listed and is no staged case: delete its line",
    )
    var tokenless = List[DoorMeasured]()
    tokenless.append(DoorMeasured(codec="", detail="a refusal that names no token"))
    var one: List[String] = ["plain"]
    var caught_tokenless = String("")
    try:
        _ = credited_outcomes(one, tokenless, List[CodecRefused]())
    except e:
        caught_tokenless = String(e)
    assert_equal(
        caught_tokenless,
        "CODEC_REFUSED_LIST: codec_refused.tsv is not what the plan codec does:"
        "\n  `plain` is refused by the plan codec and not listed, so nothing runs it: a refusal that names no token"
        "\n    add the line `plain<TAB><TAB><its outcome through run_sql>`, which src/sql_shell/sql_run/tests/test_sql_run_beside_run_plan.mojo runs",
    )
    var short: List[String] = ["deep"]
    var caught = String("")
    try:
        _ = credited_outcomes(short, _measured(), List[CodecRefused]())
    except e:
        caught = String(e)
    assert_equal(caught, "CODEC_REFUSED_LIST: 1 cases and 3 measurements")


def test_the_table_counts_outcomes_and_probes_by_line() raises:
    var lines = List[NameLine]()
    lines.append(NameLine("$CAST_DESUGAR_NAME", "FNK_DESUGAR", "-"))
    lines.append(NameLine("cos", "FNK_MATH_FN", "-"))
    lines.append(NameLine("initcap", "NO_ROW", "-"))
    lines.append(NameLine("nextafter", "FNK_REFUSED", "_R_MATH2"))
    lines.append(NameLine("upper", "FNK_STRING_FN", "-"))
    lines.append(NameLine("zz_unused", "FNK_STRING_FN", "-"))
    assert_false(lines[0].is_probed())
    assert_false(lines[1].is_probed())
    assert_true(lines[2].is_probed())
    assert_true(lines[3].is_probed())
    var runs = List[CaseRun]()
    runs.append(CaseRun("cos_a", ["cos"], True, "equal_within_4_ulps"))
    runs.append(CaseRun("cos_b", ["cos", "upper"], True, "equal"))
    runs.append(CaseRun("upper_a", ["upper"], False, "differs"))
    var probes: List[String] = ["", "", "refused_bind", "ok", "", ""]
    var m = coverage_table(lines, runs, probes)
    assert_equal(
        m.table,
        String(TABLE_HEADER)
        + "$CAST_DESUGAR_NAME\tFNK_DESUGAR\t-\t-\t0\tinternal\n"
        + "cos\tFNK_MATH_FN\t-\tyes\t2\tequal:1,equal_within_4_ulps:1\n"
        + "initcap\tNO_ROW\t-\tyes\t0\tprobe:refused_bind\n"
        + "nextafter\tFNK_REFUSED\t_R_MATH2\t-\t0\tprobe:ok\n"
        + "upper\tFNK_STRING_FN\t-\tyes\t2\tdiffers:1,equal:1\n"
        + "zz_unused\tFNK_STRING_FN\t-\t-\t0\tno_case\n",
    )
    assert_equal(len(m.libm_names), 1)
    assert_equal(m.libm_names[0], "cos")
    var caught = String("")
    try:
        _ = coverage_table(lines, runs, List[String]())
    except e:
        caught = String(e)
    assert_equal(caught, "0 probe outcomes for 6 lines")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
