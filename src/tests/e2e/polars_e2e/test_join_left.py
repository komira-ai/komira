"""(polars, join_left) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover a left join on a
key with a null and with left_on/right_on of different names; unmatched left
rows keep nulls on the right.

    test_join_left.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    ("join_left_on", lambda P, lf, rf: lf.select("id", "g", "x").join(rf, on="g", how="left"), False),
    (
        "join_left_on_right_on_left",
        lambda P, lf, rf: lf.select("id", "g").join(rf, left_on="id", right_on="rid", how="left"),
        False,
    ),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "join_left", cases=CASES)
