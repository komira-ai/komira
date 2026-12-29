# =============================================================================
# DECIMAL to DOUBLE through libkomira: every place the engine converts one, bit
# for bit against the pinned DuckDB
# =============================================================================
#
# double_sites.tsv holds DuckDB's DOUBLE, per group, for queries over pj (BIGINT
# rows in 13 groups whose sums run past 2^64 and 2^70 on both sides of zero), pd
# (the same rows as DECIMAL(38, 0 / 2 / 10)) and pg (the stored per-group sums).
# Each test below drives one of the engine's DECIMAL-to-DOUBLE conversions, so a
# conversion that is not DuckDB's turns exactly its own test red:
#   * test_reviewer_group_sums_are_duckdbs: `sum(v) * 1e0` for the groups that
#     sum to -(2^64) - 2^11 - 1 and -(2^70) - 2^17 - 1, against DuckDB's two
#     printed numbers. Catches an integer sum converted with one rounding.
#   * test_a_sum_cast_to_double_is_duckdbs: `sum(v)` of an integer column
#     (DECIMAL(38, 0)) times, over, plus a DOUBLE or over an integer or a
#     count. Catches the same defect in the cast the binder builds around the
#     sum and in the promotion beside a DOUBLE operand.
#   * test_a_math_function_over_a_sum_is_duckdbs: `cbrt(sum(v))`.
#   * test_cast_of_a_stored_decimal_is_duckdbs: `cast(<DECIMAL(38, s)> as
#     double)` for s = 0, 2 and 10.
#   * test_a_stored_decimal_beside_a_double_is_duckdbs: `col * 1e0` and
#     `col + 0.5e0` over a stored DECIMAL(38, s).
#   * test_a_math_function_over_a_stored_decimal_is_duckdbs: `cbrt(col)`.
#
# The two math-function sites answer glibc's `cbrt` bit for bit on Linux. Off
# Linux the engine's libm is not glibc, and they are held within the few ulp of
# komira_plan_harness.libm_rule; every other site is bit for bit everywhere.

from std.testing import TestSuite

from decimal_compare_linked.session import Session
from decimal_compare_linked.site_checks import (
    check_double_site,
    check_reviewer_group_sums,
    site_tables,
)
from komira_decimal_compare_conformance.answers import rows_of


def _check(names: List[String]) raises:
    var session = Session.libkomira(site_tables())
    var rows = rows_of("double_sites.tsv")
    for i in range(len(names)):
        check_double_site(session, rows, names[i])


def test_reviewer_group_sums_are_duckdbs() raises:
    var session = Session.libkomira(site_tables())
    check_reviewer_group_sums(session)


def test_a_sum_cast_to_double_is_duckdbs() raises:
    _check(
        [
            "sum_times_double",
            "sum_over_double",
            "sum_plus_double",
            "sum_over_int",
            "sum_over_count",
        ]
    )


def test_a_math_function_over_a_sum_is_duckdbs() raises:
    _check(["sum_math"])


def test_cast_of_a_stored_decimal_is_duckdbs() raises:
    _check(["cast_s0", "cast_s2", "cast_s10"])


def test_a_stored_decimal_beside_a_double_is_duckdbs() raises:
    _check(["column_times_double", "column_plus_double"])


def test_a_math_function_over_a_stored_decimal_is_duckdbs() raises:
    _check(["column_math"])


def main() raises:
    var suite = TestSuite()
    suite.test[test_reviewer_group_sums_are_duckdbs]()
    suite.test[test_a_sum_cast_to_double_is_duckdbs]()
    suite.test[test_a_math_function_over_a_sum_is_duckdbs]()
    suite.test[test_cast_of_a_stored_decimal_is_duckdbs]()
    suite.test[test_a_stored_decimal_beside_a_double_is_duckdbs]()
    suite.test[test_a_math_function_over_a_stored_decimal_is_duckdbs]()
    suite^.run()
