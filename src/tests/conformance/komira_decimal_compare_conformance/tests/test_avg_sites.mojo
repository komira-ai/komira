# =============================================================================
# AVG through libkomira: every place the engine finalizes an avg() of an integer
# or a DECIMAL, bit for bit against the pinned DuckDB's own avg()
# =============================================================================
#
# avg_sites.tsv holds DuckDB's avg(), per group, over pj (BIGINT rows in 13
# groups whose sums run past 2^64 and 2^70 on both sides of zero), pd (the
# same rows as DECIMAL(38, 0 / 2 / 10)) and pa (BIGINT rows in 23 groups, most
# of whose sums run past 2^53 and 2^64). DuckDB divides the exact total in 80-bit
# long double and rounds once to a double, so a total past 2^53 (or a count past
# 2^11) answers a double that one conversion and a double division do not. Each
# test below drives one of the engine's AVG finalizers; a finalizer that is not
# DuckDB's turns exactly its own test red:
#   * test_avg_of_a_decimal_is_duckdbs: `avg(<DECIMAL(38, s)>)` for s = 0, 2
#     and 10, grouped.
#   * test_avg_of_a_bigint_is_duckdbs: `avg(<BIGINT>)` grouped, over 13 and 23
#     groups.
#   * test_an_ungrouped_avg_is_duckdbs: `avg(<BIGINT>)` of one group, beside
#     min(k).
#
# The SQL door refuses `avg(...) OVER (...)` and an avg() beside a
# count(DISTINCT ...) today; the finalizers behind those two are held to the same
# values by the unit tests of op_window and op_agg_distinct.

from std.testing import TestSuite

from decimal_compare_linked.avg_checks import avg_tables, check_avg_query
from decimal_compare_linked.session import Session
from komira_decimal_compare_conformance.answers import rows_of


def _check(names: List[String]) raises:
    var session = Session.libkomira(avg_tables())
    var rows = rows_of("avg_sites.tsv")
    for i in range(len(names)):
        check_avg_query(session, rows, names[i])


def test_avg_of_a_decimal_is_duckdbs() raises:
    _check(["avg_decimal_scale0", "avg_decimal_scale2", "avg_decimal_scale10"])


def test_avg_of_a_bigint_is_duckdbs() raises:
    _check(["avg_bigint_13_groups", "avg_bigint_23_groups"])


def test_an_ungrouped_avg_is_duckdbs() raises:
    _check(["avg_bigint_one_row", "avg_bigint_one_row_10"])


def main() raises:
    var suite = TestSuite()
    suite.test[test_avg_of_a_decimal_is_duckdbs]()
    suite.test[test_avg_of_a_bigint_is_duckdbs]()
    suite.test[test_an_ungrouped_avg_is_duckdbs]()
    suite^.run()
