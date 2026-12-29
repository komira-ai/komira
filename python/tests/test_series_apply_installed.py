"""`Series.apply(func)` from the installed komira wheel, run by the engine in
the wheel's komira/python runtime, held to a Python loop and to pandas 3.0.6's
`Series.apply` over the same Parquet file (python/BUCK,
`series_apply_installed_test`).

    <prefix>/bin/python3.13 -I test_series_apply_installed.py --site <dir>
        [--host-lib <lib>]...

Run by wheel_install_run.py, which installed komira, pyarrow, protobuf, and
pandas with numpy, python-dateutil and six into `--site`, and starts this
from an empty working directory. A module of the user's own, written to a new
directory that is no installed distribution, holds the functions; it leaves
`sys.path` before the first frame runs, so the worker imports it from the
plan's bundle of it. In order:

- `df.assign(t=df["a"].apply(f))` runs: `t` equals the loop `[f(a) for a in
  the file's a]` row for row in the file's order, with as many rows (every `a`
  is a different value, so an answer given in another order does not match),
  and the comparison fails, naming row 0, on the loop's answers reversed; a
  plain function is given None for a null and called;
- over a file of many row groups, which reaches the engine in more than one
  batch, every row's `t` is the loop's for that row's own `a`, and the frame
  sorted by id equals the loop over the file's rows in order;
- pandas' `Series.apply` over the same file gives the same values and nulls:
  an int function of an int column (both int64), a string function, a
  `komira.udf` of a float column with nulls (a null in pandas' NaN out, as
  komira's null out with no call), a plain function that answers for a null
  as either library gives it, and a `komira.udf` of an int column with nulls,
  which pandas reads as float64 and answers in float64 while komira answers
  in the function's int64; pandas calls a plain function with NaN where komira
  gives None, held by a function that names the type of what it is given;
  an empty file gives no rows in either, and its column is the function's
  type in komira and the input's dtype in pandas;
- refused by name: a function whose value the column's type cannot hold
  (`UDF_RETURN_TYPE_MISMATCH`, with the row and the value), one that raises
  (`UDF_RAISED`, with its row in the batch), and a return hint of no carried
  type, at the call (`UDF_RETURN_TYPE_UNMAPPABLE`).

Any failure raises; its last traceback line is what a failing run names.
"""

import ctypes
import importlib
import math
import os
import sys
import tempfile

USER_MODULE = "user_apply"

USER_SOURCE = '''\
import komira


@komira.udf
def triple(a: int) -> int:
    return a * 3 - 1


def offset(n: int) -> int:
    return -1 if n is None else n + 1000


def shout(s: str) -> str:
    return s.upper() + "!"


@komira.udf
def doubled(x: float) -> float:
    return x * 2


def half(x: float) -> float:
    return 0.0 if x is None or x != x else x / 2


def given(x: float) -> str:
    return type(x).__name__


def label(a: int) -> str:
    return "n%d" % a


def as_text(a: int) -> int:
    return str(a)


def boom(a: int) -> int:
    if a == 12:
        raise ValueError("twelve is refused")
    return a


def as_complex(a: int) -> complex:
    return complex(a)
'''

# The rows of the Parquet file: `a` a different value on every row, `n` an
# int column and `x` a float column with nulls, `s` strings with no null
# (pandas calls a string function with NaN for one, which `upper` refuses).
ROWS = {
    "a": [4, -7, 0, 12, 3, 99, -1, 8],
    "n": [1, None, 3, 4, None, 6, 7, 8],
    "x": [0.5, None, -2.25, 4.0, 1e10, None, 0.0, -0.75],
    "s": ["ana", "Bo", "çé", "", "x y", "ß", "Q", "mixed Case"],
}

# The file of many row groups, by id: `a` a different value on every row.
BIG_ROWS = 100_000
BIG_GROUP = 10_000


def parse(argv):
    opts = {"host_lib": []}
    i = 0
    while i < len(argv):
        flag = argv[i]
        if i + 1 >= len(argv):
            raise SystemExit("test_series_apply_installed: flag {} needs a value".format(flag))
        if flag == "--host-lib":
            opts["host_lib"].append(argv[i + 1])
        elif flag == "--site":
            opts["site"] = argv[i + 1]
        else:
            raise SystemExit("test_series_apply_installed: unknown flag {}".format(flag))
        i += 2
    if "site" not in opts:
        raise SystemExit("test_series_apply_installed: --site is required")
    return opts


def same_as_loop(what, got, want):
    """Raises unless komira's answer `got` is the loop's `want`, row for row
    in order, naming the first row that differs."""
    if len(got) != len(want):
        raise AssertionError("{}: komira answered {} rows, the loop {}".format(what, len(got), len(want)))
    for i, (g, w) in enumerate(zip(got, want)):
        if g != w or type(g) is not type(w):
            raise AssertionError("{}: row {}: komira answered {!r}, the loop {!r}".format(what, i, g, w))


def missing(v):
    """A missing value as each library holds it: komira's None, pandas' NaN,
    None or NA."""
    return v is None or (isinstance(v, float) and math.isnan(v)) or type(v).__name__ == "NAType"


def same_as_pandas(what, got, want):
    """Raises unless komira's answer `got` is pandas' `want` row for row in
    order: a null (None, never a NaN) where pandas' value is missing (NaN,
    None or NA), or equal values (an int equal to a float of the same value,
    as pandas widens an int column with a NaN to float64)."""
    if len(got) != len(want):
        raise AssertionError("{}: komira answered {} rows, pandas {}".format(what, len(got), len(want)))
    for i, (g, w) in enumerate(zip(got, want)):
        if g is None and missing(w):
            continue
        if missing(g) or missing(w) or g != w:
            raise AssertionError("{}: row {}: komira answered {!r}, pandas {!r}".format(what, i, g, w))


def refused(frame, column, fn):
    """The error the engine refuses the frame's column `fn(column)` with."""
    import komira

    try:
        frame.assign(t=frame[column].apply(fn)).materialize().to_arrow()
    except komira.KomiraError as e:
        return e
    raise AssertionError("the frame with {}({}) ran".format(fn.__name__, column))


def main(argv):
    opts = parse(argv)
    for lib in opts["host_lib"]:
        ctypes.CDLL(lib, mode=ctypes.RTLD_GLOBAL)

    site = os.path.realpath(opts["site"])
    import komira

    init = os.path.realpath(komira.__file__)
    assert init == os.path.join(site, "komira", "__init__.py"), "komira was imported from {}, not from {}".format(init, site)

    import pyarrow as pa
    import pyarrow.parquet as pq

    with tempfile.TemporaryDirectory(dir=os.getcwd()) as work:
        user_dir = os.path.join(work, "user")
        os.mkdir(user_dir)
        with open(os.path.join(user_dir, USER_MODULE + ".py"), "w", encoding="utf-8") as f:
            f.write(USER_SOURCE)
        sys.path.insert(0, user_dir)
        user = importlib.import_module(USER_MODULE)
        sys.path.remove(user_dir)

        path = os.path.join(work, "t.parquet")
        table = pa.table(
            {
                "a": pa.array(ROWS["a"], pa.int64()),
                "n": pa.array(ROWS["n"], pa.int64()),
                "x": pa.array(ROWS["x"], pa.float64()),
                "s": pa.array(ROWS["s"], pa.string()),
            }
        )
        pq.write_table(table, path)
        df = komira.read_parquet(path)
        # pandas after libkomira is loaded (by the reader above), as
        # src/tests/e2e/pandas_e2e loads them.
        import pandas

        assert pandas.__version__ == "3.0.6", "pandas is {}, not the pinned 3.0.6".format(pandas.__version__)

        # The engine's columns against the loop, in the file's order.
        loop_triple = [a * 3 - 1 for a in ROWS["a"]]
        loop_offset = [-1 if n is None else n + 1000 for n in ROWS["n"]]
        got = df.assign(t=df["a"].apply(user.triple), o=df["n"].apply(user.offset)).materialize().to_arrow()
        assert got.schema.names == ["a", "n", "x", "s", "t", "o"], got.schema.names
        assert got.schema.field("t").type == pa.int64(), got.schema
        same_as_loop("a", got.column("a").to_pylist(), ROWS["a"])
        same_as_loop("triple of a", got.column("t").to_pylist(), loop_triple)
        same_as_loop("a plain function given every n", got.column("o").to_pylist(), loop_offset)
        try:
            same_as_loop("triple of a", got.column("t").to_pylist(), loop_triple[::-1])
        except AssertionError as e:
            assert str(e) == "triple of a: row 0: komira answered 11, the loop 23", str(e)
        else:
            raise AssertionError("the loop's answers in another order passed the comparison")

        # Many batches: each row's answer is the loop's for its own a.
        big_path = os.path.join(work, "big.parquet")
        big_ids = list(range(BIG_ROWS))
        big_a = [(i * 7919) % BIG_ROWS - BIG_ROWS // 2 for i in big_ids]
        pq.write_table(
            pa.table({"id": pa.array(big_ids, pa.int64()), "a": pa.array(big_a, pa.int64())}),
            big_path,
            row_group_size=BIG_GROUP,
        )
        assert pq.ParquetFile(big_path).metadata.num_row_groups == BIG_ROWS // BIG_GROUP
        big = komira.read_parquet(big_path)
        got = big.assign(t=big["a"].apply(user.triple)).materialize().to_arrow()
        ids, a_got, t_got = (got.column(n).to_pylist() for n in ("id", "a", "t"))
        assert sorted(ids) == big_ids, "the frame's ids are not the file's"
        for i, a, t in zip(ids, a_got, t_got):
            if a != big_a[i] or t != big_a[i] * 3 - 1:
                raise AssertionError("row id {}: a {!r} and t {!r}, the loop a {!r} and t {!r}".format(i, a, t, big_a[i], big_a[i] * 3 - 1))
        got = big.sort_values("id").assign(t=lambda d: d["a"].apply(user.triple)).materialize().to_arrow()
        same_as_loop("triple of the sorted frame of many row groups", got.column("t").to_pylist(), [a * 3 - 1 for a in big_a])

        # pandas' Series.apply over the same file.
        pdf = pandas.read_parquet(path)
        cases = [
            ("triple of a", "a", user.triple, "int64", "int64"),
            ("shout of s", "s", user.shout, None, "large_string"),
            ("doubled of x, a komira.udf", "x", user.doubled, "float64", "double"),
            ("half of x, a plain function", "x", user.half, "float64", "double"),
            ("triple of n, an int column with nulls", "n", user.triple, "float64", "int64"),
        ]
        frame = df.assign(**{"c%d" % i: df[column].apply(fn) for i, (_, column, fn, _, _) in enumerate(cases)})
        got = frame.materialize().to_arrow()
        for i, (what, column, fn, pandas_dtype, komira_type) in enumerate(cases):
            want = pdf[column].apply(fn)
            same_as_pandas(what, got.column("c%d" % i).to_pylist(), want.tolist())
            assert str(got.schema.field("c%d" % i).type) == komira_type, (what, got.schema.field("c%d" % i).type)
            if pandas_dtype is not None:
                assert str(want.dtype) == pandas_dtype, (what, want.dtype)

        # What a plain function is given for a null: None by komira, NaN by
        # pandas, which reads a float column's null as NaN.
        got = df.assign(t=df["x"].apply(user.given)).materialize().to_arrow().column("t").to_pylist()
        same_as_loop("what given is given", got, ["NoneType" if x is None else "float" for x in ROWS["x"]])
        assert pdf["x"].apply(user.given).tolist() == ["float"] * len(ROWS["x"]), pdf["x"].apply(user.given).tolist()

        # An empty file: no rows, and no call, in either.
        empty_path = os.path.join(work, "empty.parquet")
        pq.write_table(table.slice(0, 0), empty_path)
        empty = komira.read_parquet(empty_path)
        got = empty.assign(t=empty["a"].apply(user.label)).materialize().to_arrow()
        assert got.num_rows == 0 and got.schema.field("t").type == pa.large_string(), got
        want = pandas.read_parquet(empty_path)["a"].apply(user.label)
        assert len(want) == 0 and str(want.dtype) == "int64", want

        # Refused by name.
        e = refused(df, "a", user.as_text)
        want = "execute: UDF_RETURN_TYPE_MISMATCH: UDF 0 (user_apply:as_text, komira/python) (ERR_RETURN_TYPE): "
        assert e.code == "UDF_RETURN_TYPE_MISMATCH" and str(e).startswith(want), "as_text is refused with {!r} ({})".format(str(e), e.code)
        assert "row 0 returned str '4', which is not int64 without loss" in str(e), str(e)
        e = refused(df, "a", user.boom)
        want = "execute: UDF_RAISED: UDF 0 (user_apply:boom, komira/python) (ERR_RAISED): "
        assert e.code == "UDF_RAISED" and str(e).startswith(want), "boom is refused with {!r} ({})".format(str(e), e.code)
        assert "ValueError: twelve is refused" in str(e) and "(row 3 of the batch)" in str(e), str(e)
        try:
            df["a"].apply(user.as_complex)
        except komira.UnsupportedOperation as e:
            want = "UDF_RETURN_TYPE_UNMAPPABLE: the return hint `complex` of `as_complex()` names no type komira/python carries."
            assert str(e).startswith(want), "as_complex is refused with {!r}".format(str(e))
        else:
            raise AssertionError("a function with the return hint complex was applied")

    print("series apply installed: the loop and pandas 3.0.6 agree")


if __name__ == "__main__":
    main(sys.argv[1:])
