"""(polars, between) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover is_between with
each `closed` (both, left, right, none) over a column with nulls, beside is_in
with a list of integers.

    test_between.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    (
        "is_in_and_is_between",
        lambda P, lf, rf: lf.select(
            "id",
            P.col("x").is_in([5, -8, 100]).alias("inx"),
            P.col("x").is_between(0, 5).alias("both"),
            P.col("x").is_between(0, 5, closed="left").alias("left"),
            P.col("x").is_between(0, 5, closed="right").alias("right"),
            P.col("x").is_between(0, 5, closed="none").alias("none"),
        ),
        False,
    ),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "between", cases=CASES)
