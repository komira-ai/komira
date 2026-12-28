"""(polars, case_when) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover
when/then/otherwise with several branches, a null condition (which falls
through to otherwise), and a boolean column as the condition.

    test_case_when.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    (
        "when_then_otherwise",
        lambda P, lf, rf: lf.select(
            "id",
            P.when(P.col("x") > 0)
            .then(P.lit("pos"))
            .when(P.col("x") < 0)
            .then(P.lit("neg"))
            .otherwise(P.lit("zero or null"))
            .alias("sign"),
            P.when(P.col("flag")).then(P.col("y")).otherwise(0.0),
        ),
        False,
    ),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "case_when", cases=CASES)
