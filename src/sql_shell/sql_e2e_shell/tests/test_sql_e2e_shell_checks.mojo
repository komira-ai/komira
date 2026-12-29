# The shell door of the corpus runner fed wrong answers, wrong refusal lists and
# wrong gap lists: each must be reported, named, word for word, and an agreeing
# case must pass.
#
# Catches: an answer from the shell that differs from DuckDB's taken for a pass;
# a comparison of text instead of values (`1.50` against `1.5`), one that
# misses a wrong cell, ignores row order or another column name;
# a refusal not listed taken for a pass, a listed refusal the shell answers or
# words otherwise taken for a pass; counts that drop a case; a shell opened on
# a directory with no table; a resident twin that is not added to the shell's
# catalog from memory; a gap case the shell answers, refuses with other words,
# or that is not listed, taken for a pass; and a gap line naming no case
# ignored when the whole corpus is run, or reported when one capability is.

from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from sql_shell import SqlShell
from sql_e2e import Corpus, Gap, Refusal, SqlCase
from sql_e2e_shell import check_case_shell, check_corpus_shell, open_shell

# One row read from a file: the shell answers it (a query with no FROM reads
# a resident batch, which the shell refuses).
comptime _ONE = "-- one row\nSELECT 1 AS n FROM nulls LIMIT 1\n"
comptime _TWO_IDS = "SELECT id FROM nulls WHERE id < 2 ORDER BY id ASC NULLS LAST"
# One row from a resident twin: the shell refuses it.
comptime _TWIN = "SELECT 1 AS n FROM lj_customer_mem LIMIT 1"
comptime _NO_TABLE = "SELECT n FROM no_such_table ORDER BY n ASC NULLS LAST"


def _shell_refusal_of(mut shell: SqlShell, sql: String) -> String:
    """The text the shell refuses `sql` with, or empty when it answers."""
    try:
        _ = shell.run(sql)
    except refusal:
        return refusal.message
    return String()


def _twin_corpus(gap: String) -> Corpus:
    """A corpus of one case, `twin`, answered `n 1`, with the shell gap
    `gap` for it."""
    var corpus = Corpus()
    corpus.cases.append(SqlCase("twin", _TWIN, "n\n1\n"))
    corpus.gaps.append(Gap("twin", gap, 7))
    return corpus^


def test_the_shell_answer_is_held_to_duckdbs() raises:
    var shell = open_shell(String("tables"))
    assert_false(Bool(check_case_shell(shell, SqlCase("x", _ONE, "n\n1\n"), None)))
    var wrong = check_case_shell(shell, SqlCase("x", _ONE, "n\n2\n"), None)
    assert_true(Bool(wrong))
    assert_true(wrong.value().startswith("x: komira's answer differs from DuckDB's: "), wrong.value())


def test_an_answer_equal_by_value_passes() raises:
    var shell = open_shell(String("tables"))
    assert_false(Bool(check_case_shell(shell, SqlCase("x", _ONE, "n\n1\n"), None)))
    # 1.50 and 1.5 are the same DOUBLE.
    var f = SqlCase("x", "SELECT CAST(1.5 AS DOUBLE) AS f FROM nulls LIMIT 1", "f\n1.50\n")
    assert_false(Bool(check_case_shell(shell, f, None)))
    assert_false(Bool(check_case_shell(shell, SqlCase("x", _TWO_IDS, "id\n0\n1\n"), None)))


def test_a_wrong_answer_is_reported() raises:
    var shell = open_shell(String("tables"))
    var prefix = String("x: komira's answer differs from DuckDB's: ")
    # A wrong cell, a missing row, an extra row.
    for answer in [String("n\n2\n"), String("n\n"), String("n\n1\n1\n")]:
        var p = check_case_shell(shell, SqlCase("x", _ONE, answer), None)
        assert_true(Bool(p), answer)
        assert_true(p.value().startswith(prefix), p.value())
    # The same rows in another order.
    var swapped = check_case_shell(shell, SqlCase("x", _TWO_IDS, "id\n1\n0\n"), None)
    assert_true(Bool(swapped))
    assert_true(swapped.value().startswith(prefix), swapped.value())
    # Another column name: DuckDB's answer does not read under komira's schema.
    var renamed = check_case_shell(shell, SqlCase("x", _ONE, "m\n1\n"), None)
    assert_true(Bool(renamed))
    assert_true(renamed.value().startswith(prefix + "duckdb_tsv: column 1 is 'm'"), renamed.value())


def test_the_shell_holds_the_resident_twins_in_memory() raises:
    var shell = open_shell(String("tables"))
    for name in [String("lj_customer"), String("lj_orders")]:
        assert_equal(shell.catalog.table_of(name + "_mem").source.kind_name(), "in_memory")
        assert_equal(shell.catalog.table_of(name).source.kind_name(), "parquet")
    assert_false(shell.catalog.has(String("nulls_mem")))


def test_the_shell_is_held_to_the_refusal_list() raises:
    var shell = open_shell(String("tables"))
    var message = _shell_refusal_of(shell, _NO_TABLE)
    assert_true(message.startswith("bind: "), message)
    var refused = SqlCase("x", _NO_TABLE, "n\n")
    assert_false(Bool(check_case_shell(shell, refused, message)))
    var unlisted = check_case_shell(shell, refused, None)
    assert_true(Bool(unlisted))
    assert_equal(unlisted.value(), "x: refused, and not listed in refusals.tsv: " + message)
    var other = check_case_shell(shell, refused, String("bind: another reason"))
    assert_true(Bool(other))
    assert_equal(
        other.value(),
        "x: refused with \"" + message + "\", refusals.tsv lists \"bind: another reason\"",
    )
    var answered = check_case_shell(shell, SqlCase("x", _ONE, "n\n1\n"), String("bind: a listed reason"))
    assert_true(Bool(answered))
    assert_equal(answered.value(), "x: listed as refused (bind: a listed reason), but komira answered")
    assert_false(Bool(check_case_shell(shell, SqlCase("x", _ONE, "n\n1\n"), None)))


def test_a_shell_needs_a_table() raises:
    with assert_raises(contains="sql_e2e: no .parquet table in tree/cases"):
        _ = open_shell(String("tree/cases"))


def test_the_report_counts_each_case_once() raises:
    var shell = open_shell(String("tables"))
    var corpus = Corpus()
    corpus.problems.append("corpus: a problem of the corpus")
    corpus.cases.append(SqlCase("good", _ONE, "n\n1\n"))
    corpus.cases.append(SqlCase("refused", _NO_TABLE, "n\n"))
    corpus.cases.append(SqlCase("wrong", _ONE, "n\n2\n"))
    corpus.refusals.append(Refusal("refused", _shell_refusal_of(shell, _NO_TABLE)))
    var report = check_corpus_shell(shell, corpus)
    assert_equal(report.answered, 1)
    assert_equal(report.refused, 1)
    assert_equal(report.gaps, 0)
    assert_equal(len(report.problems), 2)
    assert_equal(report.problems[0], "corpus: a problem of the corpus")
    assert_true(report.problems[1].startswith("wrong: komira's answer differs from DuckDB's: "), report.problems[1])


def test_a_gap_the_shell_refuses_as_listed_passes() raises:
    var shell = open_shell(String("tables"))
    var gap = _shell_refusal_of(shell, _TWIN)
    assert_true(gap.startswith("bind: "), gap)
    var report = check_corpus_shell(shell, _twin_corpus(gap))
    assert_equal(len(report.problems), 0, report.problems[0] if len(report.problems) > 0 else "")
    assert_equal(report.answered, 0)
    assert_equal(report.gaps, 1)


def test_a_gap_the_shell_answers_is_a_problem() raises:
    var shell = open_shell(String("tables"))
    var corpus = Corpus()
    corpus.cases.append(SqlCase("one", _ONE, "n\n1\n"))
    corpus.gaps.append(Gap("one", "bind: a reason", 4))
    var report = check_corpus_shell(shell, corpus)
    assert_equal(len(report.problems), 1)
    assert_equal(
        report.problems[0],
        "one: listed in shell_gaps.tsv as refused by the shell (bind: a reason), but the shell answered",
    )


def test_a_gap_the_shell_words_otherwise_is_a_problem() raises:
    var shell = open_shell(String("tables"))
    var gap = _shell_refusal_of(shell, _TWIN)
    var report = check_corpus_shell(shell, _twin_corpus("bind: another reason"))
    assert_equal(len(report.problems), 1)
    assert_equal(
        report.problems[0],
        "twin: the shell refused with \"" + gap + "\", shell_gaps.tsv lists \"bind: another reason\"",
    )


def test_a_shell_refusal_the_gap_list_does_not_hold_is_a_problem() raises:
    var shell = open_shell(String("tables"))
    var gap = _shell_refusal_of(shell, _TWIN)
    var corpus = Corpus()
    corpus.cases.append(SqlCase("twin", _TWIN, "n\n1\n"))
    var report = check_corpus_shell(shell, corpus)
    assert_equal(len(report.problems), 1)
    assert_equal(report.problems[0], "twin: refused, and not listed in refusals.tsv: " + gap)


def test_a_gap_line_for_no_case_is_a_problem_of_the_whole_corpus_only() raises:
    var shell = open_shell(String("tables"))
    var corpus = Corpus()
    corpus.cases.append(SqlCase("one", _ONE, "n\n1\n"))
    corpus.gaps.append(Gap("missing", "bind: a reason", 9))
    var whole = check_corpus_shell(shell, corpus)
    assert_equal(len(whole.problems), 1)
    assert_equal(whole.problems[0], "shell_gaps.tsv line 9: missing: a shell gap for no case")
    var part = check_corpus_shell(shell, corpus, False)
    assert_equal(len(part.problems), 0)
    assert_equal(part.answered, 1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
