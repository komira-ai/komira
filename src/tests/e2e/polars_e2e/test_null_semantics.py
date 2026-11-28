"""(polars, null_semantics) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover is_null,
is_not_null and fill_null by a literal of each type and by a column;
drop_nulls over every column, over one and over a list.

    test_null_semantics.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    (
        "missing_values",
        lambda P, lf, rf: lf.select(
            "id",
            P.col("x").is_null().alias("xn"),
            P.col("g").is_not_null().alias("gn"),
            P.col("x").fill_null(0).alias("xf"),
            P.col("y").fill_null(-1.0).alias("yf"),
            P.col("s").fill_null("none").alias("sf"),
            P.col("x").fill_null(P.col("id")).alias("xi"),
        ),
        False,
    ),
    ("drop_nulls", lambda P, lf, rf: lf.drop_nulls(), False),
    ("drop_nulls_subset", lambda P, lf, rf: lf.drop_nulls("x"), False),
    ("drop_nulls_subset_list", lambda P, lf, rf: lf.drop_nulls(["x", "y"]), False),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "null_semantics", cases=CASES)
