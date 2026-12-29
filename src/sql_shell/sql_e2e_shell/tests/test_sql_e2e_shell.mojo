# The corpus run end to end through the SQL shell: every case of cases/ over
# komira_test_oracle's datasets and the regression tables, held to the pinned
# DuckDB's answer by value and in row order, or refused with exactly the text
# refusals.tsv lists. A case the shell does not answer yet is listed in
# shell_gaps.tsv with the shell's refusal, word for word, and is held to that
# text (its answer through run_sql is test_sql_e2e_run_sql's); every line of
# shell_gaps.tsv names a case.
#
# Catches: a case the shell answers otherwise than DuckDB, or refuses without
# the gap list holding its refusal; a gap the shell has closed, or words
# otherwise; a gap line left naming no case; an answer otherwise than
# DuckDB's (a wrong value, a missing or extra row, rows in another order,
# another column name), from a libkomira whose every call succeeds; a refusal that is not listed, or a listed one komira
# now answers or words otherwise; a case staged without its answer or an
# answer without its case; a corpus staged short (it must hold every file of
# cases/); and a runner that reports nothing when one answer is wrong.

from std.sys.defines import get_defined_int
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from sql_e2e import load_corpus
from sql_e2e_shell import check_case_shell, check_corpus_shell, open_shell, with_tables
from sql_shell import SqlShell

# The number of files under cases/, which BUCK counts (`len(_CASES)`) and
# gives as the define SQL_E2E_CASES. BUCK stages each case with its answer, so
# a case lost on the way fails here, and a change that adds a case edits no
# count.
comptime _CASES = get_defined_int["SQL_E2E_CASES"]()

# A case whose answer is one row starting with count(*) of `nulls`, 5000.
comptime _COUNTS_CASE = "aggregate_counts"

# komira_so_door's stand-in libkomira: every call succeeds, and every plan is
# answered with the same rows of a table no case reads.
comptime _WRONG_ROWS = "standin/wrong_row.lib"


def _lines(problems: List[String]) -> String:
    var out = String()
    for p in problems:
        out += "\n  " + p
    return out^


def test_every_case_equals_duckdb_or_is_refused_by_name() raises:
    var corpus = load_corpus(String("."))
    assert_equal(len(corpus.cases), _CASES)
    var shell = open_shell(String("tables"))
    var report = check_corpus_shell(shell, corpus)
    assert_equal(len(report.problems), 0, String("sql_e2e problems:") + _lines(report.problems))
    assert_equal(report.answered + report.refused + report.gaps, _CASES)
    assert_true(report.answered > 0)
    assert_true(report.gaps > 0)


def test_one_wrong_answer_is_one_failing_case() raises:
    # The whole corpus with one DuckDB answer changed in one cell (count(*)
    # 5000 read as 4999): that case alone fails, named, and every other
    # case still passes or is refused as listed.
    var corpus = load_corpus(String("."))
    var changed = False
    for i in range(len(corpus.cases)):
        if corpus.cases[i].name == _COUNTS_CASE:
            var wrong = corpus.cases[i].answer.replace("\n5000\t", "\n4999\t")
            changed = wrong != corpus.cases[i].answer
            corpus.cases[i].answer = wrong
    assert_true(changed)
    var shell = open_shell(String("tables"))
    var report = check_corpus_shell(shell, corpus)
    assert_equal(len(report.problems), 1, _lines(report.problems))
    assert_true(
        report.problems[0].startswith(String(_COUNTS_CASE) + ": komira's answer differs from DuckDB's: "),
        report.problems[0],
    )
    assert_equal(report.answered + report.refused + report.gaps, _CASES - 1)


def test_a_library_of_wrong_rows_fails_every_case_it_is_asked() raises:
    # Every case but the gaps, through the stand-in. The cases the SQL library
    # refuses (parse, bind) never reach a library and are refused as listed;
    # every other case must be a problem: a wrong answer, or an answer to a
    # case listed as refused by the engine.
    var corpus = load_corpus(String("."))
    var shell = with_tables(SqlShell(String(_WRONG_ROWS)), String("tables"))
    var before_library = 0
    var failed = 0
    for c in corpus.cases:
        if corpus.gap_of(c.name):
            continue
        var listed = corpus.refusal_of(c.name)
        var problem = check_case_shell(shell, c, listed)
        if listed and (listed.value().startswith("parse: ") or listed.value().startswith("bind: ")):
            assert_false(Bool(problem), c.name)
            before_library += 1
            continue
        assert_true(Bool(problem), c.name + ": passed on wrong rows")
        var want = c.name + (": listed as refused (" if listed else ": komira's answer differs from DuckDB's: ")
        assert_true(problem.value().startswith(want), problem.value())
        failed += 1
    assert_true(failed > 0)
    assert_equal(failed + before_library + len(corpus.gaps), _CASES)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
