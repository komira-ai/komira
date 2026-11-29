"""(polars, distinct) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover unique over whole
rows and over a subset naming every column, and keep="none" over a subset with
nulls and over whole rows (nulls are equal).

    test_distinct.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    ("unique_rows", lambda P, lf, rf: lf.select("g", "flag").unique(), False),
    ("unique_rows_of_one_column", lambda P, lf, rf: lf.select("g").unique(), False),
    ("unique_subset_every_column", lambda P, lf, rf: lf.select("g", "t").unique(subset=["t", "g"]), False),
    ("unique_keep_none_subset", lambda P, lf, rf: lf.unique(subset="x", keep="none"), False),
    ("unique_keep_none_subset_ties", lambda P, lf, rf: lf.unique(subset=["g"], keep="none"), False),
    ("unique_keep_none_rows", lambda P, lf, rf: lf.select("g", "flag").unique(keep="none"), False),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "distinct", cases=CASES)
