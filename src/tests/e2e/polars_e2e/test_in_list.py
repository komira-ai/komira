"""(polars, in_list) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover is_in with a list
of strings as a filter; a null value is in no list.

    test_in_list.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    ("is_in_filter", lambda P, lf, rf: lf.filter(P.col("g").is_in(["a", "c"])), False),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "in_list", cases=CASES)
