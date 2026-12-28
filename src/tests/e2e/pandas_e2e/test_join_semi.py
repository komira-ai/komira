"""(pandas, join_semi) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover `isin` of another frame's column:
the left rows whose key the right frame holds, once each however many matches;
also of a filtered right frame.

    test_join_semi.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case

CASES = [
    Case("isin_other_frame", lambda P, d, o: d[d["j"].isin(o["j"])], False),
    Case("isin_filtered_frame", lambda P, d, o: d[d["j"].isin(o[o["w"] > 15.0]["j"])], False),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "join_semi", cases=CASES)
