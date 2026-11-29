"""(pandas, computed_column) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover `assign` of arithmetic on integer,
int32 and float columns with missing values (a missing operand gives a missing
value), true division of integers, negation, comparisons and `&`, `|` and `~`
of columns that are never missing, a literal, a column replaced in place, and
a later keyword that reads an earlier one.

    test_computed_column.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case(
        "arithmetic",
        lambda P, d, o: d.assign(
            a=d["k"] * 2 + 1,
            b=d["v"] / 2,
            c=d["i32"] - d["n"],
            e=-d["k"],
            f=d["k"] / d["n"],
            g=d["v"] * d["i32"],
        ),
        False,
    ),
    Case(
        "logic_of_columns_never_missing",
        lambda P, d, o: d.assign(
            big=d["n"] > 6,
            both=(d["n"] > 6) & d["flag"],
            either=(d["i32"] < 0) | d["flag"],
            neither=~d["flag"],
        ),
        False,
    ),
    Case("literal", lambda P, d, o: d.assign(one=1, half=0.5, word="w")[["n", "one", "half", "word"]], False),
    Case("replace_in_place", lambda P, d, o: d.assign(k=d["n"] * 10), False),
    Case("later_keyword_reads_earlier", lambda P, d, o: d.assign(x=d["n"] + d["i32"], y=lambda f: f["x"] * 2)[["n", "i32", "x", "y"]], False),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "computed_column", cases=CASES)
