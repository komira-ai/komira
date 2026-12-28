# The check of one capability's cases through run_sql
# (sql_e2e_run_sql/capability.mojo) fed wrong stagings and wrong answers: each
# must be reported, named, word for word, and a capability whose cases all
# agree with DuckDB must pass.
#
# Catches: a case named but not staged taken for a pass by run_sql's check; a
# staged refusal list accepted; a case komira refuses or answers otherwise
# than DuckDB taken for a pass; a case over a resident twin (which the shell
# does not answer) not answered through run_sql; and a problem that does not
# name its capability.

from std.testing import TestSuite, assert_equal, assert_true

from sql_e2e import Corpus, Refusal, SqlCase
from sql_e2e_run_sql import check_capability, open_session

# One row read from a file.
comptime _ONE = "-- one row\nSELECT 1 AS n FROM nulls LIMIT 1\n"
comptime _NO_TABLE = "SELECT n FROM no_such_table ORDER BY n ASC NULLS LAST"


def _corpus(names: List[String]) -> Corpus:
    """A corpus of `names`, each the one-row case with DuckDB's answer."""
    var corpus = Corpus()
    for n in names:
        corpus.cases.append(SqlCase(n, _ONE, "n\n1\n"))
    return corpus^


def test_cases_that_agree_with_duckdb_pass() raises:
    var session = open_session(String("tables"))
    var want: List[String] = ["a", "b"]
    var problems = check_capability(session, _corpus(want), "filter", want)
    assert_equal(len(problems), 0)


def test_the_named_and_the_staged_cases_must_be_the_same() raises:
    var session = open_session(String("tables"))
    var staged: List[String] = ["a", "c"]
    var want: List[String] = ["a", "b"]
    var problems = check_capability(session, _corpus(staged), "filter", want)
    assert_equal(len(problems), 2)
    assert_equal(problems[0], "filter: case b is named but not staged")
    assert_equal(problems[1], "filter: case c is staged but not named")


def test_a_refusal_list_is_refused() raises:
    var session = open_session(String("tables"))
    var want: List[String] = ["a"]
    var corpus = _corpus(want)
    corpus.refusals.append(Refusal("a", "bind: a listed reason"))
    var problems = check_capability(session, corpus, "filter", want)
    assert_equal(len(problems), 2)
    assert_equal(problems[0], "filter: a refusal list is staged; every case of a capability must be answered")
    assert_equal(problems[1], "filter: a: listed as refused (bind: a listed reason), but komira answered")


def test_a_refused_or_wrong_case_fails_its_capability() raises:
    var session = open_session(String("tables"))
    var corpus = Corpus()
    corpus.problems.append("corpus: a problem of the corpus")
    corpus.cases.append(SqlCase("good", _ONE, "n\n1\n"))
    corpus.cases.append(SqlCase("refused", _NO_TABLE, "n\n"))
    corpus.cases.append(SqlCase("wrong", _ONE, "n\n2\n"))
    var want: List[String] = ["good", "refused", "wrong"]
    var problems = check_capability(session, corpus, "join_left", want)
    assert_equal(len(problems), 3)
    assert_equal(problems[0], "join_left: corpus: a problem of the corpus")
    assert_true(problems[1].startswith("join_left: refused: refused, and not listed in refusals.tsv: bind: "), problems[1])
    assert_true(problems[2].startswith("join_left: wrong: komira's answer differs from DuckDB's: "), problems[2])


def test_a_case_over_a_resident_twin_is_answered_through_run_sql() raises:
    var session = open_session(String("tables"))
    var corpus = Corpus()
    corpus.cases.append(SqlCase("twin", "SELECT 1 AS n FROM lj_customer_mem LIMIT 1", "n\n1\n"))
    var want: List[String] = ["twin"]
    assert_equal(len(check_capability(session, corpus, "scan_in_memory", want)), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
