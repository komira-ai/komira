"""(polars, group_by) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover group_by with one
and two keys, a null key (a group of its own) and a key given as col(); the
aggregates the engine's grouped sinks serve over integers and a float,
expressions over them and polars' types of a sum over int32, uint16 and bool;
len(); the per-column reductions; after a filter and a sort; over the empty
file.

    test_group_by.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    (
        "group_by_aggregates",
        lambda P, lf, rf: lf.group_by("g").agg(
            P.col("x").sum(),
            P.col("x").mean().alias("xm"),
            P.col("x").min().alias("xmin"),
            P.col("x").max().alias("xmax"),
            P.col("x").count().alias("xc"),
            P.len(),
            P.col("t").n_unique().alias("tu"),
        ),
        False,
    ),
    (
        "group_by_float_aggregates",
        lambda P, lf, rf: lf.group_by("g").agg(
            P.col("y").sum(),
            P.col("y").mean().alias("ym"),
            P.col("y").min().alias("ymin"),
            P.col("y").max().alias("ymax"),
            (P.col("y") * 2.0).sum().alias("twice"),
        ),
        False,
    ),
    ("group_by_two_keys", lambda P, lf, rf: lf.group_by("g", "flag").agg(P.col("x").sum(), P.len()), False),
    ("group_by_col_key", lambda P, lf, rf: lf.group_by(P.col("t")).agg(P.col("x").max()), False),
    ("group_by_len", lambda P, lf, rf: lf.group_by("g").len(), False),
    ("group_by_len_named", lambda P, lf, rf: lf.group_by("g").len(name="rows"), False),
    (
        "group_by_expressions_over_aggregates",
        lambda P, lf, rf: lf.group_by("g").agg(
            (P.col("x").sum() / P.col("x").count()).alias("avg"),
            (P.col("x").max() - P.col("x").min()).alias("range"),
            (P.col("x") * 2).sum().alias("twice"),
        ),
        False,
    ),
    (
        "group_by_sum_types",
        lambda P, lf, rf: lf.group_by("g").agg(
            P.col("i32").sum(),
            P.col("u16").sum(),
            P.col("flag").sum(),
            P.col("i32").min().alias("i32_min"),
            P.col("i32").mean().alias("i32_mean"),
            P.col("i32").max().alias("i32_max"),
        ),
        False,
    ),
    ("group_by_sum_of_columns", lambda P, lf, rf: lf.select("g", "x", "t", "i32").group_by("g").sum(), False),
    ("group_by_mean_of_columns", lambda P, lf, rf: lf.select("g", "x", "t").group_by("g").mean(), False),
    ("group_by_min_of_columns", lambda P, lf, rf: lf.select("g", "x", "t").group_by("g").min(), False),
    ("group_by_max_of_columns", lambda P, lf, rf: lf.select("g", "x", "t").group_by("g").max(), False),
    ("group_by_n_unique_of_columns", lambda P, lf, rf: lf.select("g", "t", "x").group_by("g").n_unique(), False),
    (
        "group_by_after_filter_and_sort",
        lambda P, lf, rf: lf.filter(P.col("x") > -5).sort("id").group_by("g").agg(P.col("id").max()),
        False,
    ),
]

# Over the empty file.
EMPTY = [
    ("empty_group_by", lambda P, lf, rf: lf.group_by("g").agg(P.col("x").sum(), P.len()), False),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "group_by", cases=CASES, empty=EMPTY)
