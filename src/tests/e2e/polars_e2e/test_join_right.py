"""(polars, join_right) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover a right join on a
key, in polars' column layout.

    test_join_right.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    (
        "join_right_on",
        lambda P, lf, rf: lf.select("id", "g", "x").join(rf.select("rid", "g", "w"), on="g", how="right"),
        False,
    ),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "join_right", cases=CASES)
