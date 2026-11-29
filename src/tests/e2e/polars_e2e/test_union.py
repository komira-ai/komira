"""(polars, union) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover concat of two
frames of the file (vertical, a union all).

    test_union.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    ("concat", lambda P, lf, rf: P.concat([lf.filter(P.col("x") > 0), lf.filter(P.col("x") <= 0)]), False),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "union", cases=CASES)
