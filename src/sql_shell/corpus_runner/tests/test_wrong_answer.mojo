# =============================================================================
# A wrong committed answer fails the corpus run, naming that case alone
# =============================================================================
#
# The runner's negative case, over real cases of the SQL conformance corpus.
# Two cases of the corpus cross_float64, both answered by the shell as
# DuckDB answers them, are copied into this test's scratch directory:
# limit_float64_full as committed, and topn_float64_full with its committed
# answer changed in one cell, the v of k = 4 (5.5 written as 5.25). The
# copy runs over the corpus's own tables, as the whole-corpus run reads them.
# Nothing in the corpus package is changed.
#
# What each test proves:
#   * test_the_copied_cases_as_committed_are_held: the two cases copied as
#     committed are both answered as DuckDB, with no problem, so what the
#     next test sees comes from the changed cell alone.
#   * test_one_wrong_committed_answer_fails_the_run_naming_that_case_alone:
#     with the one cell changed, the run fails with exactly one problem,
#     naming topn_float64_full and the row line that differs, the one line
#     differences.tsv would need, and that line in the failure's text; the
#     other case is still answered.
#   * test_that_difference_listed_is_held_as_a_difference: the same copy with
#     that line in differences.tsv is held, the case counted as differing.
#   Catches a runner that stops comparing answers, compares some cases only,
#   or reports a wrong answer under another case.
from std.os import makedirs
from std.testing import TestSuite, assert_equal

from corpus_runner import Lists, Report, assert_held, read_corpus, run_corpus
from runtime_paths import data_path, read_data, test_tmpdir

comptime _WORKERS = 2
comptime _CORPUS = "cross_float64"
comptime _KEPT = "limit_float64_full"
comptime _CHANGED = "topn_float64_full"
comptime _CELL_LINE = 2
comptime _COMMITTED_LINE = "4\t0\t5.5"
comptime _CHANGED_LINE = "4\t0\t5.25"
comptime _DIFFERENCE = 'line 3: got "4\\t0\\t5.5", want "4\\t0\\t5.25"'


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _assert_lines(got: List[String], want: List[String]) raises:
    var shown = String("")
    for line in got:
        shown += "\n  " + line
    assert_equal(len(got), len(want), "the lines are:" + shown)
    for i in range(len(want)):
        assert_equal(got[i], want[i])


def _changes(report: Report) -> List[String]:
    var out = List[String]()
    for c in report.changes:
        out.append(String(c))
    return out^


def _copy(name: String, change_cell: Bool) raises -> String:
    """The two cases copied into the new scratch directory `name`, the
    changed one's answer with its cell changed when `change_cell`."""
    var dir = test_tmpdir() + "/" + name + "/" + _CORPUS
    makedirs(dir)
    var stems: List[String] = [_KEPT, _CHANGED]
    for stem in stems:
        var source = "cases/" + _CORPUS + "/" + stem
        _write(dir + "/" + stem + ".sql", read_data(source + ".sql"))
        _write(dir + "/" + stem + ".tsv", read_data(source + ".tsv"))
    if change_cell:
        var lines = read_data("cases/" + _CORPUS + "/" + _CHANGED + ".tsv").split("\n")
        assert_equal(String(lines[_CELL_LINE]), _COMMITTED_LINE, "the committed answer's row of k = 4")
        var text = String("")
        for i in range(len(lines)):
            if i > 0:
                text += "\n"
            if i == _CELL_LINE:
                text += _CHANGED_LINE
            else:
                text += String(lines[i])
        _write(dir + "/" + _CHANGED + ".tsv", text)
    return dir^


def _run(dir: String, lists: Lists) raises -> Report:
    var report = Report()
    run_corpus(read_corpus(_CORPUS, dir, data_path("tables/" + _CORPUS)), lists, report, _WORKERS)
    return report^


def _failure(report: Report) -> String:
    try:
        assert_held(report)
    except e:
        return String(e)
    return String("nothing failed")


def test_the_copied_cases_as_committed_are_held() raises:
    var report = _run(_copy("as_committed", False), Lists())
    _assert_lines(report.problems, List[String]())
    _assert_lines(report.answered, [_CORPUS + "/" + _KEPT, _CORPUS + "/" + _CHANGED])


def test_one_wrong_committed_answer_fails_the_run_naming_that_case_alone() raises:
    var report = _run(_copy("one_cell", True), Lists())
    var problem = _CORPUS + "/" + _CHANGED + ": the answer differs from DuckDB's: " + _DIFFERENCE + "; no list holds it"
    var change = "differences.tsv: + " + _CORPUS + "/" + _CHANGED + "\t" + _DIFFERENCE
    _assert_lines(report.problems, [problem])
    _assert_lines(_changes(report), [change])
    _assert_lines(report.answered, [_CORPUS + "/" + _KEPT])
    _assert_lines(report.differs, List[String]())
    assert_equal(
        _failure(report),
        "1 problem(s):\n" + problem + "\n1 change(s) to the lists:\n" + change,
    )


def test_that_difference_listed_is_held_as_a_difference() raises:
    var lists = Lists()
    lists.differences[_CORPUS + "/" + _CHANGED] = String(_DIFFERENCE)
    var report = _run(_copy("listed", True), lists)
    _assert_lines(report.problems, List[String]())
    _assert_lines(report.differs, [_CORPUS + "/" + _CHANGED])
    _assert_lines(report.answered, [_CORPUS + "/" + _KEPT])
    assert_equal(_failure(report), "nothing failed")


def main() raises:
    var suite = TestSuite()
    suite.test[test_the_copied_cases_as_committed_are_held]()
    suite.test[test_one_wrong_committed_answer_fails_the_run_naming_that_case_alone]()
    suite.test[test_that_difference_listed_is_held_as_a_difference]()
    suite^.run()
