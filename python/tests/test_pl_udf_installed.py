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
- over a frame of no rows (a file of one empty row group, and a file of no
  row group), `map_elements` with `skip_nulls` both ways and `map_batches`
  answer no rows in polars' dtypes (the declared one, or the return hint's)
  without calling the function; over row groups of 2, 0 and 1 rows, and after
  a filter that keeps no row of one row group, each answers polars' rows and
  is never called with no values; after a filter that keeps no row, no rows
  and no call. The functions append each call to a log the test reads;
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


def _called(name, value):
    # CALLS, the absolute path of the test's log of calls, is the module's
    # last line; each call appends one line, from whichever worker runs it.
    with open(CALLS, "a", encoding="utf-8") as f:
        f.write("{} {!r}\\n".format(name, value))


def tripled_logged(a: int) -> int:
    _called("tripled_logged", a)
    return -1000 if a is None else a * 3 - 1


def shout_logged(s: str) -> str:
    _called("shout_logged", s)
    return "(none)" if s is None else s.upper()


def minus_seven_logged(values):
    _called("minus_seven_logged", len(values))
    return pc.subtract(values, 7)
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

# polars 1.44.2 on zero rows. `map_elements` makes the column without a call:
# `Expr.map_elements` maps each batch with `Series.map_elements`
# (polars/expr/expr.py:5473-5490), which answers a batch whose values are all
# null, as no values are, with `Series::full_null(len, return_dtype)` and no
# call under `skip_nulls=True` (crates/polars-python/src/series/map.rs:25-30)
# and, under `skip_nulls=False`, dispatches to the per-dtype loop over the
# values (map.rs:53-63), which has none to call on. The column
# is the declared dtype, and polars' `Int64` and `String` are pyarrow's
# `int64` and `large_string` (`DataFrame.to_arrow`), as komira's `int64` and
# `-> str` are. Without `return_dtype`, polars infers the dtype by calling the
# function on two dummy values (crates/polars-plan/src/dsl/python_dsl/
# python_udf.rs:173-178, crates/polars-plan/src/dsl/udf.rs:61-78), where
# komira reads the return hint and calls nothing. `map_batches` calls the
# function once with a Series of no values (polars 1.44.2 run on a frame of no
# rows) and holds its answer to the declared dtype (python_udf.rs:107-130), where komira's engine calls nothing
# for a batch of no rows; the column is the same, the empty one of the
# declared dtype. Over rows of row groups [2, 0, 1], polars calls neither
# function for the group of no rows.
ZERO_TYPES = {"id": "int64", "a": "int64", "s": "large_string", "t": "int64", "u": "large_string", "m": "int64"}

# The rows of a file of three row groups, as (ids, values of `a`):
# `filter(pl.col("a") < 100)` keeps no row of the middle one (and drops the
# null of the first, as polars does).
GROUPS = [([0, 1, 2], [1, 2, None]), ([3, 4, 5], [500, 600, 700]), ([6, 7, 8], [4, -5, 6])]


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


def keyed(table, column):
    """The column's values as (id, value) pairs in the order of `id`, for a
    frame whose ids a filter thinned."""
    return sorted(zip(table.column("id").to_pylist(), table.column(column).to_pylist()))


def calls_made(path):
    """The calls the logged functions made since the last look, as sorted
    (function, value) pairs (the value's repr; the length of the array for
    minus_seven_logged), and the log emptied."""
    if not os.path.exists(path):
        return []
    with open(path, encoding="utf-8") as f:
        lines = f.read().splitlines()
    os.remove(path)
    return sorted(tuple(line.split(" ", 1)) for line in lines)


def no_rows(what, got, names):
    """Raises unless the engine's answer `got` has no rows and the columns
    `names`, each of its type in ZERO_TYPES, as polars' answer has."""
    assert got.num_rows == 0, "{}: the engine answered {} rows, polars 0".format(what, got.num_rows)
    have = [(f.name, str(f.type)) for f in got.schema]
    want = [(n, ZERO_TYPES[n]) for n in names]
    assert have == want, "{}: the engine answered the columns {}, polars {}".format(what, have, want)


def batch_lengths(what, calls):
    """The lengths of the arrays minus_seven_logged was called with, raising
    if another function was called or an array had no values."""
    names = sorted({name for name, _ in calls})
    assert names in ([], ["minus_seven_logged"]), "{}: called {}".format(what, names)
    lengths = [int(n) for _, n in calls]
    assert 0 not in lengths, "{}: the function was called with an array of no values ({})".format(what, lengths)
    return lengths


def zero_rows(kpl, pa, pq, work, user, calls):
    """map_elements and map_batches over frames of no rows and over a batch of
    no rows among batches with rows, each held to polars' answer (rows and
    dtypes) and to which calls of the function polars makes (see ZERO_TYPES):
    none for a frame of no rows and none for a batch of no rows."""
    col = kpl.col
    schema = pa.schema([("id", pa.int64()), ("a", pa.int64()), ("s", pa.string())])

    # A frame of no rows, from a file of one row group of no rows (what
    # pq.write_table writes for an empty table) and from a file of no row
    # group at all (a writer closed before any write).
    one_empty_group = os.path.join(work, "one_empty_group.parquet")
    pq.write_table(schema.empty_table(), one_empty_group)
    meta = pq.ParquetFile(one_empty_group).metadata
    assert [meta.row_group(i).num_rows for i in range(meta.num_row_groups)] == [0]
    no_group = os.path.join(work, "no_group.parquet")
    pq.ParquetWriter(no_group, schema).close()
    assert pq.ParquetFile(no_group).metadata.num_row_groups == 0
    for path in (one_empty_group, no_group):
        lf = kpl.scan_parquet(path)
        file = os.path.basename(path)
        programs = [
            # lf.with_columns(pl.col("a").map_elements(tripled, return_dtype=pl.Int64), pl.col("s").map_elements(shout))
            (
                "map_elements, skip_nulls=True, in place",
                lf.with_columns(
                    col("a").map_elements(user.tripled_logged, return_dtype="int64"),
                    col("s").map_elements(user.shout_logged),
                ),
                ["id", "a", "s"],
            ),
            # lf.select("id", pl.col("a").map_elements(tripled, skip_nulls=False).alias("t"), ...("s")...alias("u"))
            (
                "map_elements, skip_nulls=False, typed by the return hint",
                lf.select(
                    col("id"),
                    col("a").map_elements(user.tripled_logged, skip_nulls=False).alias("t"),
                    col("s").map_elements(user.shout_logged, skip_nulls=False).alias("u"),
                ),
                ["id", "t", "u"],
            ),
            # lf.select("id", pl.col("a").map_batches(minus_seven, return_dtype=pl.Int64, is_elementwise=True).alias("m"))
            (
                "map_batches",
                lf.select(
                    col("id"),
                    col("a").map_batches(user.minus_seven_logged, return_dtype=pa.int64(), is_elementwise=True).alias("m"),
                ),
                ["id", "m"],
            ),
        ]
        for what, program, names in programs:
            what = "{} over {}".format(what, file)
            no_rows(what, program.collect().to_arrow(), names)
            made = calls_made(calls)
            assert made == [], "{}: a frame of no rows called {}".format(what, made)

    # Row groups of 2, 0 and 1 rows: the engine reads the middle one as a
    # batch of no rows between two batches with rows.
    middle = os.path.join(work, "middle_empty_group.parquet")
    two = pa.schema([("id", pa.int64()), ("a", pa.int64())])
    with pq.ParquetWriter(middle, two) as w:
        for ids, a in (([0, 1], [4, None]), ([], []), ([2], [-3])):
            w.write_table(pa.table({"id": pa.array(ids, pa.int64()), "a": pa.array(a, pa.int64())}, schema=two))
    meta = pq.ParquetFile(middle).metadata
    assert [meta.row_group(i).num_rows for i in range(meta.num_row_groups)] == [2, 0, 1]
    middle_a = [4, None, -3]
    lf = kpl.scan_parquet(middle)

    # lf.with_columns(pl.col("a").map_elements(tripled, return_dtype=pl.Int64).alias("t")): called with 4 and -3
    got = lf.with_columns(col("a").map_elements(user.tripled_logged, return_dtype="int64").alias("t")).collect().to_arrow()
    same("map_elements over an empty row group", by_id(got, "t"), [None if a is None else user.tripled(a) for a in middle_a])
    made = calls_made(calls)
    assert made == [("tripled_logged", "-3"), ("tripled_logged", "4")], "map_elements over an empty row group called {}".format(made)

    # lf.with_columns(pl.col("a").map_batches(minus_seven, return_dtype=pl.Int64, is_elementwise=True).alias("m"))
    batches = col("a").map_batches(user.minus_seven_logged, return_dtype="int64", is_elementwise=True).alias("m")
    got = lf.with_columns(batches).collect().to_arrow()
    same("map_batches over an empty row group", by_id(got, "m"), user.minus_seven(pa.array(middle_a, pa.int64())).to_pylist())
    lengths = batch_lengths("map_batches over an empty row group", calls_made(calls))
    assert sum(lengths) == 3, "map_batches over an empty row group was called with {} rows in all, not 3".format(lengths)

    # A filter that keeps no row of the middle group of GROUPS, and one that
    # keeps no row at all.
    groups = os.path.join(work, "groups.parquet")
    with pq.ParquetWriter(groups, two) as w:
        for ids, a in GROUPS:
            w.write_table(pa.table({"id": pa.array(ids, pa.int64()), "a": pa.array(a, pa.int64())}, schema=two))
    assert pq.ParquetFile(groups).metadata.num_row_groups == len(GROUPS)
    kept = [(i, a) for ids, values in GROUPS for i, a in zip(ids, values) if a is not None and a < 100]
    lf = kpl.scan_parquet(groups).filter(col("a") < 100)

    # lf.filter(pl.col("a") < 100).with_columns(pl.col("a").map_elements(tripled, return_dtype=pl.Int64, skip_nulls=False).alias("t"))
    elements = col("a").map_elements(user.tripled_logged, return_dtype="int64", skip_nulls=False).alias("t")
    got = lf.with_columns(elements).collect().to_arrow()
    same("map_elements after a filter that empties a group", keyed(got, "t"), [(i, user.tripled(a)) for i, a in kept])
    made = calls_made(calls)
    want = sorted(("tripled_logged", repr(a)) for _, a in kept)
    assert made == want, "map_elements after a filter that empties a group called {}, not {}".format(made, want)

    # lf.filter(pl.col("a") < 100).with_columns(pl.col("a").map_batches(minus_seven, return_dtype=pl.Int64, is_elementwise=True).alias("m"))
    got = lf.with_columns(batches).collect().to_arrow()
    same("map_batches after a filter that empties a group", keyed(got, "m"), [(i, a - 7) for i, a in kept])
    lengths = batch_lengths("map_batches after a filter that empties a group", calls_made(calls))
    assert sum(lengths) == len(kept), "map_batches after a filter that empties a group was called with {} rows in all, not {}".format(
        lengths, len(kept)
    )

    # lf.filter(pl.col("a") > 10_000).with_columns(...("t"), ...("m")): no rows, and no call
    got = (
        kpl.scan_parquet(groups)
        .filter(col("a") > 10_000)
        .with_columns(
            col("a").map_elements(user.tripled_logged, return_dtype="int64", skip_nulls=False).alias("t"),
            col("a").map_batches(user.minus_seven_logged, return_dtype="int64", is_elementwise=True).alias("m"),
        )
        .collect()
        .to_arrow()
    )
    no_rows("map_elements and map_batches after a filter that keeps no row", got, ["id", "a", "t", "m"])
    made = calls_made(calls)
    assert made == [], "a filter that keeps no row called {}".format(made)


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
        calls = os.path.join(work, "calls.txt")
        with open(os.path.join(user_dir, USER_MODULE + ".py"), "w", encoding="utf-8") as f:
            f.write(USER_SOURCE + "\n\nCALLS = {!r}\n".format(calls))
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

        # Frames and batches of no rows.
        zero_rows(kpl, pa, pq, work, user, calls)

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
