"""komira's LazyFrame statistics against libkomira itself: `median`, `std`,
`var` and `quantile` over a Parquet file, equal to the answers the pinned
DuckDB committed for it.

`//src/tests/helpers/komira_test_oracle:frame_stats` is a build action that
runs no komira code: the pinned DuckDB writes `stats.parquet` (a group key
`k`, an integer column `x` and a float column `f`, with NULLs) and
`answers.parquet` (DuckDB's median, stddev_samp, var_samp, stddev_pop,
var_pop and quantile_cont at 0, 0.25, 0.9 and 1 of each column, over every
row, per group and over no row). Both are staged under `frame_stats/`.

Each test computes one scope with the LazyFrame and reads DuckDB's rows of
that scope from `answers.parquet`, and the two printed results must be the
same text: the same column names and types, and every value printed the same,
NULL as NULL.

What it holds, for the integer and the float column:
- per group (`group_by("k").agg(...)`): an odd count, an even count (the
  median and the quantiles interpolate), one value (the sample deviation and
  variance NULL, the population ones 0.0) and only NULLs (every statistic
  NULL);
- over every row (a select of aggregates), NULLs skipped;
- over no row (a filter no row passes): every statistic NULL.
"""

from std.testing import TestSuite, assert_equal

from komira import LazyFrame, col, scan_parquet
from komira.frame import LazyGroupBy

comptime _STATS = "frame_stats/stats.parquet"
comptime _ANSWERS = "frame_stats/answers.parquet"


def _select_statistics(frame: LazyFrame, c: String) -> LazyFrame:
    """Every statistic of the column `c`, under the oracle's column names."""
    return frame.select(
        col(c).median().alias("median"),
        col(c).std().alias("std"),
        col(c).var().alias("var"),
        col(c).std(ddof=0).alias("std_pop"),
        col(c).var(ddof=0).alias("var_pop"),
        col(c).quantile(0.0, "linear").alias("q0"),
        col(c).quantile(0.25, "linear").alias("q25"),
        col(c).quantile(0.9, "linear").alias("q90"),
        col(c).quantile(1.0, "linear").alias("q100"),
    )


def _agg_statistics(groups: LazyGroupBy, c: String) -> LazyFrame:
    """Every statistic of the column `c` per group, as `_select_statistics`."""
    return groups.agg(
        col(c).median().alias("median"),
        col(c).std().alias("std"),
        col(c).var().alias("var"),
        col(c).std(ddof=0).alias("std_pop"),
        col(c).var(ddof=0).alias("var_pop"),
        col(c).quantile(0.0, "linear").alias("q0"),
        col(c).quantile(0.25, "linear").alias("q25"),
        col(c).quantile(0.9, "linear").alias("q90"),
        col(c).quantile(1.0, "linear").alias("q100"),
    )


def _answers(scope: String, c: String) raises -> LazyFrame:
    """DuckDB's rows of `scope` for the column `c`."""
    return scan_parquet(_ANSWERS).filter((col("scope") == scope) & (col("col") == c))


def test_each_group_equals_duckdb() raises:
    for c in [String("x"), String("f")]:
        var got = _agg_statistics(scan_parquet(_STATS).group_by("k"), c).sort("k").collect()
        var want = _answers("group", c).sort("k").select(
            "k", "median", "std", "var", "std_pop", "var_pop", "q0", "q25", "q90", "q100"
        ).collect()
        assert_equal(String(got), String(want))


def test_every_row_equals_duckdb() raises:
    for c in [String("x"), String("f")]:
        var got = _select_statistics(scan_parquet(_STATS), c).collect()
        var want = _answers("all", c).select(
            "median", "std", "var", "std_pop", "var_pop", "q0", "q25", "q90", "q100"
        ).collect()
        assert_equal(String(got), String(want))


def test_no_row_gives_null_as_duckdb() raises:
    for c in [String("x"), String("f")]:
        var got = _select_statistics(scan_parquet(_STATS).filter(col("k") > 100), c).collect()
        var want = _answers("none", c).select(
            "median", "std", "var", "std_pop", "var_pop", "q0", "q25", "q90", "q100"
        ).collect()
        assert_equal(String(got), String(want))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
