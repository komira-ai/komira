"""(pandas, regexp) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover a regular-expression `str.contains`,
`match`, `fullmatch` and `replace`, as columns and as a mask.

    test_regexp.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case(
        "functions",
        lambda P, d, o: d.assign(
            m=d["s"].str.contains("e[lt]+a"),
            mm=d["s"].str.match("a|b"),
            fm=d["s"].str.fullmatch("[a-z]+a"),
            rr=d["s"].str.replace("[aeiou]", "_", regex=True),
        )[["n", "s", "m", "mm", "fm", "rr"]],
        False,
    ),
    Case("contains_as_mask", lambda P, d, o: d[d["s"].str.contains("^(al|ga)")], False),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "regexp", cases=CASES)
