"""(polars, join_inner) of the surface capability matrix: komira.pl answers as polars does.

Each program, written once for both modules, runs through komira.pl (its frame
encoded as a plan and run by `komira_plan_stream`) and through the pinned
polars, and the two answers must be the same frame (polars_oracle.py says how
they are compared, and over which files). The programs cover an inner join on
one key and on two, with left_on/right_on of different names, coalesce=False,
a custom suffix and right columns named like left ones; a null key matches
nothing; a group_by after it; the empty left file.

    test_join_inner.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import polars_oracle

# (name, program, ordered): polars_oracle.py.
CASES = [
    ("join_inner_on", lambda P, lf, rf: lf.select("id", "g", "x").join(rf, on="g"), False),
    ("join_two_keys", lambda P, lf, rf: lf.select("id", "g", "x").join(rf, on=["g", "x"]), False),
    (
        "join_left_on_right_on",
        lambda P, lf, rf: lf.select("id", "g", "x").join(rf, left_on="id", right_on="rid"),
        False,
    ),
    (
        "join_inner_no_coalesce",
        lambda P, lf, rf: lf.select("id", "g").join(rf, on="g", coalesce=False),
        False,
    ),
    ("join_suffix", lambda P, lf, rf: lf.select("id", "g", "x").join(rf, on="g", suffix="_r"), False),
    (
        "join_then_group_by",
        lambda P, lf, rf: lf.join(rf, on="g").group_by("g").agg(P.col("rid").sum(), P.col("rid").max().alias("rid_max"), P.len()),
        False,
    ),
]

# Over the empty file.
EMPTY = [
    ("empty_join", lambda P, lf, rf: lf.select("id", "g").join(rf, on="g"), False),
]

if __name__ == "__main__":
    polars_oracle.main(sys.argv[1:], "join_inner", cases=CASES, empty=EMPTY)
