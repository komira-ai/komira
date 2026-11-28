"""(polars, window) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover aggregates over()
a partition with a null key and over two keys, an expression over() a
partition and in a filter, the types of a sum over int32, float32, uint16 and
bool over a partition; rank with every supported method over ties, descending
and per partition; cum_sum, cum_count, cum_min, cum_max (reversed too, and
over a partition with order_by) and rolling_sum, rolling_mean, rolling_min and
rolling_max with and without min_samples on a sorted frame; shift (forward,
back and by 0, over int64, float64, string, int32 and float32, nulls where
there is no such row) and diff (the type kept: an int64's is Int64, an int32's
Int32, a float32's Float32) on a sorted frame and over a partition with
order_by; a window that keeps the frame's order; over the empty file.

    test_window.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    (
        "over_partition",
        lambda P, lf, rf: lf.select("id", "g", "x", "flag").with_columns(
            P.col("x").sum().over("g").alias("gs"),
            P.col("x").mean().over("g").alias("gm"),
            P.col("x").min().over("g").alias("gmin"),
            P.col("x").count().over("g").alias("gc"),
            P.len().over("g").alias("gn"),
            P.col("x").max().over("g", "flag").alias("gfmax"),
        ),
        False,
    ),
    (
        "over_an_expression",
        lambda P, lf, rf: lf.select("id", (P.col("x") - P.col("x").mean()).over("g").alias("dev")),
        False,
    ),
    (
        "over_filter",
        lambda P, lf, rf: lf.filter(P.col("x") == P.col("x").max().over("g")),
        False,
    ),
    (
        "over_types",
        lambda P, lf, rf: lf.select(
            "id",
            P.col("i32").sum().over("g").alias("i32_sum"),
            P.col("f32").sum().over("g").alias("f32_sum"),
            P.col("u16").sum().over("g").alias("u16_sum"),
            P.col("flag").sum().over("g").alias("trues"),
            P.col("i32").max().over("g").alias("i32_max"),
            P.col("f32").mean().over("g").alias("f32_mean"),
        ),
        False,
    ),
    (
        "rank_methods_over_ties",
        lambda P, lf, rf: lf.select(
            "id",
            P.col("t").rank().alias("average"),
            P.col("t").rank("min").alias("min"),
            P.col("t").rank("max").alias("max"),
            P.col("t").rank("dense").alias("dense"),
            P.col("t").rank("min", descending=True).alias("min_down"),
            P.col("t").rank("average", descending=True).alias("average_down"),
        ),
        False,
    ),
    (
        "rank_over_partition",
        lambda P, lf, rf: lf.select(
            "id",
            P.col("t").rank("min").over("g").alias("min"),
            P.col("x").rank("dense", descending=True).over("g").alias("dense"),
            P.col("t").rank().over("flag").alias("average"),
        ),
        False,
    ),
    ("rank_of_int32", lambda P, lf, rf: lf.select("id", P.col("i32").rank("max")), False),
    (
        "cumulative_on_a_sorted_frame",
        lambda P, lf, rf: lf.sort("id").select(
            "id",
            P.col("x").cum_sum().alias("cs"),
            P.col("x").cum_count().alias("cc"),
            P.col("x").cum_min().alias("cmin"),
            P.col("x").cum_max().alias("cmax"),
            P.col("y").cum_sum().alias("ycs"),
            P.col("x").cum_sum(reverse=True).alias("rcs"),
        ),
        True,
    ),
    (
        "cumulative_types",
        lambda P, lf, rf: lf.sort("id").select(
            "id",
            P.col("i32").cum_sum(),
            P.col("f32").cum_sum(),
            P.col("flag").cum_sum(),
            P.col("i32").cum_max().alias("i32_max"),
        ),
        True,
    ),
    (
        "cumulative_over_partition_order_by",
        lambda P, lf, rf: lf.select(
            "id",
            "g",
            P.col("x").cum_sum().over("g", order_by="id").alias("gcs"),
            P.col("x").cum_max().over("g", order_by="id", descending=True).alias("gcmax"),
        ),
        False,
    ),
    (
        "rolling_on_a_sorted_frame",
        lambda P, lf, rf: lf.sort("id").select(
            "id",
            P.col("x").rolling_sum(3).alias("rs"),
            P.col("x").rolling_mean(2).alias("rm"),
            P.col("y").rolling_min(3, min_samples=1).alias("rmin"),
            P.col("y").rolling_max(2, min_samples=2).alias("rmax"),
            P.col("x").rolling_sum(1).alias("rs1"),
            P.col("x").rolling_sum(4, min_samples=2).alias("rs4"),
        ),
        True,
    ),
    (
        "rolling_over_partition_order_by",
        lambda P, lf, rf: lf.select(
            "id",
            P.col("x").rolling_sum(2, min_samples=1).over("g", order_by="id").alias("grs"),
            P.col("y").rolling_mean(2, min_samples=1).over("g", order_by="id").alias("grm"),
        ),
        False,
    ),
    (
        "shift_and_diff_on_a_sorted_frame",
        lambda P, lf, rf: lf.sort("id").select(
            "id",
            P.col("x").shift(1).alias("s1"),
            P.col("x").shift(-2).alias("sm2"),
            P.col("x").shift(0).alias("s0"),
            P.col("y").shift(3).alias("sy3"),
            P.col("g").shift(1).alias("sg"),
            P.col("i32").shift(-1).alias("si32"),
            P.col("f32").shift(2).alias("sf32"),
            P.col("x").diff().alias("d"),
            P.col("x").diff(-1).alias("dm1"),
            P.col("y").diff(2).alias("dy2"),
            P.col("i32").diff().alias("di32"),
            P.col("f32").diff().alias("df32"),
        ),
        True,
    ),
    (
        "shift_and_diff_over_partition_order_by",
        lambda P, lf, rf: lf.select(
            "id",
            "g",
            P.col("x").shift(1).over("g", order_by="id").alias("gs"),
            P.col("x").diff().over("g", order_by="id").alias("gd"),
        ),
        False,
    ),
    (
        "window_keeps_the_frame_order",
        lambda P, lf, rf: lf.sort("id", descending=True).with_columns(
            P.col("x").sum().over("g").alias("gs"), P.col("t").rank("dense").alias("r")
        ),
        True,
    ),
]

# Over the empty file.
EMPTY = [
    ("empty_window", lambda P, lf, rf: lf.select("id", P.col("x").sum().over("g").alias("gs")), False),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "window", cases=CASES, empty=EMPTY)
