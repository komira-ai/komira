"""(polars, filter) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover comparisons
joined by `&`, `|` and `~`, several predicates, and a boolean column as the
predicate, alone and in a conjunction; a null predicate drops its row.

    test_filter.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    ("filter_and", lambda P, lf, rf: lf.filter((P.col("x") > 0) & (P.col("y") < 3)), False),
    ("filter_or_not", lambda P, lf, rf: lf.filter((P.col("x") >= 5) | ~(P.col("g") == "a")), False),
    ("filter_several_predicates", lambda P, lf, rf: lf.filter(P.col("x") != 0, P.col("y") <= 2.0), False),
    ("filter_boolean_column", lambda P, lf, rf: lf.filter(P.col("flag")), False),
    ("filter_boolean_column_and", lambda P, lf, rf: lf.filter(P.col("flag") & (P.col("id") > 2)), False),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "filter", cases=CASES)
