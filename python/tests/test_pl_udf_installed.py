"""komira.pl's `Expr.map_elements` and `Expr.map_batches` run by the
komira/python runtime of the installed komira wheel, each answer held to
polars' answer for the same program over the same rows (python/BUCK,
`pl_udf_installed_test`).

    <prefix>/bin/python3.13 -I test_pl_udf_installed.py --site <dir> [--host-lib <lib>]...

Run by wheel_install_run.py (python/install_test.bzl, `wheel_install_test`),
which installed the wheel, pyarrow and protobuf into `--site` and starts this
from an empty working directory. No polars runs here: `POLARS` holds polars'
answers as data, written from polars' semantics of the two verbs
(`skip_nulls=True` leaves a null a null without calling the function,
`skip_nulls=False` calls it with None, and an elementwise `map_batches`
answers each row from that row's value), and the test first holds that data
to the user's functions called in this process, so a value written wrong is
caught before the engine is. In order:

- `import komira` is the package installed in `--site`, and the wheel carries
  the runtime at `<site>/komira/_lib/libkomira_udf_python.so`;
- a module of the user's own, written to a new directory that is no installed
  distribution and taken off `sys.path` before the first `collect()` (the
  worker imports it from its bundle), declares the functions;
- over a frame `komira.pl.scan_parquet` made of a Parquet file with nulls in
  each column: `map_elements` of an int and a string function with
  `skip_nulls=True` (the default, in place of the column, under its name) and
  with `skip_nulls=False` (aliased), and `map_batches` of a pyarrow function
  with `is_elementwise=True`, each equals polars' answer row for row by id;
  a `komira.udf` gives the same answer as the plain function it decorates;
- over a file of many row groups, which reaches the engine in more than one
  batch, `map_batches` over the whole column answers every row from its own
  value (each row's value is different), and so does `map_elements`;
- over a column of nulls only, `skip_nulls=True` gives every row a null and
  `skip_nulls=False` every row the function's answer for None;
- a function that raises on a row fails the collect as `UDF_RAISED`, naming
  the function and its row in the batch;
- a call inside a larger expression (`map_elements(f) + 1`) and a call in a
  filter are refused by the engine as `LOWERING_UDF_UNSERVED`.

Any failure raises; its last traceback line is what a failing run names.
"""

import ctypes
import importlib
import os
import sys
import tempfile

USER_MODULE = "user_pl_udfs"

USER_SOURCE = '''\
import pyarrow.compute as pc

import komira


def tripled(a: int) -> int:
    return -1000 if a is None else a * 3 - 1


def shout(s: str) -> str:
    return "(none)" if s is None else s.upper()


def minus_seven(values):
    return pc.subtract(values, 7)


def is_big(a: int) -> bool:
    return a > 4


@komira.udf
def tripled_udf(a: int) -> int:
    return a * 3 - 1


def boom(a: int) -> int:
    if a == 7:
        raise ValueError("seven is refused")
    return a
'''

# The rows of the Parquet file, by id: nulls in each column, zero, negatives,
# and strings empty, non-ASCII (`ß` upper-cases to `SS`) and null.
ROWS = {
    "id": [0, 1, 2, 3, 4, 5, 6],
    "a": [0, 1, -1, 7, None, 5, -300],
    "s": ["", "ab", "Zürich", None, "x y", "ß", "Q"],
}

# polars' answer, by id, for each program over ROWS (lf a LazyFrame of them):
POLARS = {
    # lf.with_columns(pl.col("a").map_elements(tripled, return_dtype=pl.Int64))
    "a_skip": [-1, 2, -4, 20, None, 14, -901],
    # lf.with_columns(pl.col("a").map_elements(tripled, return_dtype=pl.Int64, skip_nulls=False).alias("t"))
    "a_call": [-1, 2, -4, 20, -1000, 14, -901],
    # lf.with_columns(pl.col("s").map_elements(shout, return_dtype=pl.String))
    "s_skip": ["", "AB", "ZÜRICH", None, "X Y", "SS", "Q"],
    # lf.with_columns(pl.col("s").map_elements(shout, return_dtype=pl.String, skip_nulls=False).alias("u"))
    "s_call": ["", "AB", "ZÜRICH", "(none)", "X Y", "SS", "Q"],
    # lf.with_columns(pl.col("a").map_batches(lambda s: s - 7, return_dtype=pl.Int64, is_elementwise=True).alias("m"))
    "a_batches": [-7, -6, -8, 0, None, -2, -307],
}

# The file of many row groups, by id: `a` is a different value on every row,
# so a value the engine gave another row's call does not match.
BIG_ROWS = 200_000
BIG_GROUP = 20_000


def parse(argv):
    opts = {"host_lib": []}
    i = 0
    while i < len(argv):
        flag = argv[i]
        if i + 1 >= len(argv):
            raise SystemExit("test_pl_udf_installed: flag {} needs a value".format(flag))
        if flag == "--host-lib":
            opts["host_lib"].append(argv[i + 1])
        elif flag == "--site":
            opts["site"] = argv[i + 1]
        else:
            raise SystemExit("test_pl_udf_installed: unknown flag {}".format(flag))
        i += 2
    if "site" not in opts:
        raise SystemExit("test_pl_udf_installed: --site is required")
    return opts


def same(what, got, want):
    """Raises unless the engine's answer `got` is `want`, row for row, naming
    the first row that differs."""
    if len(got) != len(want):
        raise AssertionError("{}: the engine answered {} rows, polars {}".format(what, len(got), len(want)))
    for i, (g, w) in enumerate(zip(got, want)):
        if g != w or type(g) is not type(w):
            raise AssertionError("{}: id {}: the engine answered {!r}, polars {!r}".format(what, i, g, w))


def by_id(table, column):
    """The column's values in the order of the `id` column, which numbers the
    rows from 0: a plan promises no row order unless it is sorted."""
    ids = table.column("id").to_pylist()
    assert sorted(ids) == list(range(len(ids))), "the ids are not 0 to {}".format(len(ids) - 1)
    out = [None] * len(ids)
    for i, v in zip(ids, table.column(column).to_pylist()):
        out[i] = v
    return out


def refused(what, lf, code):
    import komira

    try:
        lf.collect().to_arrow()
    except komira.UnsupportedOperation as e:
        assert e.code == code, "{} is refused with {!r} ({}), not {}".format(what, str(e), e.code, code)
    else:
        raise AssertionError("{} ran".format(what))


def main(argv):
    opts = parse(argv)
    for lib in opts["host_lib"]:
        ctypes.CDLL(lib, mode=ctypes.RTLD_GLOBAL)

    site = os.path.realpath(opts["site"])
    import komira
    import komira.pl as kpl

    init = os.path.realpath(komira.__file__)
    assert init == os.path.join(site, "komira", "__init__.py"), "komira was imported from {}, not from {}".format(init, site)
    runtime_lib = os.path.join(site, "komira", "_lib", "libkomira_udf_python.so")
    assert os.path.isfile(runtime_lib), "the wheel carries no {}".format(runtime_lib)

    import pyarrow as pa
    import pyarrow.parquet as pq

    with tempfile.TemporaryDirectory(dir=os.getcwd()) as work:
        user_dir = os.path.join(work, "user")
        os.mkdir(user_dir)
        with open(os.path.join(user_dir, USER_MODULE + ".py"), "w", encoding="utf-8") as f:
            f.write(USER_SOURCE)
        sys.path.insert(0, user_dir)
        user = importlib.import_module(USER_MODULE)

        # The answers written as data agree with the functions themselves.
        same("polars' a_call", [user.tripled(a) for a in ROWS["a"]], POLARS["a_call"])
        same("polars' a_skip", [None if a is None else user.tripled(a) for a in ROWS["a"]], POLARS["a_skip"])
        same("polars' s_call", [user.shout(s) for s in ROWS["s"]], POLARS["s_call"])
        same("polars' s_skip", [None if s is None else user.shout(s) for s in ROWS["s"]], POLARS["s_skip"])
        batch = user.minus_seven(pa.array(ROWS["a"], pa.int64())).to_pylist()
        same("polars' a_batches", batch, POLARS["a_batches"])

        path = os.path.join(work, "t.parquet")
        table = pa.table(
            {
                "id": pa.array(ROWS["id"], pa.int64()),
                "a": pa.array(ROWS["a"], pa.int64()),
                "s": pa.array(ROWS["s"], pa.string()),
            }
        )
        pq.write_table(table, path)
        lf = kpl.scan_parquet(path)

        # Each call is built while the module is importable, then the worker
        # must import it from its bundle, as a user's engine would.
        skipped = lf.with_columns(
            kpl.col("a").map_elements(user.tripled, return_dtype="int64"),
            kpl.col("s").map_elements(user.shout),
        )
        called = lf.with_columns(
            kpl.col("a").map_elements(user.tripled, return_dtype=pa.int64(), skip_nulls=False).alias("t"),
            kpl.col("s").map_elements(user.shout, skip_nulls=False).alias("u"),
            kpl.col("a").map_batches(user.minus_seven, return_dtype="int64", is_elementwise=True).alias("m"),
        )
        decorated = lf.with_columns(kpl.col("a").map_elements(user.tripled_udf))
        under_plus = lf.with_columns((kpl.col("a").map_elements(user.tripled_udf) + 1).alias("p"))
        filtered = lf.filter(kpl.col("a").map_elements(user.is_big))
        sys.path.remove(user_dir)

        got = skipped.collect().to_arrow()
        assert got.schema.names == ["id", "a", "s"], got.schema.names
        same("map_elements of a, skip_nulls=True", by_id(got, "a"), POLARS["a_skip"])
        same("map_elements of s, skip_nulls=True", by_id(got, "s"), POLARS["s_skip"])

        got = called.collect().to_arrow()
        assert got.schema.names == ["id", "a", "s", "t", "u", "m"], got.schema.names
        same("a, untouched", by_id(got, "a"), ROWS["a"])
        same("s, untouched", by_id(got, "s"), ROWS["s"])
        same("map_elements of a, skip_nulls=False", by_id(got, "t"), POLARS["a_call"])
        same("map_elements of s, skip_nulls=False", by_id(got, "u"), POLARS["s_call"])
        same("map_batches of a", by_id(got, "m"), POLARS["a_batches"])

        got = decorated.collect().to_arrow()
        same("map_elements of a komira.udf", by_id(got, "a"), POLARS["a_skip"])

        # A file of many row groups: the column reaches the engine in more
        # than one batch, and each row must be answered from its own value.
        big_path = os.path.join(work, "big.parquet")
        big_ids = list(range(BIG_ROWS))
        big_a = [(i * 7919) % BIG_ROWS - BIG_ROWS // 2 for i in big_ids]
        big = pa.table({"id": pa.array(big_ids, pa.int64()), "a": pa.array(big_a, pa.int64())})
        pq.write_table(big, big_path, row_group_size=BIG_GROUP)
        assert pq.ParquetFile(big_path).metadata.num_row_groups == BIG_ROWS // BIG_GROUP
        big_lf = kpl.scan_parquet(big_path).with_columns(
            kpl.col("a").map_batches(user.minus_seven, return_dtype="int64", is_elementwise=True).alias("m"),
            kpl.col("a").map_elements(user.tripled, return_dtype="int64").alias("t"),
        )
        got = big_lf.collect().to_arrow()
        same("map_batches over the whole column of many row groups", by_id(got, "m"), [a - 7 for a in big_a])
        same("map_elements over the whole column of many row groups", by_id(got, "t"), [a * 3 - 1 for a in big_a])

        # A column of nulls only: polars gives a null per row under
        # skip_nulls=True, and tripled(None), -1000, under skip_nulls=False.
        nulls_path = os.path.join(work, "nulls.parquet")
        pq.write_table(pa.table({"id": pa.array([0, 1, 2], pa.int64()), "a": pa.array([None, None, None], pa.int64())}), nulls_path)
        got = (
            kpl.scan_parquet(nulls_path)
            .with_columns(
                kpl.col("a").map_elements(user.tripled, return_dtype="int64").alias("skip"),
                kpl.col("a").map_elements(user.tripled, return_dtype="int64", skip_nulls=False).alias("call"),
            )
            .collect()
            .to_arrow()
        )
        same("map_elements of nulls, skip_nulls=True", by_id(got, "skip"), [None, None, None])
        same("map_elements of nulls, skip_nulls=False", by_id(got, "call"), [-1000, -1000, -1000])

        # A function that raises fails the run, naming itself and its row.
        try:
            lf.with_columns(kpl.col("a").map_elements(user.boom).alias("x")).collect().to_arrow()
        except komira.KomiraError as e:
            text = str(e)
        else:
            raise AssertionError("a frame whose function raises ran")
        want = "execute: UDF_RAISED: UDF 0 (user_pl_udfs:boom, komira/python) (ERR_RAISED): "
        assert text.startswith(want), "boom is refused with {!r}, not {!r}...".format(text, want)
        assert "ValueError: seven is refused" in text and "(row 3 of the batch)" in text, text

        # A call that is not a whole column is refused by the engine by name.
        refused("a call under +", under_plus, "LOWERING_UDF_UNSERVED")
        refused("a call in a filter", filtered, "LOWERING_UDF_UNSERVED")


if __name__ == "__main__":
    main(sys.argv[1:])
