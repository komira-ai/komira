"""(pandas, scan_csv) of the surface capability matrix: komira answers as pandas does.

A CSV file with a header, an integer, a float and a text column, and an empty
field in each numeric column, read by `komira.read_csv` and by pandas'
`read_csv`, and also with a semicolon separator (`sep=";"`): the whole file,
a filter and a computed column over it give pandas' answer
(pandas_oracle.py says how answers are compared; an empty numeric field is
missing on both sides).

    test_scan_csv.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import os
import sys

import komira
import pandas_oracle

ROWS = [("1", "2.5", "ann"), ("2", "", "bob"), ("3", "-0.75", "cy"), ("", "4.0", "dee")]


def _write(path, sep):
    with open(path, "w", encoding="utf-8") as f:
        f.write(sep.join(("id", "score", "name")) + "\n")
        for row in ROWS:
            f.write(sep.join(row) + "\n")
    return path


def _programs():
    return [
        ("whole", lambda d: d, False),
        ("sorted", lambda d: d.sort_values("name"), True),
        ("filter_and_compute", lambda d: d[d["score"] > 0].assign(twice=lambda f: f["score"] * 2), False),
    ]


def comma_file(session, work):
    path = _write(os.path.join(work, "people.csv"), ",")
    pd = pandas_oracle.pandas()
    for name, program, ordered in _programs():
        pandas_oracle.check("comma " + name, program(komira.read_csv(path, session=session)), program(pd.read_csv(path)), ordered)


def semicolon_file(session, work):
    path = _write(os.path.join(work, "people_semicolon.csv"), ";")
    pd = pandas_oracle.pandas()
    for name, program, ordered in _programs():
        pandas_oracle.check(
            "semicolon " + name, program(komira.read_csv(path, sep=";", session=session)), program(pd.read_csv(path, sep=";")), ordered
        )


if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "scan_csv", edges=[comma_file, semicolon_file])
