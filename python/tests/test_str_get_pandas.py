"""`Series.str.get` of the pandas-shaped frame held to the pinned pandas
(`str_get_pandas_test`, CPython 3.13, the real libkomira): each program runs
through komira's plan door over a Parquet file written here, and pandas' own
`Series.str` runs over the same values; the answers must be equal.

- the file: one string column `s` of 16 rows built in code, no randomness: a
  row of three words, a single word, the empty string, a NULL, a leading and a
  trailing space, a double space, non-ASCII words, dots, a double dash, commas
  and a semicolon, a file name with an extension, only the separator, two
  words, and a row with a newline; and an `id` column;
- `get(i)` of the lists of `split(sep)` over a space, a dot and a double
  dash: indices 0, 1, 2, -1, -2, 5 and -6, so a list shorter than the index,
  from either end, gives a missing value, and a NULL row stays NULL;
- the answers are compared as rows with missing values as None, in the order
  of `id`;
- a run does not stop at its first difference: it names every case that differs.

    test_str_get_pandas.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]` (`--runtime-dir`, which the
rule passes, is not read).
"""

import os
import sys
import tempfile

import komira
from komira import _native

VALUES = [
    "a b c",
    "x",
    "",
    None,
    " lead",
    "trail ",
    "a  b",
    "é ü ñ",
    "a.b.c",
    "a--b--c",
    "1,2;3",
    "foojpgbar.jpg",
    "a.b a-c",
    "--",
    "a b",
    "x a\nc y a.c z",
]

# The separators each `get` reads the pieces of.
SEPARATORS = [" ", ".", "--"]

GETS = [0, 1, 2, -1, -2, 5, -6]

# The cases that failed, each with why: every case runs, and main() fails with
# the whole list at the end, so one run names every failing case.
FAILED = []


def write_data(path):
    import pyarrow as pa
    import pyarrow.parquet as pq

    table = pa.table(
        {
            "id": pa.array(range(1, len(VALUES) + 1), pa.int64()),
            "s": pa.array(VALUES, pa.string()),
        }
    )
    pq.write_table(table, path)
    return path


def missing(x):
    import pandas as pd

    return x is None or x is pd.NA or (isinstance(x, float) and x != x)


def pandas_series():
    import pandas as pd

    return pd.Series(VALUES, name="s")


def test_get_of_the_pieces_equals_pandas(frame):
    for sep in SEPARATORS:
        for i in GETS:
            name = "get({}) of split({!r})".format(i, sep)
            try:
                want = [None if missing(x) else x for x in pandas_series().str.split(sep).str.get(i)]
                got = frame.assign(g=frame["s"].str.split(sep).str.get(i)).sort_values("id")
                got = [row["g"] for row in got.materialize().to_arrow().to_pylist()]
            except (AssertionError, komira.KomiraError) as e:
                FAILED.append("{}: {}: {}".format(name, type(e).__name__, e))
                continue
            if got != want:
                FAILED.append("{}: komira {}, pandas {}".format(name, got, want))


def test_the_file_has_the_edges_the_cases_need():
    assert None in VALUES and "" in VALUES and any(v and v.startswith(" ") for v in VALUES)
    assert any(v and v.endswith(" ") for v in VALUES) and any(v and not v.isascii() for v in VALUES)
    assert any(v and v.count(" ") >= 2 for v in VALUES) and "--" in VALUES
    assert any(v and "\n" in v for v in VALUES) and any(v and v.count(".") >= 2 for v in VALUES)


PURE = [test_the_file_has_the_edges_the_cases_need]
WITH_FILE = [test_get_of_the_pieces_equals_pandas]


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    for test in PURE:
        test()
    # The library is loaded before pyarrow and pandas are imported.
    _native.load(os.path.join(lib_dir, "libkomira"))
    with tempfile.TemporaryDirectory() as work:
        path = write_data(os.path.join(work, "get.parquet"))
        with komira.Session() as session:
            frame = komira.read_parquet(path, session=session)
            for test in WITH_FILE:
                test(frame)
    assert not FAILED, "{} cases failed:\n".format(len(FAILED)) + "\n".join(FAILED)
    print("str get pandas: {} cases".format(len(SEPARATORS) * len(GETS)))


if __name__ == "__main__":
    main(sys.argv[1:])
