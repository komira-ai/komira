"""(polars, limit) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover head, limit,
slice with and without an offset, and tail of a sorted frame, and verbs after
them that keep the order; a head of the empty file.

    test_limit.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    ("sort_then_head", lambda P, lf, rf: lf.sort("id", descending=True).head(3), True),
    ("sort_then_limit", lambda P, lf, rf: lf.sort("x", "id").limit(4), True),
    ("sort_then_slice", lambda P, lf, rf: lf.sort("id").slice(2, 3), True),
    ("sort_then_slice_from_0", lambda P, lf, rf: lf.sort("id").slice(0, 2), True),
    ("sort_then_tail", lambda P, lf, rf: lf.sort("id").tail(3), True),
    ("sort_head_then_tail", lambda P, lf, rf: lf.sort("id").head(6).tail(2), True),
    ("sort_head_then_filter", lambda P, lf, rf: lf.sort("id").head(6).filter(P.col("x") > 0), True),
    (
        "sort_head_then_with_columns",
        lambda P, lf, rf: lf.sort("id").head(5).with_columns((P.col("x") * 2).alias("x2")),
        True,
    ),
]

# Over the empty file.
EMPTY = [
    ("empty_sort_head", lambda P, lf, rf: lf.sort("id").head(3), True),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "limit", cases=CASES, empty=EMPTY)
