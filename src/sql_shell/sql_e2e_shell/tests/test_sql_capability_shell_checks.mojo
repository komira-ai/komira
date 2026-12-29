# The check of one capability's cases through the shell
# (sql_e2e_shell/capability.mojo) fed wrong stagings and wrong answers: each
# must be reported, named, word for word, and a capability whose cases all
# agree with DuckDB must pass.
#
# Catches: a case named but not staged taken for a pass by the shell's check;
# a staged refusal list accepted; a gap line for a case that is not staged
# taken for a problem of the capability; a gap case the shell answers, or a
# case komira refuses or answers otherwise than DuckDB, taken for a pass; and
# a problem that does not name its capability.

from std.testing import TestSuite, assert_equal, assert_true

from sql_e2e import Corpus, Gap, Refusal, SqlCase
from sql_e2e_shell import check_capability, open_shell

# One row read from a file: the shell answers it.
comptime _ONE = "-- one row\nSELECT 1 AS n FROM nulls LIMIT 1\n"
comptime _NO_TABLE = "SELECT n FROM no_such_table ORDER BY n ASC NULLS LAST"


def _corpus(names: List[String]) -> Corpus:
    """A corpus of `names`, each the one-row case with DuckDB's answer."""
    var corpus = Corpus()
    for n in names:
        corpus.cases.append(SqlCase(n, _ONE, "n\n1\n"))
    return corpus^


def test_cases_that_agree_with_duckdb_pass() raises:
    var shell = open_shell(String("tables"))
    var want: List[String] = ["a", "b"]
    var problems = check_capability(shell, _corpus(want), "filter", want)
    assert_equal(len(problems), 0)


def test_the_named_and_the_staged_cases_must_be_the_same() raises:
    var shell = open_shell(String("tables"))
    var staged: List[String] = ["a", "c"]
    var want: List[String] = ["a", "b"]
    var problems = check_capability(shell, _corpus(staged), "filter", want)
    assert_equal(len(problems), 2)
    assert_equal(problems[0], "filter: case b is named but not staged")
    assert_equal(problems[1], "filter: case c is staged but not named")


def test_a_refusal_list_is_refused() raises:
    var shell = open_shell(String("tables"))
    var want: List[String] = ["a"]
    var corpus = _corpus(want)
    corpus.refusals.append(Refusal("a", "bind: a listed reason"))
    var problems = check_capability(shell, corpus, "filter", want)
    assert_equal(len(problems), 2)
    assert_equal(problems[0], "filter: a refusal list is staged; every case of a capability must be answered")
    assert_equal(problems[1], "filter: a: listed as refused (bind: a listed reason), but komira answered")


def test_a_refused_or_wrong_case_fails_its_capability() raises:
    var shell = open_shell(String("tables"))
    var corpus = Corpus()
    corpus.problems.append("corpus: a problem of the corpus")
    corpus.cases.append(SqlCase("good", _ONE, "n\n1\n"))
    corpus.cases.append(SqlCase("refused", _NO_TABLE, "n\n"))
    corpus.cases.append(SqlCase("wrong", _ONE, "n\n2\n"))
    var want: List[String] = ["good", "refused", "wrong"]
    var problems = check_capability(shell, corpus, "join_left", want)
    assert_equal(len(problems), 3)
    assert_equal(problems[0], "join_left: corpus: a problem of the corpus")
    assert_true(problems[1].startswith("join_left: refused: refused, and not listed in refusals.tsv: bind: "), problems[1])
    assert_true(problems[2].startswith("join_left: wrong: komira's answer differs from DuckDB's: "), problems[2])


def test_a_gap_case_is_held_to_its_refusal_and_other_gap_lines_are_left_alone() raises:
    var shell = open_shell(String("tables"))
    var corpus = Corpus()
    corpus.cases.append(SqlCase("twin", "SELECT 1 AS n FROM lj_customer_mem LIMIT 1", "n\n1\n"))
    var refusal = String()
    try:
        _ = shell.run("SELECT 1 AS n FROM lj_customer_mem LIMIT 1")
    except e:
        refusal = e.message
    assert_true(refusal.startswith("bind: "), refusal)
    corpus.gaps.append(Gap("twin", refusal, 3))
    corpus.gaps.append(Gap("another_capabilitys_case", "bind: a reason", 4))
    var want: List[String] = ["twin"]
    assert_equal(len(check_capability(shell, corpus, "scan_in_memory", want)), 0)
    # The shell answering a case its line lists as a gap is a problem.
    var answered = Corpus()
    answered.cases.append(SqlCase("one", _ONE, "n\n1\n"))
    answered.gaps.append(Gap("one", "bind: a reason", 4))
    var other: List[String] = ["one"]
    var problems = check_capability(shell, answered, "scan_in_memory", other)
    assert_equal(len(problems), 1)
    assert_equal(
        problems[0],
        "scan_in_memory: one: listed in shell_gaps.tsv as refused by the shell (bind: a reason), but the shell answered",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
