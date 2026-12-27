"""komira.pl's answers of the programs the TypeScript frame shares
(frame_reshape_programs.py), on the real libkomira: `unique`, `drop_nulls`,
`unpivot` and `concat` over the trips table's CSV copy, which holds nulls, and
over no row of it. Each program's column names, Arrow types and rows equal its
entry of node/tests/fixtures/reshape_answers.json, which
node/tests/frame_reshape_run.test.ts holds the TypeScript program's to, so a
program has one answer from either language. The file holds exactly the
programs. Rows with no order are compared as a multiset.

    test_frame_reshape_run.py --lib-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]`, `<dir>/trips.csv` the
table and `<dir>/reshape_answers.json` the answers.
"""

import json
import os
import sys

import komira
import komira.pl as kpl
from komira import _native

from frame_reshape_programs import ORDERED, RESHAPE_PROGRAMS


def spelled(row):
    """A row as text, a whole float as JavaScript writes it: the types say which column is one."""
    return json.dumps([int(v) if type(v) is float and v.is_integer() else v for v in row])


def answer_of(name, trips):
    table = RESHAPE_PROGRAMS[name](trips).collect().to_arrow()
    rows = [spelled(r.values()) for r in table.to_pylist()]
    return {
        "columns": [[f.name, str(f.type)] for f in table.schema],
        "rows": rows if name in ORDERED else sorted(rows),
    }


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    _native.load(os.path.join(lib_dir, "libkomira"))
    with open(os.path.join(lib_dir, "reshape_answers.json"), encoding="utf-8") as f:
        want = json.load(f)
    trips = kpl.scan_csv(os.path.join(lib_dir, "trips.csv"), separator=";")
    got = {name: answer_of(name, trips) for name in RESHAPE_PROGRAMS}
    if got != want:
        sys.exit("the answers are\n" + json.dumps(got, indent=1))
    print(f"ok: {len(got)} programs on libkomira {komira.abi_version()}")


if __name__ == "__main__":
    main(sys.argv[1:])
