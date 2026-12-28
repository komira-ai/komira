"""(polars, topn) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover top_k,
top_k(reverse=True) and bottom_k over columns with nulls.

    test_topn.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    ("top_k", lambda P, lf, rf: lf.top_k(3, by="x"), False),
    ("top_k_reverse", lambda P, lf, rf: lf.top_k(3, by="y", reverse=True), False),
    ("bottom_k", lambda P, lf, rf: lf.bottom_k(4, by="y"), False),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "topn", cases=CASES)
