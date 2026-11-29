"""`Series.str.split` and `Series.str.get` of the pandas-shaped frame held to the
pinned pandas (`str_split_pandas_test`, CPython 3.13, the real libkomira): each
program runs through komira's plan door over a Parquet file written here, and
pandas' own `Series.str` runs over the same values; the answers must be equal.

- the file: one string column `s` of 16 rows built in code, no randomness: a
  row of three words, a single word, the empty string, a NULL, a leading and a
  trailing space, a double space, non-ASCII words, dots, a double dash, commas
  and a semicolon, a file name with an extension, text where a dot follows an
  `a`, only the separator, two words, and a row with a newline between an `a` and a `c` and `a.c` after it; and an `id` column;
- `split` into lists, every split: a one-character literal separator (a space,
  a dot, a pipe), a dot read as a regular expression with `regex=True`, a
  two-character pat read as a regular expression (`regex=None`) and as text
  (`regex=False`), a character class, a pattern where reading it as text or as
  a regular expression differs (`a.`), an escaped dot with an extension, an
  alternation, runs of whitespace, and a non-ASCII separator; the NULL row is
  NULL and the empty string is a list of the empty string;
- `split(..., n=n, expand=True)`: n of 1, 2 and 5 over a space, n of 1 and 2
  over each kind of separator above; the last column is the rest of the string
  after the n-th separator, a row with fewer separators has a missing value in
  the columns it lacks (komira always has `n + 1` columns, so pandas' frame is
  padded with missing values to that width before they are compared);
- `get(i)` of the lists of `split(" ")`: indices 0, 1, 2, -1, -2, 5 and -6;
- a dot read as a regular expression is compared over the rows of ASCII text
  only: the engine's `.` matches one byte of a non-ASCII character, where
  pandas' matches the character (named in the docstring of `split`);
- the answers are compared as rows with missing values as None, in the order of
  `id` for a Series and as a multiset for a frame (it has no `id`);
- a run does not stop at its first difference: it names every case that differs.

    test_str_split_pandas.py --lib-dir <dir> --runtime-dir <dir>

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

# (name, pat, keyword arguments of str.split)
SPLITS = [
    ("a space", " ", {}),
    ("a dot read as text", ".", {}),
    ("a dot with regex=True, ASCII rows", ".", {"regex": True, "ascii_only": True}),
    ("a pipe read as text", "|", {}),
    ("a double dash read as a regular expression", "--", {}),
    ("a double dash with regex=False", "--", {"regex": False}),
    ("a character class", "[,;]", {}),
    ("a. read as a regular expression", "a.", {}),
    ("a. with regex=False", "a.", {"regex": False}),
    ("an escaped dot and an extension", r"\.jpg", {}),
    ("an alternation", "a|b", {}),
    ("runs of whitespace", r"\s+", {}),
    ("a non-ASCII separator", "é", {}),
    ("a plus with regex=True", "x+", {"regex": True}),
    ("a dot between letters read as a regular expression, a newline in a row", "a.c", {"regex": True}),
]

# (name, pat, n, keyword arguments of str.split)
EXPANDS = [
    ("a space, n=1", " ", 1, {}),
    ("a space, n=2", " ", 2, {}),
    ("a space, n=5", " ", 5, {}),
    ("a dot read as text, n=1", ".", 1, {}),
    ("a double dash, n=1", "--", 1, {}),
    ("a double dash, n=2", "--", 2, {}),
    ("a double dash with regex=False, n=1", "--", 1, {"regex": False}),
    ("a character class, n=1", "[,;]", 1, {}),
    ("a character class, n=2", "[,;]", 2, {}),
    ("a. read as a regular expression, n=1", "a.", 1, {}),
    ("a. with regex=False, n=1", "a.", 1, {"regex": False}),
    ("an alternation, n=1", "a|b", 1, {}),
    ("runs of whitespace, n=1", r"\s+", 1, {}),
    ("a non-ASCII separator, n=1", "é", 1, {}),
    ("a dot between letters with a newline in a row, n=1", "a.c", 1, {"regex": True}),
    ("a dot between letters with a newline in a row, n=2", "a.c", 2, {"regex": True}),
]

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


def pandas_lists(**kwargs):
    """pandas' answer of split: one list (None for a missing value) per row."""
    pat = kwargs.pop("pat")
    got = pandas_series().str.split(pat, **kwargs)
    return [None if missing(x) else list(x) for x in got]


def kept(rows, ascii_only):
    """`rows`, or only those of a missing or ASCII value when `ascii_only`: the
    engine's `.` matches one byte, where pandas' matches one character."""
    if not ascii_only:
        return rows
    return [r for r, v in zip(rows, VALUES) if v is None or v.isascii()]


def pandas_rows(pat, n, **kwargs):
    """pandas' frame of split(expand=True), as rows padded with None to n + 1
    columns, in a fixed order."""
    frame = pandas_series().str.split(pat, n=n, expand=True, **kwargs)
    rows = []
    for _, row in frame.iterrows():
        cells = [None if missing(x) else x for x in row]
        rows.append(tuple(cells + [None] * (n + 1 - len(cells))))
    return sorted(rows, key=repr)


def komira_lists(frame, pat, **kwargs):
    got = frame.assign(r=frame["s"].str.split(pat, **kwargs)).sort_values("id")
    return [row["r"] for row in got.materialize().to_arrow().to_pylist()]


def komira_rows(frame, pat, n, **kwargs):
    got = frame["s"].str.split(pat, n=n, expand=True, **kwargs)
    names = [str(i) for i in range(n + 1)]
    assert got.columns == names, got.columns
    rows = [tuple(row[name] for name in names) for row in got.materialize().to_arrow().to_pylist()]
    return sorted(rows, key=repr)


def test_each_split_into_lists_equals_pandas(frame):
    for name, pat, kwargs in SPLITS:
        kwargs = dict(kwargs)
        ascii_only = kwargs.pop("ascii_only", False)
        try:
            want = kept(pandas_lists(pat=pat, **kwargs), ascii_only)
            got = kept(komira_lists(frame, pat, **kwargs), ascii_only)
        except (AssertionError, komira.KomiraError) as e:
            FAILED.append("split into lists, {}: {}: {}".format(name, type(e).__name__, e))
            continue
        if got != want:
            FAILED.append("split into lists, {}: komira {}, pandas {}".format(name, got, want))


def test_each_split_into_columns_equals_pandas(frame):
    for name, pat, n, kwargs in EXPANDS:
        try:
            want = pandas_rows(pat, n, **kwargs)
            got = komira_rows(frame, pat, n, **kwargs)
        except (AssertionError, komira.KomiraError) as e:
            FAILED.append("split into columns, {}: {}: {}".format(name, type(e).__name__, e))
            continue
        if got != want:
            FAILED.append("split into columns, {}: komira {}, pandas {}".format(name, got, want))


def test_get_of_the_pieces_equals_pandas(frame):
    for i in GETS:
        try:
            want = [None if missing(x) else x for x in pandas_series().str.split(" ").str.get(i)]
            got = frame.assign(g=frame["s"].str.split(" ").str.get(i)).sort_values("id")
            got = [row["g"] for row in got.materialize().to_arrow().to_pylist()]
        except (AssertionError, komira.KomiraError) as e:
            FAILED.append("get({}): {}: {}".format(i, type(e).__name__, e))
            continue
        if got != want:
            FAILED.append("get({}): komira {}, pandas {}".format(i, got, want))


def test_the_pandas_answer_keeps_the_rest_after_the_nth_separator():
    rows = pandas_rows(" ", 1)
    assert ("a", "b c") in rows and ("x", None) in rows and (None, None) in rows, rows
    assert ("", "lead") in rows and ("trail", "") in rows, rows


def test_the_file_has_the_edges_the_cases_need():
    assert None in VALUES and "" in VALUES and any(v and v.startswith(" ") for v in VALUES)
    assert any(v and v.endswith(" ") for v in VALUES) and any(v and not v.isascii() for v in VALUES)
    assert any(v and v.count(" ") >= 2 for v in VALUES) and "--" in VALUES
    assert any(v and "\n" in v and "a.c" in v for v in VALUES)


PURE = [test_the_file_has_the_edges_the_cases_need]
WITH_FILE = [
    test_each_split_into_lists_equals_pandas,
    test_each_split_into_columns_equals_pandas,
    test_get_of_the_pieces_equals_pandas,
]


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    for test in PURE:
        test()
    # The library is loaded before pyarrow and pandas are imported.
    _native.load(os.path.join(lib_dir, "libkomira"))
    test_the_pandas_answer_keeps_the_rest_after_the_nth_separator()
    with tempfile.TemporaryDirectory() as work:
        path = write_data(os.path.join(work, "split.parquet"))
        with komira.Session() as session:
            frame = komira.read_parquet(path, session=session)
            for test in WITH_FILE:
                test(frame)
    assert not FAILED, "{} cases failed:\n".format(len(FAILED)) + "\n".join(FAILED)
    print("str split pandas: {} cases".format(len(SPLITS) + len(EXPANDS) + len(GETS)))


if __name__ == "__main__":
    main(sys.argv[1:])
