"""(pandas, group_by) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover `groupby(as_index=False)` sums,
means, minima, maxima, counts, sizes and distinct counts over a key with
missing values (pandas drops that group, and with `dropna=False` keeps it
last) and over two keys and a string key; a group whose values are all missing
sums to 0; groups come sorted by key, as pandas sorts them, and with
`sort=False` as a multiset.

    test_group_by.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case(
        "named_aggregates",
        lambda P, d, o: d.groupby("k", as_index=False).agg(
            t=("v", "sum"), m=("v", "mean"), lo=("n", "min"), hi=("n", "max"), c=("v", "count")
        ),
        True,
    ),
    Case("one_column_sum", lambda P, d, o: d.groupby("s", as_index=False)["i32"].sum(), True),
    Case("two_keys_size", lambda P, d, o: d.groupby(["k", "flag"], as_index=False).size(), True),
    Case("missing_group_kept_last", lambda P, d, o: d.groupby("k", as_index=False, dropna=False).agg(t=("i32", "sum")), True),
    Case("distinct_count", lambda P, d, o: d.groupby("flag", as_index=False).agg(u=("s", "nunique"), r=("n", "size")), True),
    Case("unsorted", lambda P, d, o: d.groupby("k", as_index=False, sort=False).agg(t=("v", "sum")), False),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "group_by", cases=CASES)
