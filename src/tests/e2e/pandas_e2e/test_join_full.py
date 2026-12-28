"""(pandas, join_full) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover `merge(how="outer")` on a key with
duplicates on both sides and keys each side lacks: the key is the side's that
has one, and unmatched rows of each side have the other's values missing; also
with custom suffixes.

    test_join_full.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case("on_key", lambda P, d, o: d.merge(o, on="j", how="outer"), False),
    Case("suffixes", lambda P, d, o: d[["n", "j", "v"]].merge(o, on="j", how="outer", suffixes=("_l", "_r")), False),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "join_full", cases=CASES)
