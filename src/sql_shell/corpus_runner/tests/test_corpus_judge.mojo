# =============================================================================
# The corpus runner's judgement: an outcome against the lists
# =============================================================================
#
# `judge`, `lines_of_no_case`, `stray_lines` and `assert_held` over outcomes
# and lists this test builds. Nothing here runs a query: the run of a case is
# test_corpus_run, of the whole corpus test_corpus_shell.
#
# A case is held to exactly one of: DuckDB's answer (no list line), its line
# in refusals.tsv, its line in differences.tsv, or, for a case the shell's
# gap list names, the shell's refusal in that list. A problem says what the
# case did and what the lists hold, and the report gains each line to add
# (`+`) or remove (`-`) so the lists would hold the run.
#
# What each test proves:
#   * test_a_held_outcome_is_counted_and_changes_nothing: an answer as
#     DuckDB's, a listed refusal, a listed difference and a gap refused with
#     its line are each counted once, in their own bucket, with no problem.
#   * test_an_outcome_no_list_holds_is_a_problem_with_the_line_to_add: a
#     refusal and a difference that no list holds.
#   * test_a_listed_case_answered_as_duckdb_is_a_problem_with_the_line_to_remove:
#     a case each list names that answers as DuckDB.
#   * test_an_outcome_listed_otherwise_has_both_changes: a refusal or a
#     difference with other text than listed, a difference listed as a
#     refusal, a refusal listed as a difference, and an answer, a refusal and
#     a difference each listed in both lists.
#   * test_a_failed_run_is_a_problem_that_changes_no_list: a failure is never
#     taken for a refusal, whether unlisted, listed as a refusal or a gap.
#   * test_a_gap_is_held_to_the_shells_refusal_alone: a gap refused with its
#     line is held whatever other text the lists hold; a gap the shell does as
#     the corpus's lists say (answered with no line, or refused with the text
#     refusals.tsv holds, the gap's own or another) is closed, its line to
#     remove; a gap refused otherwise is a gap line to replace; a gap answered
#     otherwise than the lists hold is the gap line to remove and the list
#     lines to change.
#   * test_lines_naming_no_case_or_no_corpus_are_problems_with_the_line_to_remove:
#     a line of each list naming a case its corpus does not hold, or a corpus
#     that is not run.
#   * test_a_report_with_a_problem_fails_with_every_problem_and_every_change:
#     the failure's whole text, and a report with no problem passes.
from std.testing import TestSuite, assert_equal, assert_true

from corpus_runner import (
    Corpus,
    CorpusTable,
    Lists,
    Outcome,
    Report,
    SqlCase,
    assert_held,
    judge,
    lines_of_no_case,
    stray_lines,
)

comptime _WRONG = 'line 2: got "2", want "1"'
comptime _OTHER = 'line 2: got "3", want "1"'


def _changes(report: Report) -> List[String]:
    var out = List[String]()
    for c in report.changes:
        out.append(String(c))
    return out^


def _assert_lines(got: List[String], want: List[String]) raises:
    var shown = String("")
    for line in got:
        shown += "\n  " + line
    assert_equal(len(got), len(want), "the lines are:" + shown)
    for i in range(len(want)):
        assert_equal(got[i], want[i])


def _failure(report: Report) -> String:
    try:
        assert_held(report)
    except e:
        return String(e)
    return String("nothing failed")


def _lists(
    refusals: List[String], differences: List[String], gaps: List[String]
) -> Lists:
    """Lists of `<key>` then `<text>`, pair by pair."""
    var out = Lists()
    var i = 0
    while i + 1 < len(refusals):
        out.refusals[refusals[i]] = refusals[i + 1]
        i += 2
    i = 0
    while i + 1 < len(differences):
        out.differences[differences[i]] = differences[i + 1]
        i += 2
    i = 0
    while i + 1 < len(gaps):
        out.gaps[gaps[i]] = gaps[i + 1]
        i += 2
    return out^


def test_a_held_outcome_is_counted_and_changes_nothing() raises:
    var lists = _lists(["c/b", "parse: no"], ["c/c", _WRONG], ["c/d", "bind: gap"])
    var report = Report()
    judge(report, "c/a", Outcome.answered(), lists)
    judge(report, "c/b", Outcome.refused("parse: no"), lists)
    judge(report, "c/c", Outcome.differs(_WRONG), lists)
    judge(report, "c/d", Outcome.refused("bind: gap"), lists)
    _assert_lines(report.answered, ["c/a"])
    _assert_lines(report.refused, ["c/b"])
    _assert_lines(report.differs, ["c/c"])
    _assert_lines(report.gaps, ["c/d"])
    _assert_lines(report.problems, List[String]())
    _assert_lines(_changes(report), List[String]())
    assert_equal(_failure(report), "nothing failed")


def test_an_outcome_no_list_holds_is_a_problem_with_the_line_to_add() raises:
    var lists = Lists()
    var report = Report()
    judge(report, "c/a", Outcome.refused("bind: no"), lists)
    judge(report, "c/b", Outcome.differs(_WRONG), lists)
    _assert_lines(
        report.problems,
        [
            "c/a: refused: bind: no; no list holds it",
            "c/b: the answer differs from DuckDB's: " + _WRONG + "; no list holds it",
        ],
    )
    _assert_lines(
        _changes(report),
        ["refusals.tsv: + c/a\tbind: no", "differences.tsv: + c/b\t" + _WRONG],
    )
    _assert_lines(report.refused, List[String]())
    _assert_lines(report.differs, List[String]())


def test_a_listed_case_answered_as_duckdb_is_a_problem_with_the_line_to_remove() raises:
    var lists = _lists(["c/a", "parse: no"], ["c/b", _WRONG], List[String]())
    var report = Report()
    judge(report, "c/a", Outcome.answered(), lists)
    judge(report, "c/b", Outcome.answered(), lists)
    _assert_lines(
        report.problems,
        [
            "c/a: answered as DuckDB; refusals.tsv lists parse: no",
            "c/b: answered as DuckDB; differences.tsv lists " + _WRONG,
        ],
    )
    _assert_lines(
        _changes(report),
        ["refusals.tsv: - c/a\tparse: no", "differences.tsv: - c/b\t" + _WRONG],
    )
    _assert_lines(report.answered, List[String]())


def test_an_outcome_listed_otherwise_has_both_changes() raises:
    var lists = _lists(
        ["c/a", "parse: old", "c/c", "parse: no", "c/d", "parse: no", "c/f", "parse: no", "c/g", "parse: no"],
        ["c/b", _OTHER, "c/d", _WRONG, "c/e", _WRONG, "c/f", _WRONG, "c/g", _WRONG],
        List[String](),
    )
    var report = Report()
    judge(report, "c/a", Outcome.refused("parse: no"), lists)
    judge(report, "c/b", Outcome.differs(_WRONG), lists)
    judge(report, "c/c", Outcome.differs(_WRONG), lists)
    judge(report, "c/d", Outcome.refused("parse: no"), lists)
    judge(report, "c/e", Outcome.refused("parse: no"), lists)
    judge(report, "c/f", Outcome.answered(), lists)
    judge(report, "c/g", Outcome.differs(_WRONG), lists)
    _assert_lines(
        report.problems,
        [
            "c/a: refused: parse: no; refusals.tsv lists parse: old",
            "c/b: the answer differs from DuckDB's: " + _WRONG + "; differences.tsv lists " + _OTHER,
            "c/c: the answer differs from DuckDB's: " + _WRONG + "; refusals.tsv lists parse: no",
            "c/d: refused: parse: no; refusals.tsv lists parse: no; differences.tsv lists " + _WRONG,
            "c/e: refused: parse: no; differences.tsv lists " + _WRONG,
            "c/f: answered as DuckDB; refusals.tsv lists parse: no; differences.tsv lists " + _WRONG,
            "c/g: the answer differs from DuckDB's: " + _WRONG + "; refusals.tsv lists parse: no; differences.tsv lists "
            + _WRONG,
        ],
    )
    _assert_lines(
        _changes(report),
        [
            "refusals.tsv: - c/a\tparse: old",
            "refusals.tsv: + c/a\tparse: no",
            "differences.tsv: - c/b\t" + _OTHER,
            "differences.tsv: + c/b\t" + _WRONG,
            "refusals.tsv: - c/c\tparse: no",
            "differences.tsv: + c/c\t" + _WRONG,
            "differences.tsv: - c/d\t" + _WRONG,
            "differences.tsv: - c/e\t" + _WRONG,
            "refusals.tsv: + c/e\tparse: no",
            "refusals.tsv: - c/f\tparse: no",
            "differences.tsv: - c/f\t" + _WRONG,
            "refusals.tsv: - c/g\tparse: no",
        ],
    )
    _assert_lines(report.answered, List[String]())
    _assert_lines(report.refused, List[String]())
    _assert_lines(report.differs, List[String]())


def test_a_failed_run_is_a_problem_that_changes_no_list() raises:
    var lists = _lists(["c/b", "the run failed: x"], List[String](), ["c/c", "the run failed: x"])
    var report = Report()
    judge(report, "c/a", Outcome.failed("the run failed: x"), lists)
    judge(report, "c/b", Outcome.failed("the run failed: x"), lists)
    judge(report, "c/c", Outcome.failed("the run failed: x"), lists)
    _assert_lines(
        report.problems, ["c/a: the run failed: x", "c/b: the run failed: x", "c/c: the run failed: x"]
    )
    _assert_lines(_changes(report), List[String]())
    _assert_lines(report.refused, List[String]())
    _assert_lines(report.gaps, List[String]())


def test_a_gap_is_held_to_the_shells_refusal_alone() raises:
    var lists = _lists(
        ["c/a", "execute: run_sql's own", "c/e", "bind: same", "c/f", "bind: listed"],
        ["c/d", _WRONG],
        [
            "c/a", "bind: gap",
            "c/b", "bind: gap",
            "c/c", "bind: gap",
            "c/d", "bind: gap",
            "c/e", "bind: same",
            "c/f", "bind: old",
        ],
    )
    var report = Report()
    judge(report, "c/a", Outcome.refused("bind: gap"), lists)
    judge(report, "c/b", Outcome.answered(), lists)
    judge(report, "c/c", Outcome.refused("bind: other"), lists)
    judge(report, "c/d", Outcome.differs(_OTHER), lists)
    judge(report, "c/e", Outcome.refused("bind: same"), lists)
    judge(report, "c/f", Outcome.refused("bind: listed"), lists)
    _assert_lines(report.gaps, ["c/a"])
    _assert_lines(
        report.problems,
        [
            "c/b: answered as DuckDB, as the corpus's lists hold it; corpus_gaps.tsv lists bind: gap",
            "c/c: refused: bind: other; corpus_gaps.tsv lists bind: gap",
            "c/d: the answer differs from DuckDB's: " + _OTHER + "; corpus_gaps.tsv lists bind: gap",
            "c/e: refused: bind: same, as the corpus's lists hold it; corpus_gaps.tsv lists bind: same",
            "c/f: refused: bind: listed, as the corpus's lists hold it; corpus_gaps.tsv lists bind: old",
        ],
    )
    _assert_lines(
        _changes(report),
        [
            "corpus_gaps.tsv: - c/b\tbind: gap",
            "corpus_gaps.tsv: - c/c\tbind: gap",
            "corpus_gaps.tsv: + c/c\tbind: other",
            "corpus_gaps.tsv: - c/d\tbind: gap",
            "differences.tsv: - c/d\t" + _WRONG,
            "differences.tsv: + c/d\t" + _OTHER,
            "corpus_gaps.tsv: - c/e\tbind: same",
            "corpus_gaps.tsv: - c/f\tbind: old",
        ],
    )
    _assert_lines(report.answered, List[String]())
    _assert_lines(report.refused, List[String]())
    _assert_lines(report.differs, List[String]())


def test_lines_naming_no_case_or_no_corpus_are_problems_with_the_line_to_remove() raises:
    var corpus = Corpus(
        "c",
        [SqlCase("a", False, "SELECT 1", "x\n1\n")],
        [CorpusTable("T", "T.parquet")],
    )
    var lists = _lists(
        ["c/gone", "parse: no", "other/a", "parse: no", "c/a", "parse: no"],
        ["c/also_gone", _WRONG, "lost/b", _WRONG],
        ["c/gap_gone", "bind: gap", "lost_too/c", "bind: gap"],
    )
    var report = Report()
    lines_of_no_case(corpus, lists, report)
    stray_lines(lists, ["c", "other"], report)
    _assert_lines(
        report.problems,
        [
            "c/gone: listed in refusals.tsv, and the corpus has no such case",
            "c/also_gone: listed in differences.tsv, and the corpus has no such case",
            "c/gap_gone: listed in corpus_gaps.tsv, and the corpus has no such case",
            "lost/b: listed in differences.tsv, and there is no corpus lost",
            "lost_too/c: listed in corpus_gaps.tsv, and there is no corpus lost_too",
        ],
    )
    _assert_lines(
        _changes(report),
        [
            "refusals.tsv: - c/gone\tparse: no",
            "differences.tsv: - c/also_gone\t" + _WRONG,
            "corpus_gaps.tsv: - c/gap_gone\tbind: gap",
            "differences.tsv: - lost/b\t" + _WRONG,
            "corpus_gaps.tsv: - lost_too/c\tbind: gap",
        ],
    )


def test_a_report_with_a_problem_fails_with_every_problem_and_every_change() raises:
    var report = Report()
    judge(report, "c/a", Outcome.refused("parse: no"), Lists())
    judge(report, "c/b", Outcome.failed("the run failed: x"), Lists())
    assert_equal(
        _failure(report),
        "2 problem(s):\n"
        + "c/a: refused: parse: no; no list holds it\n"
        + "c/b: the run failed: x\n"
        + "1 change(s) to the lists:\n"
        + "refusals.tsv: + c/a\tparse: no",
    )
    var held = Report()
    judge(held, "c/a", Outcome.answered(), Lists())
    assert_equal(_failure(held), "nothing failed")
    assert_true(len(held.answered) == 1)


def main() raises:
    var suite = TestSuite()
    suite.test[test_a_held_outcome_is_counted_and_changes_nothing]()
    suite.test[test_an_outcome_no_list_holds_is_a_problem_with_the_line_to_add]()
    suite.test[test_a_listed_case_answered_as_duckdb_is_a_problem_with_the_line_to_remove]()
    suite.test[test_an_outcome_listed_otherwise_has_both_changes]()
    suite.test[test_a_failed_run_is_a_problem_that_changes_no_list]()
    suite.test[test_a_gap_is_held_to_the_shells_refusal_alone]()
    suite.test[test_lines_naming_no_case_or_no_corpus_are_problems_with_the_line_to_remove]()
    suite.test[test_a_report_with_a_problem_fails_with_every_problem_and_every_change]()
    suite^.run()
