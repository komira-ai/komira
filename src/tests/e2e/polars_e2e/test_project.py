"""(polars, project) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover select of
columns, drop, and rename by a mapping and by a function, on an unordered and
on a sorted frame, and a projection of the empty file.

    test_project.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    ("select_names", lambda P, lf, rf: lf.select("id", "g", P.col("x")), False),
    ("drop", lambda P, lf, rf: lf.drop("s", "flag"), False),
    ("rename_function", lambda P, lf, rf: lf.rename(lambda c: c.upper()), False),
    ("sort_then_rename", lambda P, lf, rf: lf.sort("id").rename({"id": "key", "x": "value"}), True),
    ("sort_head_then_rename", lambda P, lf, rf: lf.sort("id").head(4).rename({"id": "key"}), True),
    ("sort_then_drop_key", lambda P, lf, rf: lf.sort("id").drop("id"), False),
]

# Over the empty file.
EMPTY = [
    ("empty_select", lambda P, lf, rf: lf.filter(P.col("x") > 0).select("id", "g"), False),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "project", cases=CASES, empty=EMPTY)
