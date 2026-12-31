# The run_sql door of the corpus: the cases the SQL shell does not answer yet
# (shell_gaps.tsv), held to the pinned DuckDB's answer by value and in row order
# through `sql_result` (sql_run's SQL binding, sdk_exec's run_plan_with), or refused with exactly the text refusals.tsv lists.
# Each reads rows held in memory (a table registered from memory), which no
# plan carries to libkomira; every other
# case is held to DuckDB by test_sql_e2e_shell. This is the one welded test of
# the corpus that links the engine, so the checks of this door are here too.
#
# Catches: a gap case run_sql answers otherwise than DuckDB; one skipped, or a
# case that is no gap run; a corpus staged short; a wrong answer or a refusal
# taken for a pass, or a problem that does not name its case or its capability;
# counts that drop a case; a session opened on a directory with no table; and a
# resident twin that is not registered from memory or does not hold its file's
# rows.

from std.sys.defines import get_defined_int
from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from sql_e2e import Corpus, Gap, Refusal, SqlCase, has_resident_twin, load_corpus
from sql_e2e_run_sql import check_capability, check_case, check_corpus_run_sql, open_session, sql_result
from sql_run.sql_run import SqlEngine

# The number of files under cases/, which BUCK counts (`len(_E2E_CASES)`) and
# gives as the define SQL_E2E_CASES, so a case lost on the way fails here.
comptime _CASES = get_defined_int["SQL_E2E_CASES"]()

# One row read from a file.
comptime _ONE = "-- one row\nSELECT 1 AS n FROM nulls LIMIT 1\n"
# One row from a resident twin.
comptime _TWIN = "SELECT 1 AS n FROM lj_customer_mem LIMIT 1"
comptime _NO_TABLE = "SELECT n FROM no_such_table ORDER BY n ASC NULLS LAST"


def _lines(problems: List[String]) -> String:
    var out = String()
    for p in problems:
        out += "\n  " + p
    return out^


def _refusal_of(mut session: SqlEngine, sql: String) -> String:
    """The text sql_result raises for `sql`, or empty when it answers."""
    try:
        _ = sql_result(session, sql)
    except e:
        return String(e)
    return String()


def test_every_shell_gap_equals_duckdb_or_is_refused_by_name() raises:
    var corpus = load_corpus(String("."))
    assert_equal(len(corpus.cases), _CASES)
    var session = open_session(String("tables"))
    var report = check_corpus_run_sql(session, corpus, gaps_only=True)
    assert_equal(len(report.problems), 0, String("sql_e2e problems:") + _lines(report.problems))
    assert_equal(report.answered + report.refused, len(corpus.gaps))
    assert_true(report.answered > 0)


def test_only_the_gaps_run_when_asked() raises:
    var session = open_session(String("tables"))
    var corpus = Corpus()
    corpus.cases.append(SqlCase("gap", _TWIN, "n\n2\n"))
    corpus.cases.append(SqlCase("other", _ONE, "n\n2\n"))
    corpus.gaps.append(Gap("gap", "bind: a reason", 1))
    var part = check_corpus_run_sql(session, corpus, gaps_only=True)
    assert_equal(len(part.problems), 1, _lines(part.problems))
    assert_true(part.problems[0].startswith("gap: komira's answer differs from DuckDB's: "), part.problems[0])
    var whole = check_corpus_run_sql(session, corpus)
    assert_equal(len(whole.problems), 2, _lines(whole.problems))


def test_a_case_over_a_resident_twin_is_answered_and_held_to_duckdb() raises:
    var session = open_session(String("tables"))
    assert_false(Bool(check_case(session, SqlCase("twin", _TWIN, "n\n1\n"), None)))
    var wrong = check_case(session, SqlCase("twin", _TWIN, "n\n2\n"), None)
    assert_true(Bool(wrong))
    assert_true(wrong.value().startswith("twin: komira's answer differs from DuckDB's: "), wrong.value())


def test_the_report_counts_each_case_once() raises:
    var session = open_session(String("tables"))
    var corpus = Corpus()
    corpus.problems.append("corpus: a problem of the corpus")
    corpus.cases.append(SqlCase("good", _ONE, "n\n1\n"))
    corpus.cases.append(SqlCase("refused", _NO_TABLE, "n\n"))
    corpus.cases.append(SqlCase("wrong", _ONE, "n\n2\n"))
    corpus.refusals.append(Refusal("refused", _refusal_of(session, _NO_TABLE)))
    var report = check_corpus_run_sql(session, corpus)
    assert_equal(report.answered, 1)
    assert_equal(report.refused, 1)
    assert_equal(report.gaps, 0)
    assert_equal(len(report.problems), 2)
    assert_equal(report.problems[0], "corpus: a problem of the corpus")
    assert_true(report.problems[1].startswith("wrong: komira's answer differs from DuckDB's: "), report.problems[1])


def test_a_case_over_a_resident_twin_passes_its_capability() raises:
    var session = open_session(String("tables"))
    var corpus = Corpus()
    corpus.cases.append(SqlCase("twin", _TWIN, "n\n1\n"))
    var want: List[String] = ["twin"]
    assert_equal(len(check_capability(session, corpus, "scan_in_memory", want)), 0)


def test_a_missing_refused_or_wrong_case_fails_its_capability() raises:
    var session = open_session(String("tables"))
    var corpus = Corpus()
    corpus.cases.append(SqlCase("good", _ONE, "n\n1\n"))
    corpus.cases.append(SqlCase("refused", _NO_TABLE, "n\n"))
    corpus.cases.append(SqlCase("wrong", _ONE, "n\n2\n"))
    var want: List[String] = ["absent", "good", "refused", "wrong"]
    var problems = check_capability(session, corpus, "scan_in_memory", want)
    assert_equal(len(problems), 3)
    assert_equal(problems[0], "scan_in_memory: case absent is named but not staged")
    assert_true(
        problems[1].startswith("scan_in_memory: refused: refused, and not listed in refusals.tsv: bind: "),
        problems[1],
    )
    assert_true(
        problems[2].startswith("scan_in_memory: wrong: komira's answer differs from DuckDB's: "), problems[2]
    )


def test_the_resident_twins_are_in_memory_and_hold_their_files_rows() raises:
    var session = open_session(String("tables"))
    for name in [String("lj_customer"), String("lj_orders")]:
        assert_true(has_resident_twin(name))
        var twin = session.catalog.table_of(name + "_mem")
        assert_equal(twin.source.kind_name(), "in_memory")
        assert_equal(session.catalog.table_of(name).source.kind_name(), "parquet")
        var file_rows = sql_result(session, "SELECT count(*) AS n FROM " + name)
        var twin_rows = sql_result(session, "SELECT count(*) AS n FROM " + name + "_mem")
        assert_equal(
            twin_rows.batches[0].column_at(0).as_primitive[DType.int64]().get(0),
            file_rows.batches[0].column_at(0).as_primitive[DType.int64]().get(0),
        )
    assert_false(has_resident_twin(String("nulls")))
    assert_false(session.catalog.has(String("nulls_mem")))


def test_a_session_needs_a_table() raises:
    with assert_raises(contains="sql_e2e: no .parquet table in tree/cases"):
        _ = open_session(String("tree/cases"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
