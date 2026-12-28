"""(pandas, join_inner) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover `merge(how="inner")` on a key with
duplicates on both sides and keys each side lacks, the column named on both
sides suffixed `_x` and `_y`, with custom suffixes, and with
`left_on`/`right_on`.

    test_join_inner.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case("on_key", lambda P, d, o: d.merge(o, on="j", how="inner"), False),
    Case("suffixes", lambda P, d, o: d[["n", "j", "v"]].merge(o, on="j", how="inner", suffixes=("_l", "_r")), False),
    Case("left_on_right_on", lambda P, d, o: d[["n", "j", "v"]].merge(o.rename(columns={"j": "rj"}), left_on="j", right_on="rj", how="inner"), False),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "join_inner", cases=CASES)
