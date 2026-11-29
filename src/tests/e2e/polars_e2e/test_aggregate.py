"""(polars, aggregate) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover sum, mean, min,
max, count, len and n_unique of the whole frame; the types polars gives a sum,
mean and count over int32, float32, uint16 and bool; expressions over
aggregates; aggregates after a filter that keeps no row (a sum of nothing is
0) and after a sort; an aggregate beside row-wise values in with_columns,
select and filter (a broadcast); the aggregates of the empty file.

    test_aggregate.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    (
        "aggregates",
        lambda P, lf, rf: lf.select(
            P.col("x").sum(),
            P.col("y").mean().alias("mean"),
            P.col("x").min().alias("min"),
            P.col("x").max().alias("max"),
            P.col("x").count().alias("count"),
            P.len(),
            P.col("g").n_unique().alias("n_unique"),
            P.col("x").n_unique().alias("n_unique_x"),
            P.col("id").n_unique().alias("n_unique_no_nulls"),
        ),
        False,
    ),
    (
        "aggregate_types",
        lambda P, lf, rf: lf.select(
            P.col("i32").sum(),
            P.col("f32").sum(),
            P.col("u16").sum(),
            P.col("flag").sum(),
            (P.col("x") > 0).sum().alias("positive"),
            P.col("f32").mean().alias("f32_mean"),
            P.col("i32").mean().alias("i32_mean"),
            P.col("i32").min().alias("i32_min"),
            P.col("f32").max().alias("f32_max"),
        ),
        False,
    ),
    (
        "expressions_over_aggregates",
        lambda P, lf, rf: lf.select(
            (P.col("x").sum() * 2).alias("twice"),
            (P.col("x").max() - P.col("x").min()).alias("range"),
            (P.col("x").sum() / P.col("x").count()).alias("avg"),
            (P.col("x") * 2).sum().alias("sum_of_double"),
        ),
        False,
    ),
    ("aggregate_after_filter", lambda P, lf, rf: lf.filter(P.col("x") > 100).select(P.col("x").sum(), P.len()), False),
    ("aggregate_after_sort", lambda P, lf, rf: lf.sort("id").select(P.col("id").max()), False),
    (
        "broadcast_in_with_columns",
        lambda P, lf, rf: lf.select("id", "x", "y").with_columns(
            P.col("x").sum().alias("total"),
            P.col("y").mean().alias("ym"),
            P.col("x").max().alias("xmax"),
            P.len().alias("n"),
        ),
        False,
    ),
    (
        "broadcast_in_select",
        lambda P, lf, rf: lf.select("id", P.col("x").min().alias("xmin"), (P.col("x") - P.col("x").mean()).alias("dev")),
        False,
    ),
    ("broadcast_in_filter", lambda P, lf, rf: lf.filter(P.col("x") > P.col("x").mean()), False),
]

# Over the empty file.
EMPTY = [
    (
        "empty_aggregates",
        lambda P, lf, rf: lf.select(
            P.col("x").sum(),
            P.col("y").sum().alias("ysum"),
            P.col("y").mean().alias("mean"),
            P.col("x").min().alias("min"),
            P.col("x").count().alias("count"),
            P.len(),
        ),
        False,
    ),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "aggregate", cases=CASES, empty=EMPTY)
