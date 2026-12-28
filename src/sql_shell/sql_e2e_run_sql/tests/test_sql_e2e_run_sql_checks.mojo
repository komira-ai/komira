# The run_sql door of the corpus runner fed wrong answers and wrong refusal
# lists: each must be reported, named, word for word, and an agreeing case
# must pass.
#
# Catches: a comparison of text instead of values (`1.50` against `1.5`), one
# that misses a wrong cell, ignores row order or another column name; a
# refusal not listed taken for a pass, a listed refusal komira answers or
# words otherwise taken for a pass; counts that drop a case; a session opened
# on a directory with no table; a resident twin that is not registered from
# memory or does not hold its file's rows; and a case over a resident twin no
# longer held to DuckDB's answer through so.sql_result.

from std.testing import TestSuite, assert_equal, assert_false, assert_raises, assert_true

from so import Session, sql_result
from sql_e2e import Corpus, Refusal, SqlCase, has_resident_twin
from sql_e2e_run_sql import check_case, check_corpus_run_sql, open_session

# One row read from a file.
comptime _ONE = "-- one row\nSELECT 1 AS n FROM nulls LIMIT 1\n"
comptime _TWO_IDS = "SELECT id FROM nulls WHERE id < 2 ORDER BY id ASC NULLS LAST"
# One row from a resident twin.
comptime _TWIN = "SELECT 1 AS n FROM lj_customer_mem LIMIT 1"
comptime _NO_TABLE = "SELECT n FROM no_such_table ORDER BY n ASC NULLS LAST"


def _refusal_of(mut session: Session, sql: String) -> String:
    """The text sql_result raises for `sql`, or empty when it answers."""
    try:
        _ = sql_result(session, sql)
    except e:
        return String(e)
    return String()


def test_an_answer_equal_by_value_passes() raises:
    var session = open_session(String("tables"))
    assert_false(Bool(check_case(session, SqlCase("x", _ONE, "n\n1\n"), None)))
    # 1.50 and 1.5 are the same DOUBLE.
    var f = SqlCase("x", "SELECT CAST(1.5 AS DOUBLE) AS f ORDER BY f ASC NULLS LAST", "f\n1.50\n")
    assert_false(Bool(check_case(session, f, None)))
    assert_false(Bool(check_case(session, SqlCase("x", _TWO_IDS, "id\n0\n1\n"), None)))


def test_a_wrong_answer_is_reported() raises:
    var session = open_session(String("tables"))
    var prefix = String("x: komira's answer differs from DuckDB's: ")
    # A wrong cell, a missing row, an extra row.
    for answer in [String("n\n2\n"), String("n\n"), String("n\n1\n1\n")]:
        var p = check_case(session, SqlCase("x", _ONE, answer), None)
        assert_true(Bool(p), answer)
        assert_true(p.value().startswith(prefix), p.value())
    # The same rows in another order.
    var swapped = check_case(session, SqlCase("x", _TWO_IDS, "id\n1\n0\n"), None)
    assert_true(Bool(swapped))
    assert_true(swapped.value().startswith(prefix), swapped.value())
    # Another column name: DuckDB's answer does not read under komira's schema.
    var renamed = check_case(session, SqlCase("x", _ONE, "m\n1\n"), None)
    assert_true(Bool(renamed))
    assert_true(renamed.value().startswith(prefix + "duckdb_tsv: column 1 is 'm'"), renamed.value())


def test_refusals_are_held_to_the_list() raises:
    var session = open_session(String("tables"))
    var message = _refusal_of(session, _NO_TABLE)
    assert_true(message.startswith("bind: "), message)
    var refused = SqlCase("x", _NO_TABLE, "n\n")
    # Refused as listed, word for word.
    assert_false(Bool(check_case(session, refused, message)))
    # Refused and not listed.
    var unlisted = check_case(session, refused, None)
    assert_true(Bool(unlisted))
    assert_equal(unlisted.value(), "x: refused, and not listed in refusals.tsv: " + message)
    # Refused with other words than the list's.
    var other = check_case(session, refused, String("bind: another reason"))
    assert_true(Bool(other))
    assert_equal(
        other.value(),
        "x: refused with \"" + message + "\", refusals.tsv lists \"bind: another reason\"",
    )
    # Listed, but answered.
    var answered = check_case(session, SqlCase("x", _ONE, "n\n1\n"), String("bind: a listed reason"))
    assert_true(Bool(answered))
    assert_equal(answered.value(), "x: listed as refused (bind: a listed reason), but komira answered")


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


def test_the_resident_twins_are_in_memory_and_hold_their_files_rows() raises:
    var session = open_session(String("tables"))
    for name in [String("lj_customer"), String("lj_orders")]:
        assert_true(has_resident_twin(name))
        var twin = session.engine.catalog.table_of(name + "_mem")
        assert_equal(twin.source.kind_name(), "in_memory")
        assert_equal(session.engine.catalog.table_of(name).source.kind_name(), "parquet")
        var file_rows = sql_result(session, "SELECT count(*) AS n FROM " + name)
        var twin_rows = sql_result(session, "SELECT count(*) AS n FROM " + name + "_mem")
        assert_equal(
            twin_rows.batches[0].column_at(0).as_primitive[DType.int64]().get(0),
            file_rows.batches[0].column_at(0).as_primitive[DType.int64]().get(0),
        )
    assert_false(has_resident_twin(String("nulls")))
    assert_false(session.engine.catalog.has(String("nulls_mem")))


def test_a_session_needs_a_table() raises:
    with assert_raises(contains="sql_e2e: no .parquet table in tree/cases"):
        _ = open_session(String("tree/cases"))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
