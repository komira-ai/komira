# =============================================================================
# test_run_sql_cte: WITH queries through libkomira answer what DuckDB answers
# =============================================================================
#
# Covers: WITH queries through the published libkomira answer what the pinned
# DuckDB answers (the :cte_oracle action in BUCK) for each case of
# tests/cte/cases.sql: a CTE read once (filtered, chained, unread, with NULL
# counts, sorted, inside a derived table) and read more than once (a grouped
# aggregation, the same under two filters, a distinct three times, a filtered
# scan, a limit, a subquery reading a CTE twice, an ungrouped aggregation);
# every case is run.
#
# The cases are the lines of tests/cte/cases.sql: the pinned DuckDB runs each
# query over the committed tests/cte/sales.csv as a build action
# (`sql_oracle`) and writes its answer as a TSV; this test reads the same file
# for the query text, binds that text in this process and runs its plan
# through libkomira (komira_sql_door's `SqlDoor`: parse, bind, encode the plan,
# then `komira_plan_stream` runs it) and compares the answer with DuckDB's by
# value, rows as a multiset (komira_plan_harness).
#
#   test_a_cte_read_once_equals_duckdb
#                       a CTE under a filter and an aggregation, one that reads
#                       an earlier CTE, one never read, NULL counts, a sorted
#                       CTE body, a CTE read inside a derived table.
#   test_a_cte_read_more_than_once_equals_duckdb
#                       a grouped aggregation read twice, the same under two
#                       filters that split its rows, a distinct read three
#                       times, a filtered scan read twice, a limit read twice
#                       (the same rows each time, so the count is exact), a
#                       subquery that reads a CTE twice read twice, a union of a
#                       filtered scan read twice read twice, a CTE joined
#                       with itself, an ungrouped aggregation read twice.
#   test_every_case_is_run
#                       each case of cases.sql belongs to one of the tests
#                       above, so none is skipped.
#
# Not here: test_a_cte_read_twice_is_aggregated_once,
# test_a_repeat_that_holds_a_repeat_is_cut_once and
# test_a_filtered_scan_read_twice_is_scanned_twice_over_one_input read the
# segments of the lowered plan, which only the engine holds; they are in
# test_run_sql_engine_internals.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from komira_plan_harness import (
    CanonPolicy,
    compare_canon,
    duckdb_tsv_canon,
    parse_duckdb_tsv,
    render_batch,
)
from komira_sql_door import SqlDoor, only_batch
from runtime_paths import data_path, read_data


struct _Case(Copyable, Movable):
    var name: String
    var query: String

    def __init__(out self, var name: String, var query: String):
        self.name = name^
        self.query = query^


def _cases() raises -> List[_Case]:
    """Every `COPY (<query>) TO '<name>.tsv' ...;` line of cases.sql."""
    var out = List[_Case]()
    var text = read_data("cases.sql")
    for line in text.split("\n"):
        var l = String(line)
        if not l.startswith("COPY ("):
            continue
        var to = l.rfind(") TO '").or_else(-1)
        var tsv = l.rfind(".tsv'").or_else(-1)
        assert_true(to > 0 and tsv > to, "a COPY line of cases.sql: " + l)
        out.append(
            _Case(String(l[byte = to + 6 : tsv]), String(l[byte=6:to]))
        )
    return out^


def _with_path(query: String) raises -> String:
    """`query` with the quoted fixture name replaced by its staged path."""
    return query.replace("'sales.csv'", "'" + data_path("sales.csv") + "'")


def _check(c: _Case, mut problems: List[String]) raises:
    var door = SqlDoor.open(workers=3)
    var out = door.ask(_with_path(c.query))
    if out.refused():
        problems.append(
            c.name + ": refused at " + out.step + ": " + out.reason
        )
        return
    var table = out.table.take()
    if table.num_chunks() != 1:
        problems.append(c.name + ": " + String(table.num_chunks()) + " batches")
        return
    var batch = only_batch(table^)
    var actual = render_batch(batch, CanonPolicy.unordered())
    try:
        var expected = duckdb_tsv_canon(
            parse_duckdb_tsv(read_data(c.name + ".tsv")), actual
        )
        var report = compare_canon(expected, actual)
        if not report.ok():
            problems.append(c.name + ": " + String(report))
    except e:
        problems.append(c.name + ": " + String(e))


def _check_prefix(prefix: String) raises:
    var problems = List[String]()
    var ran = 0
    var cases = _cases()
    for i in range(len(cases)):
        if not cases[i].name.startswith(prefix):
            continue
        ran += 1
        _check(cases[i], problems)
    assert_true(ran >= 1, "cases.sql holds no case named " + prefix + "*")
    var text = String("")
    for i in range(len(problems)):
        text += "\n  " + problems[i]
    assert_equal(len(problems), 0, text)


def test_a_cte_read_once_equals_duckdb() raises:
    _check_prefix("one_")


def test_a_cte_read_more_than_once_equals_duckdb() raises:
    _check_prefix("twice_")


def test_every_case_is_run() raises:
    var cases = _cases()
    assert_true(len(cases) >= 15, "cases.sql holds " + String(len(cases)) + " cases")
    for i in range(len(cases)):
        var name = cases[i].name
        assert_true(
            name.startswith("one_") or name.startswith("twice_"),
            name + " belongs to no test",
        )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
