"""(pandas, null_semantics) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover arithmetic with a missing operand,
`isna` and `notna` of columns with missing values, `fillna` by a value and by
a mapping, `dropna` of a subset and of every column, and a comparison with a
missing value as a mask (no row kept).

    test_null_semantics.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case(
        "missing_values",
        lambda P, d, o: d.assign(
            a=d["k"] + d["v"],
            vn=d["v"].isna(),
            kn=d["k"].notna(),
        )[["n", "a", "vn", "kn"]],
        False,
    ),
    Case("fillna_value", lambda P, d, o: d[["v"]].fillna(0.5), False),
    Case("fillna_mapping", lambda P, d, o: d[["n", "k", "v"]].fillna({"k": -1, "v": 0.5}), False),
    Case("dropna_subset", lambda P, d, o: d.dropna(subset=["v"]), False),
    Case("dropna_every_column", lambda P, d, o: d[["n", "k", "v"]].dropna(), False),
    Case("missing_compares_false", lambda P, d, o: d[d["k"] == d["k"]], False),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "null_semantics", cases=CASES)
