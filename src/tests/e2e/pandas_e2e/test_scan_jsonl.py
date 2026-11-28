"""(pandas, scan_jsonl) of the surface capability matrix: komira answers as pandas does.

A JSON Lines file of an integer, a float and a string field, with a null float
and a null string, read by `komira.read_json(lines=True)` and by pandas'
`read_json(lines=True)`: the whole file, a sort, and a filter with a computed
column over it give pandas' answer (pandas_oracle.py says how answers are
compared; a null is missing on both sides).

    test_scan_jsonl.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`.
"""

import json
import os
import sys

import komira
import pandas_oracle

ROWS = [(0, "a", 1.5), (1, "b", None), (2, "c", -2.0), (3, None, 4.25)]


def events_file(session, work):
    path = os.path.join(work, "events.jsonl")
    with open(path, "w", encoding="utf-8") as f:
        for n, name, score in ROWS:
            f.write(json.dumps({"n": n, "name": name, "score": score}) + "\n")
    pd = pandas_oracle.pandas()
    for name, program, ordered in [
        ("whole", lambda d: d, False),
        ("sorted", lambda d: d.sort_values("n"), True),
        ("filter_and_compute", lambda d: d[d["n"] > 0].assign(twice=lambda f: f["score"] * 2), False),
    ]:
        pandas_oracle.check(name, program(komira.read_json(path, lines=True, session=session)), program(pd.read_json(path, lines=True)), ordered)


if __name__ == "__main__":
    pandas_oracle.main(sys.argv[1:], "scan_jsonl", edges=[events_file])
