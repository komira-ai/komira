"""(polars, sort) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover sort by one key
and several, each direction, nulls first (polars' default) and last, then a
filter and a select that keep the order; rows in order.

    test_sort.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    ("sort_one_key_nulls_first", lambda P, lf, rf: lf.sort("y", "id"), True),
    ("sort_keys_and_directions", lambda P, lf, rf: lf.sort(["g", "id"], descending=[True, False]), True),
    ("sort_nulls_last", lambda P, lf, rf: lf.sort("x", "id", nulls_last=True), True),
    (
        "sort_descending_nulls_last",
        lambda P, lf, rf: lf.sort("y", "id", descending=[True, False], nulls_last=True),
        True,
    ),
    ("sort_then_filter", lambda P, lf, rf: lf.sort("y", "id").filter(P.col("x").is_not_null()), True),
    ("sort_then_select", lambda P, lf, rf: lf.sort("id", descending=True).select("id", "x"), True),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "sort", cases=CASES)
