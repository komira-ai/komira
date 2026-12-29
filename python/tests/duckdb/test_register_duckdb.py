"""Arrow data written to Parquet and read by komira frames, held to DuckDB's
answer to the same program over the same rows, which DuckDB reads through its
own `register` (`register_duckdb_test`, CPython 3.13, the real libkomira).

Each case writes its rows to a Parquet file in the test's own scratch
directory and reads the file with a frame reader: `komira.read_parquet` (the
pandas shape) or `komira.pl.scan_parquet` (the polars shape).

- a table, a table of one record batch and a table written in row groups of
  three rows, each read by both frame shapes and asked every row, a filter, a filter on a
  bool, a NULL test, a group-by aggregate (count, count of a column, sum, min,
  max, avg), an aggregate of the whole table (the polars shape) and a join
  with a second file: every answer equals DuckDB's over the same rows (a sum
  of integers, which DuckDB answers as a 128-bit integer, as the int64 it
  holds, which is what the frames answer);
- the rows hold a NULL in every column, which every answer keeps as NULL; a
  file of no row keeps its column names and types and counts 0 rows;
- a table shaped as pandas 3 exports one keeps its strings as `large_string`
  in the file: the queries not keyed by the string column equal DuckDB's;
- a komira.DataFrame and a komira.pl.LazyFrame, each filtered and projected,
  answer DuckDB's (and polars-shape literal) rows for the same filter;
- a frame whose file is gone when its plan runs raises the engine's exact
  refusal, and the session answers the next frame;
- a Parquet file with a list or large list column is refused by name with the
  engine's message;
- every flat type, written to Parquet and read back, answers the values it was
  given, NULL included, as the type recorded in HELD_AS (its own where absent),
  but for the types OTHER_OUTCOMES records; each once in a file of one row
  group and once in a file of one-row row groups.

The test is of the `duckdb/` family (python/tests/BUCK): CPython 3.13 alone,
the minor with a pinned DuckDB, on the real libkomira, with the generated plan
modules, duckdb, protobuf and pyarrow.

    test_register_duckdb.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]` (`--runtime-dir`, which the
rule passes, is not read).
"""

import datetime
import decimal
import math
import os
import sys
import tempfile

import komira
import komira.pl as kpl
from komira import KomiraError, _native

# ---- the rows ----------------------------------------------------------------


def sales_columns():
    """Eight rows with a NULL in every column, ties in `region` and a NULL
    region, which make a group of its own."""
    return {
        "id": [1, 2, 3, 4, 5, 6, 7, 8],
        "region": ["east", "west", "east", None, "north", "west", "east", "north"],
        "amount": [120, 80, None, 200, 45, 150, 0, -5],
        "price": [1.5, None, 2.25, 0.5, -1.0, 3.0, 2.25, 0.0],
        "ok": [True, False, None, True, True, False, True, None],
        "day": [datetime.date(2026, 9, d) for d in (1, 2, 3)] + [None] + [datetime.date(2026, 10, d) for d in (1, 2, 3, 4)],
    }


def sales_table():
    import pyarrow as pa

    c = sales_columns()
    return pa.table(
        {
            "id": pa.array(c["id"], pa.int64()),
            "region": pa.array(c["region"], pa.string()),
            "amount": pa.array(c["amount"], pa.int64()),
            "price": pa.array(c["price"], pa.float64()),
            "ok": pa.array(c["ok"], pa.bool_()),
            "day": pa.array(c["day"], pa.date32()),
        }
    )


def targets_table():
    import pyarrow as pa

    return pa.table({"region": ["east", "west", "north"], "target": pa.array([100, 100, 150], pa.int64())})


def pandas_join(t, g):
    j = t.merge(g, on="region")
    return j[j["amount"] > j["target"]][["id", "amount", "target"]].sort_values("id")


# The same program in each frame shape and in SQL over the rows `t` and
# `targets`: (name, SQL for DuckDB, polars-shape program of two LazyFrames,
# pandas-shape program of two DataFrames or None); every query orders its rows
# completely.
QUERIES = (
    (
        "every row",
        "SELECT * FROM t ORDER BY id",
        lambda t, g: t.sort("id"),
        lambda t, g: t.sort_values("id"),
    ),
    (
        "a filter",
        "SELECT id, region, amount FROM t WHERE amount > 50 ORDER BY id",
        lambda t, g: t.filter(kpl.col("amount") > 50).select("id", "region", "amount").sort("id"),
        lambda t, g: t[t["amount"] > 50][["id", "region", "amount"]].sort_values("id"),
    ),
    (
        "a filter on a bool",
        "SELECT id FROM t WHERE ok ORDER BY id",
        lambda t, g: t.filter(kpl.col("ok")).select("id").sort("id"),
        lambda t, g: t[t["ok"]][["id"]].sort_values("id"),
    ),
    (
        "a NULL test",
        "SELECT id FROM t WHERE amount IS NULL OR region IS NULL ORDER BY id",
        lambda t, g: t.filter(kpl.col("amount").is_null() | kpl.col("region").is_null()).select("id").sort("id"),
        lambda t, g: t[t["amount"].isna() | t["region"].isna()][["id"]].sort_values("id"),
    ),
    (
        "a group-by aggregate",
        "SELECT region, count(*) AS n, count(amount) AS counted, sum(amount) AS total,"
        " min(price) AS lo, max(price) AS hi, avg(price) AS mean FROM t GROUP BY region ORDER BY region NULLS LAST",
        lambda t, g: t.group_by("region")
        .agg(
            kpl.len().alias("n"),
            kpl.col("amount").count().alias("counted"),
            kpl.col("amount").sum().alias("total"),
            kpl.col("price").min().alias("lo"),
            kpl.col("price").max().alias("hi"),
            kpl.col("price").mean().alias("mean"),
        )
        .sort("region", nulls_last=True),
        lambda t, g: t.groupby("region", dropna=False).agg(
            n=("id", "size"),
            counted=("amount", "count"),
            total=("amount", "sum"),
            lo=("price", "min"),
            hi=("price", "max"),
            mean=("price", "mean"),
        ),
    ),
    (
        "an aggregate of the whole table",
        "SELECT count(*) AS n, sum(amount) AS total, max(day) AS last_day FROM t",
        lambda t, g: t.select(
            kpl.len().alias("n"), kpl.col("amount").sum().alias("total"), kpl.col("day").max().alias("last_day")
        ),
        None,
    ),
    (
        "a join with a second file",
        "SELECT t.id AS id, t.amount AS amount, g.target AS target FROM t JOIN targets AS g"
        " ON t.region = g.region WHERE t.amount > g.target ORDER BY t.id",
        lambda t, g: t.join(g, on="region")
        .filter(kpl.col("amount") > kpl.col("target"))
        .select("id", "amount", "target")
        .sort("id"),
        lambda t, g: pandas_join(t, g),
    ),
)


# ---- the comparison ------------------------------------------------------------


def answer_of(table):
    """Names, Arrow type names (a large string read as a string, as DuckDB's
    VARCHAR is) and rows of `table`."""
    names = list(table.column_names)
    types = ["string" if str(t) == "large_string" else str(t) for t in table.schema.types]
    return names, types, [tuple(r[n] for n in names) for r in table.to_pylist()]


def cell_equal(a, b):
    if a is None or b is None:
        return a is None and b is None
    if isinstance(a, float) or isinstance(b, float):
        return isinstance(a, float) and isinstance(b, float) and math.isclose(a, b, rel_tol=1e-12, abs_tol=0.0)
    return type(a) is type(b) and a == b


def difference(got, want):
    """None when the two answers are equal, else the first difference."""
    if got[0] != want[0]:
        return "column names {} != {}".format(got[0], want[0])
    if got[1] != want[1]:
        return "column types {} != {}".format(got[1], want[1])
    if len(got[2]) != len(want[2]):
        return "{} rows, expected {}".format(len(got[2]), len(want[2]))
    for i, (g, w) in enumerate(zip(got[2], want[2])):
        if len(g) != len(w) or not all(cell_equal(x, y) for x, y in zip(g, w)):
            return "row {} is {}, expected {}".format(i, g, w)
    return None


def komira_answer(program, *frames, shape):
    """The answer of `program` over `frames`, as the shape ends it: collect()
    for the polars shape, materialize() for the pandas one."""
    out = program(*frames)
    result = out.collect() if shape == "polars" else out.materialize()
    return answer_of(result.to_arrow())


def duckdb_answer(con, sql):
    """DuckDB's answer."""
    cursor = con.execute(sql)
    fetch = getattr(cursor, "to_arrow_table", None) or getattr(cursor, "fetch_arrow_table", None)
    table = fetch() if fetch is not None else cursor.arrow()
    if hasattr(table, "read_all"):
        table = table.read_all()
    # The frames' sum of an int64 is an int64, as pandas' and polars' is;
    # DuckDB's HUGEINT sum reaches Arrow as decimal128(38, 0): compared as the
    # int64 it holds.
    import pyarrow as pa

    for i, t in enumerate(table.schema.types):
        if t == pa.decimal128(38, 0):
            table = table.set_column(i, table.schema.names[i], table.column(i).cast(pa.int64()))
    return answer_of(table)


def duckdb_with(tables):
    """A DuckDB connection with each pyarrow table of `tables` registered
    under its name, through DuckDB's own `register`."""
    import duckdb

    con = duckdb.connect()
    for name, table in tables.items():
        con.register(name, table)
    return con


def write_parquet(work, name, table, row_group_size=None):
    """Writes `table` to `name` in `work` and returns the path."""
    import pyarrow.parquet as pq

    path = os.path.join(work, name)
    pq.write_table(table, path, row_group_size=row_group_size)
    return path


def read_frames(session, sales_path, targets_path, shape):
    if shape == "polars":
        return kpl.scan_parquet(sales_path, session=session), kpl.scan_parquet(targets_path, session=session)
    return komira.read_parquet(sales_path, session=session), komira.read_parquet(targets_path, session=session)


# The queries whose group or join key is the string column: a file that keeps
# its strings as large_string (what pandas 3 and polars write) is refused by the
# engine for them, at execute.
STRING_KEYED = ("a group-by aggregate", "a join with a second file")


def assert_queries_equal_duckdb(
    session, what, sales_path, targets_path, sales_for_duckdb=None, shapes=("polars", "pandas"), skip=()
):
    """Every query of QUERIES, in each of `shapes`, over the two files, equals
    DuckDB's answer over the same rows (`sales_for_duckdb`, a pyarrow table, or
    the sales rows)."""
    con = duckdb_with({"t": sales_table() if sales_for_duckdb is None else sales_for_duckdb, "targets": targets_table()})
    wrong = []
    for shape in shapes:
        frames = read_frames(session, sales_path, targets_path, shape)
        for name, sql, polars_program, pandas_program in QUERIES:
            program = polars_program if shape == "polars" else pandas_program
            if program is None or name in skip:
                continue
            try:
                found = difference(komira_answer(program, *frames, shape=shape), duckdb_answer(con, sql))
            except Exception as e:  # each query is reported, whatever the others do
                found = "{}: {}".format(type(e).__name__, e)
            if found is not None:
                wrong.append("{}, {} shape, {}: {}\n{}".format(what, shape, name, found, sql))
    assert not wrong, "\n".join(wrong)


def raised(call):
    """The KomiraError `call` raises."""
    try:
        call()
    except KomiraError as e:
        return e
    raise AssertionError("no KomiraError was raised")


def write_sales(work):
    return write_parquet(work, "sales.parquet", sales_table())


def write_targets(work):
    return write_parquet(work, "targets.parquet", targets_table())


# ---- Arrow data written to Parquet ---------------------------------------------------


def test_a_registered_pyarrow_table_answers_equal_to_duckdb(work):
    with komira.Session() as s:
        assert_queries_equal_duckdb(s, "pyarrow.Table", write_sales(work), write_targets(work))


def test_a_registered_record_batch_answers_equal_to_duckdb(work):
    import pyarrow as pa

    batch = sales_table().combine_chunks().to_batches()[0]
    path = write_parquet(work, "batch.parquet", pa.Table.from_batches([batch]))
    with komira.Session() as s:
        assert_queries_equal_duckdb(s, "pyarrow.RecordBatch", path, write_targets(work))


def test_a_reader_of_several_batches_answers_equal_to_duckdb(work):
    # Row groups of three rows: the file holds three of them.
    path = write_parquet(work, "groups.parquet", sales_table(), row_group_size=3)
    with komira.Session() as s:
        assert_queries_equal_duckdb(s, "three row groups", path, write_targets(work))


def test_nulls_survive_in_every_column(work):
    path = write_sales(work)
    with komira.Session() as s:
        got = komira.read_parquet(path, session=s).sort_values("id").materialize().to_arrow()
    assert got.to_pylist() == sales_table().to_pylist(), got.to_pylist()
    assert [got.column(n).null_count for n in got.column_names] == [0, 1, 1, 1, 2, 1], got


def test_a_table_of_no_row_keeps_its_schema(work):
    path = write_parquet(work, "none.parquet", sales_table().slice(0, 0))
    with komira.Session() as s:
        got = komira.read_parquet(path, session=s).materialize().to_arrow()
        assert got.num_rows == 0 and got.schema == sales_table().schema, got.schema
        count = kpl.scan_parquet(path, session=s).select(kpl.len().alias("n")).collect().to_arrow().to_pylist()
    assert count == [{"n": 0}], count


def test_a_table_shaped_as_pandas_exports_one_answers_equal_to_duckdb(work):
    import pyarrow as pa

    # pandas 3 exports its string dtype as large_string, and its nullable
    # Int64, Float64 and boolean dtypes as int64, double and bool with NULLs.
    t = sales_table()
    pandas_shaped = t.set_column(1, "region", t.column("region").cast(pa.large_string()))
    path = write_parquet(work, "pandas_shaped.parquet", pandas_shaped)
    with komira.Session() as s:
        assert_queries_equal_duckdb(
            s, "a pandas-shaped pyarrow.Table", path, write_targets(work), pandas_shaped, skip=STRING_KEYED
        )


# ---- frames ---------------------------------------------------------------------------


def test_a_registered_komira_frame_answers_equal_to_duckdb(work):
    with komira.Session() as s:
        assert_queries_equal_duckdb(s, "komira.DataFrame", write_sales(work), write_targets(work), shapes=("pandas",))


def test_a_filtered_frame_registers_the_rows_its_plan_answers(work):
    path = write_sales(work)
    sql = "SELECT id, amount FROM big ORDER BY id"
    with komira.Session() as s:
        frame = komira.read_parquet(path, session=s)
        got = answer_of(frame[frame["amount"] > 100][["id", "amount"]].sort_values("id").materialize().to_arrow())
    con = duckdb_with({})
    con.execute("CREATE VIEW big AS SELECT * FROM read_parquet('{}') WHERE amount > 100".format(path))
    found = difference(got, duckdb_answer(con, sql))
    assert found is None, found


def test_a_registered_polars_shaped_frame_answers_equal_to_duckdb(work):
    path = write_sales(work)
    with komira.Session() as s:
        assert_queries_equal_duckdb(s, "komira.pl.LazyFrame", path, write_targets(work), shapes=("polars",))
        lazy = kpl.scan_parquet(path, session=s).filter(kpl.col("amount") > 100).select("id")
        got = lazy.sort("id").collect().to_arrow().to_pylist()
    assert got == [{"id": 1}, {"id": 4}, {"id": 6}], got


def test_a_frame_the_engine_refuses_raises_and_registers_nothing(work):
    path = write_sales(work)
    targets = write_targets(work)
    with komira.Session() as s:
        frame = komira.read_parquet(path, session=s)
        os.remove(path)
        e = raised(frame.materialize)
        got = (type(e).__name__, str(e).replace(path, "<path>"), e.code, e.step)
        assert got == FRAME_REFUSED, got
        rows = kpl.scan_parquet(targets, session=s).select(kpl.len().alias("n")).collect().to_arrow().to_pylist()
    assert rows == [{"n": 3}], rows


# The frame's file is gone when its plan runs: the engine's own refusal, at
# the step that reads the footer.
FRAME_REFUSED = ("KomiraError", "lower: parquet footer '<path>': no such file, or it cannot be read", None, "lower")


# ---- refusals --------------------------------------------------------------------------


def test_a_type_the_engine_does_not_hold_is_refused_by_name(work):
    import pyarrow as pa

    cases = {
        "list": pa.table({"k": [1, 2], "v": pa.array([[1, 2], None], pa.list_(pa.int64()))}),
        "large_list": pa.table({"v": pa.array([[1], None], pa.large_list(pa.int64()))}),
    }
    with komira.Session() as s:
        got = {}
        for label, table in cases.items():
            path = write_parquet(work, label + ".parquet", table)
            try:
                komira.read_parquet(path, session=s).materialize()
            except KomiraError as e:
                got[label] = (str(e).replace(path, "<path>"), e.step)
            else:
                got[label] = "read"
        assert got == REFUSED_TYPES, got
        # The session answers after each refusal.
        rows = komira.read_parquet(write_sales(work), session=s).materialize().to_arrow().num_rows
    assert rows == 8, rows


# What the engine says of a Parquet column of each type it does not read.
REFUSED_TYPES = {
    "list": ("parquet footer: column 'v' is nested or repeated; only flat files are read", "bind"),
    "large_list": ("parquet footer: column 'v' is nested or repeated; only flat files are read", "bind"),
}


# The flat Arrow types the engine's import takes, one column each with a NULL.
def flat_columns():
    import pyarrow as pa

    day = datetime.date(2026, 9, 1)
    moment = datetime.datetime(2026, 9, 1, 12, 30, 15, 250000)
    return [
        ("bool", pa.array([True, None, False])),
        ("int8", pa.array([-128, None, 127], pa.int8())),
        ("int16", pa.array([-32768, None, 32767], pa.int16())),
        ("int32", pa.array([-(2**31), None, 2**31 - 1], pa.int32())),
        ("int64", pa.array([-(2**63), None, 2**63 - 1], pa.int64())),
        ("uint8", pa.array([0, None, 255], pa.uint8())),
        ("uint16", pa.array([0, None, 65535], pa.uint16())),
        ("uint32", pa.array([0, None, 2**32 - 1], pa.uint32())),
        ("uint64", pa.array([0, None, 2**64 - 1], pa.uint64())),
        ("float32", pa.array([1.5, None, -0.25], pa.float32())),
        ("float64", pa.array([1.5, None, -1e300], pa.float64())),
        ("string", pa.array(["a", None, "é"], pa.string())),
        ("large_string", pa.array(["a", None, ""], pa.large_string())),
        ("binary", pa.array([b"ab", None, b""], pa.binary())),
        ("large_binary", pa.array([b"ab", None, b""], pa.large_binary())),
        ("string_view", pa.array(["a", None, "a longer string than twelve bytes"], pa.string_view())),
        ("binary_view", pa.array([b"ab", None, b"a longer value than twelve bytes"], pa.binary_view())),
        ("date32", pa.array([day, None, datetime.date(1970, 1, 1)], pa.date32())),
        ("date64", pa.array([day, None, datetime.date(1970, 1, 1)], pa.date64())),
        ("timestamp[s]", pa.array([moment.replace(microsecond=0), None, moment.replace(microsecond=0)], pa.timestamp("s"))),
        ("timestamp[ms]", pa.array([moment, None, moment], pa.timestamp("ms"))),
        ("timestamp[us]", pa.array([moment, None, moment], pa.timestamp("us"))),
        ("timestamp[ns]", pa.array([moment, None, moment], pa.timestamp("ns"))),
        ("timestamp[us, UTC]", pa.array([moment, None, moment], pa.timestamp("us", tz="UTC"))),
        ("decimal128(10, 2)", pa.array([decimal.Decimal("12.34"), None, decimal.Decimal("-0.01")], pa.decimal128(10, 2))),
        ("decimal256(40, 2)", pa.array([decimal.Decimal("12.34"), None, decimal.Decimal("-0.01")], pa.decimal256(40, 2))),
        ("time32[ms]", pa.array([datetime.time(12, 30), None, datetime.time(0, 0)], pa.time32("ms"))),
        ("time64[us]", pa.array([datetime.time(12, 30, 0, 5), None, datetime.time(0, 0)], pa.time64("us"))),
        ("duration[us]", pa.array([datetime.timedelta(seconds=3), None, datetime.timedelta(0)], pa.duration("us"))),
        ("dictionary<string>", pa.array(["a", None, "a"]).dictionary_encode()),
        ("dictionary<large_string>", pa.array(["a", None, "a"], pa.large_string()).dictionary_encode()),
    ]


def outcome(s, work, column, sliced=False):
    """What the frame of the Parquet file of the one-column table of `column`
    answers: ("same", answer type) when it reads back the values it was
    given, ("refused", text) when it is refused, else ("other", the values).
    `sliced`: a file of one-row row groups."""
    import pyarrow as pa

    table = pa.table({"v": column})
    path = write_parquet(work, "flat.parquet", table, row_group_size=1 if sliced else None)
    try:
        got = komira.read_parquet(path, session=s).materialize().to_arrow()
    except KomiraError as e:
        return "refused", str(e).replace(path, "<path>")
    want = column.dictionary_decode() if pa.types.is_dictionary(column.type) else column
    if got.column(0).to_pylist() == want.to_pylist():
        return "same", str(got.schema.types[0])
    return "other", repr(got.column(0).to_pylist())


# The type each flat type answers as when it is not its own: Parquet holds no
# string_view, binary_view or dictionary (they read as string and binary), no
# date64 (a date) and no timestamp in seconds (milliseconds).
HELD_AS = {
    "string_view": "string",
    "binary_view": "binary",
    "date64": "date32[day]",
    "timestamp[s]": "timestamp[ms]",
    "dictionary<string>": "string",
    "dictionary<large_string>": "string",
}

# What is read back, for a type that is not read back as itself: the engine
# refuses decimal256 at the reader, and reads a time of day and a duration as
# the integer count of its unit (45000 s past midnight is 45000000 ms).
OTHER_OUTCOMES = {
    "decimal256(40, 2)": ("refused", "Field.decimal128: precision must be in [1, 38], got 40"),
    "time32[ms]": ("other", "[45000000, None, 0]"),
    "time64[us]": ("other", "[45000000005, None, 0]"),
    "duration[us]": ("other", "[3000000, None, 0]"),
}


def test_every_flat_type_reads_back_its_values(work):
    with komira.Session() as s:
        found = [
            ("{}{}".format(label, " sliced" if sliced else ""), label, column, outcome(s, work, column, sliced))
            for label, column in flat_columns()
            for sliced in (False, True)
        ]
    wrong = []
    for case, label, column, (kind, detail) in found:
        want = OTHER_OUTCOMES.get(label, ("same", HELD_AS.get(label, str(column.type))))
        if (kind, detail) != want:
            wrong.append("{}: {} ({}), expected {}".format(case, kind, detail, want))
    assert not wrong, "\n".join(wrong)


TESTS = [
    test_a_registered_pyarrow_table_answers_equal_to_duckdb,
    test_a_registered_record_batch_answers_equal_to_duckdb,
    test_a_reader_of_several_batches_answers_equal_to_duckdb,
    test_a_table_shaped_as_pandas_exports_one_answers_equal_to_duckdb,
    test_nulls_survive_in_every_column,
    test_a_table_of_no_row_keeps_its_schema,
    test_a_registered_komira_frame_answers_equal_to_duckdb,
    test_a_filtered_frame_registers_the_rows_its_plan_answers,
    test_a_registered_polars_shaped_frame_answers_equal_to_duckdb,
    test_a_frame_the_engine_refuses_raises_and_registers_nothing,
    test_a_type_the_engine_does_not_hold_is_refused_by_name,
    test_every_flat_type_reads_back_its_values,
]


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    # The library is loaded before pyarrow and DuckDB are imported.
    _native.load(os.path.join(lib_dir, "libkomira"))
    failed = []
    for test in TESTS:
        try:
            with tempfile.TemporaryDirectory() as work:
                test(work)
            print("ok", test.__name__)
        except Exception as e:  # every test runs, and each failure is listed
            failed.append(test.__name__)
            print("FAIL", test.__name__, "{}: {}".format(type(e).__name__, e))
    if failed:
        raise SystemExit("register: {} of {} tests failed: {}".format(len(failed), len(TESTS), ", ".join(failed)))
    print("register: {} tests over libkomira {}".format(len(TESTS), komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])
