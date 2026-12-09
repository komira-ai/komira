"""(pandas, string_functions) of the surface capability matrix: komira answers as pandas does.

Each program, written once for komira and for pandas, runs through komira's
pandas-shaped frame on the real libkomira and through the pinned pandas, and
the two answers must be equal (pandas_oracle.py says how they are compared,
and over which files). The programs cover `str.lower`, `upper`, `len`,
`startswith`, `endswith`, a literal `contains` and `replace`, `slice` and
`pad` over strings with a non-ASCII value, and a literal `contains` as a mask;
`str.strip`, `lstrip` and `rstrip` of characters given, `+` of two Series and
a literal, `str.cat` with `sep`; `str.split(pat, n=1, expand=True)` and
`str.partition` assigned with `df[[...]] = ...` (a row with no separator
keeps the string whole, and a missing rest); and `str.extract` of a named and
an unnamed group as a frame.

    test_string_functions.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import sys

import pandas_oracle
from pandas_oracle import Case


def _pieces(P, d, o):
    d[["first", "rest"]] = d["s"].str.split("t", n=1, expand=True)
    d[["head", "sep", "tail"]] = d["s"].str.partition("l")
    return d[["n", "first", "rest", "head", "sep", "tail"]]


CASES = [
    Case(
        "functions",
        lambda P, d, o: d.assign(
            lo=d["s"].str.lower(),
            up=d["s"].str.upper(),
            ln=d["s"].str.len(),
            sw=d["s"].str.startswith("al"),
            ew=d["s"].str.endswith("a"),
            ct=d["s"].str.contains("et", regex=False),
            rp=d["s"].str.replace("a", "A", regex=False),
            sl=d["s"].str.slice(1, 3),
            pd=d["s"].str.pad(8, side="right", fillchar="-"),
        )[["n", "lo", "up", "ln", "sw", "ew", "ct", "rp", "sl", "pd"]],
        False,
    ),
    Case("contains_as_mask", lambda P, d, o: d[d["s"].str.contains("ta", regex=False)], False),
    Case(
        "strip_and_join",
        lambda P, d, o: d.assign(
            st=d["s"].str.strip("ae"),
            ls=d["s"].str.lstrip("ab"),
            rs=d["s"].str.rstrip("a"),
            plus=d["s"] + "-" + d["s"],
            cat=d["s"].str.cat([d["s"]], sep=":"),
        )[["n", "st", "ls", "rs", "plus", "cat"]],
        False,
    ),
    Case("split_and_partition", _pieces, False),
    Case("extract_groups", lambda P, d, o: d["s"].str.extract(r"(?P<k>[a-z]*?)(t[a-z]*|$)"), False),
]

if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "string_functions", cases=CASES)
