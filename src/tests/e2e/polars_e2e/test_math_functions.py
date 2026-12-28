"""(polars, math_functions) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover abs and negation
of an integer column with nulls.

    test_math_functions.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    ("abs_and_negation", lambda P, lf, rf: lf.select("id", P.col("x").abs().alias("a"), (-P.col("x")).alias("n")), False),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "math_functions", cases=CASES)
