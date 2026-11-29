"""The harness of the pandas cells of the surface capability matrix
(tests/surface_capability_matrix.bzl): each `test_<capability>.py` of this
package is one cell's test, and stages this file beside it (BUCK).

A cell's programs are each written once for both modules, `program(P, d, o)`,
with P the module `komira` or the pinned `pandas` (3.0.6) and d and o that
module's frames of the left and right files (`P.read_parquet`). Each runs
through komira's pandas-shaped frame, whose plan runs on the real libkomira
(`materialize().to_arrow()`), and through pandas itself. Where the two
libraries spell one question differently, a case gives pandas its own
program (`Case.pandas`): komira's whole-frame reductions answer a one-row
frame, pandas' a scalar or a Series. The two answers must be equal:

- the column names, by name and order;
- the number of rows, and each row's values: in order when the case is
  ordered (every ordered program sorts on keys that tie on no two rows), as a
  multiset when it is not;
- a value is missing on both sides or present on both: pandas' NaN and NaT
  and komira's NULL are each read as missing (pyarrow's `from_pandas` reading,
  which is how pandas' own `to_parquet` writes them). The files hold no NaN,
  so a missing value is always a NULL in the file;
- numbers by value, an integer equal to a float of the same value (pandas
  holds an integer column with a missing value as float64), floats to a
  relative 1e-12; booleans as booleans, never as numbers; strings, dates and
  timestamps exactly.

Types are not compared: pandas widens an integer column with a missing value
to float64 and keeps no Arrow type, so its dtypes are not an oracle for
komira's (the `output_dtypes` cell is not this harness's).

The files, which pyarrow writes in a temporary directory of the test:

- the left file, twelve rows: `n` int64, unique, never missing (every
  ordered program's last sort key); `k` int64 with missing values, negatives,
  zero and duplicates, the group key, whose group 2 has no `v`; `j` int64, the
  join key, never missing, with duplicates and keys the right file lacks; `v`
  float64 in quarters, exact in binary, with missing values; `s` strings,
  never missing (pandas 3 answers a string predicate of a missing value
  False where SQL answers NULL), with duplicates and a non-ASCII value; `flag`
  bool, never missing (pandas cannot mask with a missing boolean); `i32`
  int32 with zeros; `t` timestamp[us] at the edges of weeks, months and years,
  with a missing value;
- the right file, six rows: `j` with a duplicated key and keys the left lacks,
  `w` float64 with a missing value, `v` (named like a left column) and `r`.

A cell with no program fails: a test that compared nothing proves nothing.
The library is loaded before pandas and pyarrow are imported.
"""

import argparse
import collections
import datetime
import math
import os
import tempfile

import komira
from komira import _native

Case = collections.namedtuple("Case", ["name", "program", "ordered", "pandas"], defaults=[None])

LEFT = {
    "n": ("int64", list(range(1, 13))),
    "k": ("int64", [3, -4, None, 0, 6, 3, None, 7, -4, 2, 6, 5]),
    "j": ("int64", [1, 2, 2, 3, 4, 5, 5, 6, 7, 8, 9, 9]),
    "v": ("float64", [0.25, None, -0.5, 1.5, 2.0, None, 0.75, -1.25, 0.25, None, 3.5, -0.5]),
    "s": (
        "string",
        ["alpha", "beta", "gamma", "alpha", "été", "delta", "beta", "epsilon", "zeta", "alpha", "eta", "beta"],
    ),
    "flag": ("bool", [True, False, True, True, False, True, False, False, True, True, False, True]),
    "i32": ("int32", [1, 0, -2, 5, 10, 0, 7, 3, -8, 4, 2, 9]),
    "t": (
        "timestamp",
        [
            datetime.datetime(2026, 10, 1, 8, 30, 15, 250000),
            datetime.datetime(2026, 10, 4, 23, 59, 59, 999999),  # the last microsecond of a Sunday
            datetime.datetime(2026, 10, 5, 0, 0, 0),  # the midnight of the Monday after
            datetime.datetime(2026, 10, 31, 12, 0, 0),
            None,
            datetime.datetime(2026, 11, 1, 0, 0, 0),  # the first of a month
            datetime.datetime(2026, 12, 31, 23, 59, 59),  # the year's last second
            datetime.datetime(2027, 1, 3, 6, 7, 8),
            datetime.datetime(2027, 2, 28, 13, 14, 15),
            datetime.datetime(2028, 2, 29, 0, 0, 1),  # a leap day
            datetime.datetime(2028, 3, 1, 18, 0, 0),
            datetime.datetime(2026, 11, 2, 9, 0, 0),
        ],
    ),
}

RIGHT = {
    "j": ("int64", [2, 4, 4, 5, 10, 11]),
    "w": ("float64", [10.0, 20.0, None, 40.0, 50.0, 60.0]),
    "v": ("float64", [1.0, None, 2.5, -0.5, 3.0, 0.0]),
    "r": ("string", ["x", "y", "z", "x", "w", "v"]),
}


def write(columns, path):
    import pyarrow as pa
    import pyarrow.parquet as pq

    types = {
        "int64": pa.int64(),
        "int32": pa.int32(),
        "float64": pa.float64(),
        "string": pa.string(),
        "bool": pa.bool_(),
        "timestamp": pa.timestamp("us"),
    }
    pq.write_table(pa.table({name: pa.array(values, types[t]) for name, (t, values) in columns.items()}), path)
    return path


def pandas():
    """The pinned pandas, imported after the library is loaded."""
    import pandas as pd

    assert pd.__version__ == "3.0.6", pd.__version__
    return pd


# ---- the comparison ------------------------------------------------------------


def of_komira(frame):
    """(names, columns) of a komira frame's answer."""
    table = frame.materialize().to_arrow()
    return list(table.column_names), [c.to_pylist() for c in table.columns]


def of_pandas(frame):
    """(names, columns) of a pandas frame, NaN and NaT read as missing."""
    import pyarrow as pa

    table = pa.Table.from_pandas(frame, preserve_index=False)
    return [str(c) for c in frame.columns], [c.to_pylist() for c in table.columns]


def _number(x):
    return isinstance(x, (int, float)) and not isinstance(x, bool)


def cell_equal(a, b):
    if a is None or b is None:
        return a is None and b is None
    if _number(a) and _number(b):
        if isinstance(a, int) and isinstance(b, int):
            return a == b
        return math.isclose(float(a), float(b), rel_tol=1e-12, abs_tol=0.0)
    return type(a) is type(b) and a == b


def _key(x):
    if x is None:
        return (0, 0)
    if isinstance(x, bool):
        return (1, int(x))
    if _number(x):
        return (2, float(x))
    if isinstance(x, (datetime.date, datetime.datetime)):
        return (3, x.isoformat())
    return (4, str(x))


def differences(got, want, ordered):
    """None when the two answers are equal, else the first difference as text."""
    (got_names, got_columns), (want_names, want_columns) = got, want
    if got_names != want_names:
        return "column names differ: komira {} != pandas {}".format(got_names, want_names)
    got_rows = list(zip(*got_columns)) if got_columns else []
    want_rows = list(zip(*want_columns)) if want_columns else []
    if len(got_rows) != len(want_rows):
        return "komira answered {} rows, pandas {}".format(len(got_rows), len(want_rows))
    if not ordered:
        got_rows = sorted(got_rows, key=lambda r: tuple(_key(x) for x in r))
        want_rows = sorted(want_rows, key=lambda r: tuple(_key(x) for x in r))
    for i, (g, w) in enumerate(zip(got_rows, want_rows)):
        if len(g) != len(w) or not all(cell_equal(x, y) for x, y in zip(g, w)):
            return "row {} differs: komira {} != pandas {}".format(i, g, w)
    return None


def check(name, komira_frame, pandas_frame, ordered):
    """komira's answer equals pandas' (the rules of the module docstring)."""
    why = differences(of_komira(komira_frame), of_pandas(pandas_frame), ordered)
    if why is not None:
        raise AssertionError("{}: {}".format(name, why))


def run_cases(session, left, right, cases):
    """Each case over the files `left` and `right`; every case runs, and the
    cell fails naming each one that differs."""
    pd = pandas()
    failed = []
    for case in cases:
        d_k = komira.read_parquet(left, session=session)
        o_k = komira.read_parquet(right, session=session)
        d_p = pd.read_parquet(left)
        o_p = pd.read_parquet(right)
        try:
            check(case.name, case.program(komira, d_k, o_k), (case.pandas or case.program)(pd, d_p, o_p), case.ordered)
        except Exception as e:  # each failure is reported with its case's name
            failed.append("{}: {}: {}".format(case.name, type(e).__name__, e))
    return failed


def main(argv, capability, cases=(), edges=()):
    """Runs one cell: `cases` over the left and right files, then each of
    `edges`, a function of the session and the test's temporary directory that
    checks a program of its own (a reader of another format)."""
    if not (cases or edges):
        raise AssertionError("{}: the cell's test has no program".format(capability))
    parser = argparse.ArgumentParser()
    parser.add_argument("--lib-dir", required=True)
    parser.add_argument("--runtime-dir", required=True)
    args = parser.parse_args(argv)
    _native.load(os.path.join(args.lib_dir, "libkomira"))
    with tempfile.TemporaryDirectory() as work:
        left = write(LEFT, os.path.join(work, "left.parquet"))
        right = write(RIGHT, os.path.join(work, "right.parquet"))
        with komira.Session() as session:
            failed = run_cases(session, left, right, cases)
            for edge in edges:
                try:
                    edge(session, work)
                except Exception as e:  # each failure is reported with its reader's name
                    failed.append("{}: {}: {}".format(edge.__name__, type(e).__name__, e))
    if failed:
        raise AssertionError("pandas {}: {} of {} differ from pandas:\n{}".format(capability, len(failed), len(cases) + len(edges), "\n".join(failed)))
    print("pandas {}: {} program(s) and {} reader(s) equal pandas' answers".format(capability, len(cases), len(edges)))
