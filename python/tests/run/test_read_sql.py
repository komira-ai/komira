"""`komira.read_sql`, `read_sql_query` and `read_sql_table` on the real
libkomira, over SQLite files made here with the standard library's `sqlite3`
in a directory removed afterwards (komira/_db.py,
docs/design/database_source.md). Checked:

- `read_sql_table`: every column type the type table maps (INTEGER, TEXT,
  REAL, BLOB, DATE, TIMESTAMP and a NULL of each) comes back as the Arrow type
  and the value it should; a BOOLEAN column's stored 0, 1 and NULL come back
  as a bool column of False, True and None, and any other value in it raises
  when the frame runs, naming the column and the row; `columns` selects columns in the order given; the
  table's name is matched without regard to ASCII case; a frame runs again and
  reads the rows the table holds then;
- `read_sql` routes a name that is a table to a table read and any other text,
  or any text given with `params`, to a query read; a missing file or a file
  that is not a database raises its own error from the table probe instead of
  being tried as a query;
- `read_sql_query` with `params` of every served type (int, float, str, bool,
  bytes, date, naive datetime, as a list and as a tuple), in one query and one
  type at a time; a count that is not the query's is refused by the engine;
- verbs over a read: a filter, a sort, `head`, a projection and an assign run
  on the rows SQLite gave;
- failures: a table that is not there raises at the reader, with the engine's
  message, code and step "bind"; a text that is not a query, two statements
  and a statement with no result set raise at the reader; a value whose
  storage class is not its column's raises only when the frame runs, with step
  "execute", also when it is the first row of the table (the probe steps no
  row); a table that gained or lost a column after the read raises
  `DATABASE_SCHEMA_CHANGED` when the frame runs; a file that is not there is
  `StorageError` and is not created;
- every argument of the three readers: each one pandas has and komira refuses
  is refused by full message before the database is touched, `coerce_float`
  and the default of every other is served, a connection object or a string
  komira does not read is refused, and an argument of the wrong type is a
  `TypeError`;
- importing komira and calling a reader loads no database module (`sqlite3`,
  `psycopg`, `pymysql`, `sqlalchemy`, ...), in a new interpreter.

The test is of the `run/` family (python/tests/BUCK): `read_sql_test` runs on
the real libkomira on each supported minor, with the generated plan modules,
protobuf 7.36.2 and pyarrow.

    test_read_sql.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]` (`--runtime-dir`, which
the rule passes, is not read).
"""

import contextlib
import datetime
import json
import os
import sqlite3
import subprocess
import sys
import tempfile

import komira
from komira import _native

SPELLING = 'pass con="sqlite:///<path>"'

# The columns of the table `orders` as komira reads them.
ORDERS_COLUMNS = ["id", "name", "cents", "paid", "price", "data", "day", "at"]
ORDERS_DTYPES = {
    "id": "int64",
    "name": "string",
    "cents": "int64",
    "paid": "int64",
    "price": "float64",
    "data": "binary",
    "day": "date32",
    "at": "timestamp_us",
}
ORDERS = [
    {
        "id": 1,
        "name": "ann",
        "cents": 1500,
        "paid": 1,
        "price": 2.5,
        "data": b"\x00\xff",
        "day": datetime.date(2026, 12, 1),
        "at": datetime.datetime(2026, 12, 1, 10, 30, 5),
    },
    {
        "id": 2,
        "name": "bob",
        "cents": 800,
        "paid": 0,
        "price": 3.25,
        "data": b"",
        "day": datetime.date(2026, 12, 2),
        "at": datetime.datetime(2026, 12, 2, 0, 0, 0),
    },
    {"id": 3, "name": None, "cents": 2500, "paid": 1, "price": None, "data": None, "day": None, "at": None},
]


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def failed(call, cls, code, step, message):
    """`call` raises exactly the error `message` of class `cls`, with `code`
    and `step`; the error."""
    e = raised(call)
    assert type(e) is cls, repr(e)
    assert (e.code, e.step) == (code, step), (e.code, e.step)
    assert str(e) == message, str(e)
    return e


def failed_in_stream(call, code, message):
    """`call` raises a `KomiraError` of the execute step whose text ends with
    `message` (pyarrow puts its own words before the engine's)."""
    e = raised(call)
    assert type(e) is komira.KomiraError, repr(e)
    assert (e.code, e.step) == (code, "execute"), (e.code, e.step)
    assert str(e).endswith(message), str(e)
    return e


def refused(call, message):
    """`call` raises exactly the `UnsupportedOperation` `message`, which has no code."""
    return failed(call, komira.UnsupportedOperation, None, None, message)


def run_sql(path, *statements):
    connection = sqlite3.connect(path)
    try:
        for statement in statements:
            connection.execute(statement)
        connection.commit()
    finally:
        connection.close()


def make_orders(directory, name="shop.db"):
    path = os.path.join(directory, name)
    run_sql(
        path,
        "CREATE TABLE orders(id INTEGER, name TEXT, cents INTEGER, paid INTEGER, price REAL, data BLOB, "
        "day DATE, at TIMESTAMP)",
        "INSERT INTO orders VALUES (1, 'ann', 1500, 1, 2.5, x'00ff', '2026-12-01', '2026-12-01 10:30:05')",
        "INSERT INTO orders VALUES (2, 'bob', 800, 0, 3.25, x'', '2026-12-02', '2026-12-02 00:00:00')",
        "INSERT INTO orders VALUES (3, NULL, 2500, 1, NULL, NULL, NULL, NULL)",
    )
    return path


@contextlib.contextmanager
def work():
    """A session, a directory removed afterwards, and the path of `shop.db` in it."""
    with tempfile.TemporaryDirectory() as d:
        d = os.path.realpath(d)
        with komira.Session() as s:
            yield s, d, make_orders(d)


def con(path):
    return "sqlite:///" + path


def rows_of(df, key="id"):
    return sorted(df.materialize().to_arrow().to_pylist(), key=lambda r: r[key])


def ids_of(df):
    return sorted(df.materialize().to_arrow().column("id").to_pylist())


def scan_key(df):
    (key,) = list(df._sources)
    return key


# ---- read_sql_table -------------------------------------------------------------


def test_read_sql_table_reads_every_type_of_the_type_table():
    with work() as (s, _, path):
        df = komira.read_sql_table("orders", con(path), session=s)
        assert df.columns == ORDERS_COLUMNS, df.columns
        assert df.dtypes == ORDERS_DTYPES, df.dtypes
        assert rows_of(df) == ORDERS
        assert scan_key(df).startswith(f"sqlite:{path} table=orders#"), scan_key(df)


def test_read_sql_table_columns_are_the_frames_own_selection_in_the_order_given():
    with work() as (s, _, path):
        df = komira.read_sql_table("orders", con(path), columns=["price", "id"], session=s)
        assert df.columns == ["price", "id"], df.columns
        got = sorted(df.materialize().to_arrow().to_pylist(), key=lambda r: r["id"])
        assert got == [{"price": 2.5, "id": 1}, {"price": 3.25, "id": 2}, {"price": None, "id": 3}], got
        assert [list(r) for r in got] == [["price", "id"]] * 3
        df = komira.read_sql_table("orders", con(path), columns=("name",), session=s)
        assert sorted(df.materialize().to_arrow().to_pylist(), key=lambda r: (r["name"] is None, r["name"] or "")) == [
            {"name": "ann"},
            {"name": "bob"},
            {"name": None},
        ]
        e = raised(lambda: komira.read_sql_table("orders", con(path), columns=["nope"], session=s))
        assert type(e) is KeyError and e.args[0].startswith("no column named 'nope' in this frame"), repr(e)


def test_read_sql_table_matches_the_name_without_regard_to_ascii_case():
    with work() as (s, _, path):
        df = komira.read_sql_table("ORDERS", con(path), session=s)
        assert rows_of(df) == ORDERS


def test_a_frame_reads_the_rows_the_table_holds_when_it_runs():
    with work() as (s, _, path):
        df = komira.read_sql_table("orders", con(path), columns=["id"], session=s)
        assert ids_of(df) == [1, 2, 3]
        run_sql(path, "INSERT INTO orders (id) VALUES (4)")
        assert ids_of(df) == [1, 2, 3, 4]
        assert ids_of(df) == [1, 2, 3, 4]


def test_verbs_run_on_the_rows_sqlite_gave():
    with work() as (s, _, path):
        df = komira.read_sql_table("orders", con(path), session=s)
        assert ids_of(df[df["cents"] > 1000]) == [1, 3]
        got = df.sort_values("cents", ascending=False).head(2).materialize().to_arrow().column("id").to_pylist()
        assert got == [3, 1], got
        sub = df[["id", "cents"]]
        got = sub.assign(double=sub["cents"] * 2).sort_values("id").materialize().to_arrow().to_pylist()
        assert got == [
            {"id": 1, "cents": 1500, "double": 3000},
            {"id": 2, "cents": 800, "double": 1600},
            {"id": 3, "cents": 2500, "double": 5000},
        ], got
        assert len(ids_of(komira.read_sql_query("SELECT id FROM orders", con(path), session=s).head(2))) == 2


# ---- read_sql -------------------------------------------------------------------


def test_read_sql_routes_a_table_name_to_a_table_read_and_other_text_to_a_query():
    with work() as (s, _, path):
        table = komira.read_sql("orders", con(path), session=s)
        assert scan_key(table).startswith(f"sqlite:{path} table=orders#"), scan_key(table)
        assert rows_of(table) == ORDERS
        query = komira.read_sql("SELECT id, cents FROM orders WHERE cents > 1000", con(path), session=s)
        assert scan_key(query).startswith(f"sqlite:{path} query#"), scan_key(query)
        assert query.columns == ["id", "cents"], query.columns
        assert rows_of(query) == [{"id": 1, "cents": 1500}, {"id": 3, "cents": 2500}]


def test_read_sql_with_params_is_a_query_even_for_a_table_name():
    with work() as (s, _, path):
        df = komira.read_sql("SELECT id FROM orders WHERE cents > ?", con(path), params=[1000], session=s)
        assert scan_key(df).startswith(f"sqlite:{path} query#"), scan_key(df)
        assert ids_of(df) == [1, 3]
        df = komira.read_sql("SELECT id FROM orders WHERE cents > ?", con(path), params=(1000,), session=s)
        assert ids_of(df) == [1, 3]


def test_read_sql_columns_select_a_tables_columns_and_are_refused_for_a_query():
    with work() as (s, _, path):
        df = komira.read_sql("orders", con(path), columns=["name", "id"], session=s)
        assert df.columns == ["name", "id"], df.columns
        refused(
            lambda: komira.read_sql("SELECT id FROM orders", con(path), columns=["id"], session=s),
            "read_sql(columns=...) names a query, not a table: "
            "columns applies to a table name only; select the columns in the query",
        )
        refused(
            lambda: komira.read_sql("SELECT id FROM orders WHERE id > ?", con(path), params=[1], columns=["id"], session=s),
            "read_sql(columns=...) names a query, not a table: "
            "columns applies to a table name only; select the columns in the query",
        )


def test_read_sql_of_text_that_is_neither_a_table_nor_a_query_raises_the_querys_error():
    with work() as (s, _, path):
        e = raised(lambda: komira.read_sql("nope", con(path), session=s))
        assert type(e) is komira.KomiraError, repr(e)
        assert (e.code, e.step) == ("DATABASE_SERVER_ERROR", "bind"), (e.code, e.step)
        assert str(e) == f"bind: DATABASE_SERVER_ERROR: read sqlite:{path} rc=1", str(e)


def test_read_sql_of_a_missing_file_and_of_a_file_that_is_not_a_database_do_not_try_a_query():
    with work() as (s, d, _):
        missing = os.path.join(d, "missing.db")
        failed(
            lambda: komira.read_sql("orders", con(missing), session=s),
            komira.StorageError,
            "STORAGE_NOT_FOUND",
            "bind",
            f"bind: STORAGE_NOT_FOUND: open sqlite:{missing}: the file does not exist",
        )
        text = os.path.join(d, "notes.db")
        with open(text, "wb") as f:
            f.write(b"this is not a database, and is longer than the sixteen bytes of a header" * 4)
        failed(
            lambda: komira.read_sql("orders", con(text), session=s),
            komira.KomiraError,
            "DATABASE_FILE_NOT_A_DATABASE",
            "bind",
            f"bind: DATABASE_FILE_NOT_A_DATABASE: read sqlite:{text} table=orders: the file is not a SQLite database",
        )


# ---- read_sql_query -------------------------------------------------------------


def test_read_sql_query_binds_params_of_every_served_type_one_at_a_time():
    day = datetime.date(2026, 12, 1)
    stamp = datetime.datetime(2026, 12, 1, 10, 30, 5)
    cases = [
        ("cents = ?", 1500, [1]),
        ("cents > ?", 1000, [1, 3]),
        ("paid = ?", True, [1, 3]),
        ("paid = ?", False, [2]),
        ("price < ?", 3.0, [1]),
        ("name = ?", "bob", [2]),
        ("data = ?", b"\x00\xff", [1]),
        ("data = ?", bytearray(b"\x00\xff"), [1]),
        ("day = ?", day, [1]),
        ("at = ?", stamp, [1]),
        ("day = ?", "2026-12-02", [2]),
    ]
    with work() as (s, _, path):
        for where, value, want in cases:
            for params in ([value], (value,)):
                df = komira.read_sql_query(f"SELECT id FROM orders WHERE {where}", con(path), params=params, session=s)
                assert ids_of(df) == want, (where, value, ids_of(df))


def test_read_sql_query_binds_every_type_in_one_query_in_order():
    with work() as (s, _, path):
        text = (
            "SELECT id, name FROM orders WHERE cents > ? AND paid = ? AND price < ? AND name = ? "
            "AND data = ? AND day = ? AND at = ?"
        )
        params = [
            1000,
            True,
            3.0,
            "ann",
            b"\x00\xff",
            datetime.date(2026, 12, 1),
            datetime.datetime(2026, 12, 1, 10, 30, 5),
        ]
        df = komira.read_sql_query(text, con(path), params=params, session=s)
        assert rows_of(df) == [{"id": 1, "name": "ann"}], rows_of(df)
        assert scan_key(df).startswith(f"sqlite:{path} query#"), scan_key(df)
        # The same text with other values is another read.
        other = komira.read_sql_query(text, con(path), params=[0] + params[1:], session=s)
        assert scan_key(other).split("#")[0] == scan_key(df).split("#")[0]
        assert scan_key(other) != scan_key(df)


def test_read_sql_query_with_eleven_params_binds_them_in_order():
    with work() as (s, _, path):
        marks = ", ".join("?" for _ in range(11))
        df = komira.read_sql_query(
            f"SELECT id FROM orders WHERE id IN ({marks})", con(path), params=[9, 8, 7, 6, 5, 4, 3, 2, 1, 0, 10], session=s
        )
        assert ids_of(df) == [1, 2, 3]
        text = "SELECT id FROM orders WHERE id = ? OR " + " OR ".join("id = ?" for _ in range(10))
        df = komira.read_sql_query(text, con(path), params=[3] + [0] * 3 + [2] + [0] * 6, session=s)
        assert ids_of(df) == [2, 3]


def test_read_sql_query_refuses_a_count_of_params_that_is_not_the_querys():
    with work() as (s, _, path):
        failed(
            lambda: komira.read_sql_query("SELECT id FROM orders WHERE id > ? AND id < ?", con(path), params=[1], session=s),
            komira.KomiraError,
            "DATABASE_SERVER_ERROR",
            "bind",
            f"bind: DATABASE_SERVER_ERROR: read sqlite:{path}: the query has 2 parameters and 1 values were given",
        )
        failed(
            lambda: komira.read_sql_query("SELECT id FROM orders", con(path), params=[1, 2], session=s),
            komira.KomiraError,
            "DATABASE_SERVER_ERROR",
            "bind",
            f"bind: DATABASE_SERVER_ERROR: read sqlite:{path}: the query has 0 parameters and 2 values were given",
        )


def test_read_sql_query_refuses_text_that_holds_no_one_result_set_and_changes_nothing():
    with work() as (s, _, path):
        failed(
            lambda: komira.read_sql_query("SELECT 1; SELECT 2", con(path), session=s),
            komira.KomiraError,
            "DATABASE_QUERY_NOT_ONE_RESULT",
            "bind",
            f"bind: DATABASE_QUERY_NOT_ONE_RESULT: read sqlite:{path}: the query text holds more than one statement",
        )
        failed(
            lambda: komira.read_sql_query("CREATE TABLE made(a)", con(path), session=s),
            komira.KomiraError,
            "DATABASE_QUERY_NOT_ONE_RESULT",
            "bind",
            f"bind: DATABASE_QUERY_NOT_ONE_RESULT: read sqlite:{path}: the query returns no result set",
        )
        connection = sqlite3.connect(path)
        try:
            names = [r[0] for r in connection.execute("SELECT name FROM sqlite_master")]
        finally:
            connection.close()
        assert names == ["orders"], names


def test_read_sql_query_leaves_the_text_as_written():
    with work() as (s, _, path):
        text = "  SELECT id FROM orders WHERE name = 'a?b' ;  "
        df = komira.read_sql_query(text, con(path), session=s)
        assert ids_of(df) == []


# ---- failures -------------------------------------------------------------------


def test_a_table_that_is_not_there_raises_at_the_reader_with_the_engines_message():
    with work() as (s, _, path):
        failed(
            lambda: komira.read_sql_table("nope", con(path), session=s),
            komira.KomiraError,
            "DATABASE_TABLE_NOT_FOUND",
            "bind",
            f"bind: DATABASE_TABLE_NOT_FOUND: read sqlite:{path} table=nope",
        )
        # The session still answers.
        assert rows_of(komira.read_sql_table("orders", con(path), session=s)) == ORDERS


def test_a_file_that_is_not_there_is_a_storage_error_and_is_not_created():
    with work() as (s, d, _):
        missing = os.path.join(d, "missing.db")
        message = f"bind: STORAGE_NOT_FOUND: open sqlite:{missing}: the file does not exist"
        for call in (
            lambda: komira.read_sql_table("orders", con(missing), session=s),
            lambda: komira.read_sql_query("SELECT 1", con(missing), session=s),
            lambda: komira.read_sql("orders", con(missing), session=s),
        ):
            failed(call, komira.StorageError, "STORAGE_NOT_FOUND", "bind", message)
        assert sorted(os.listdir(d)) == ["shop.db"], os.listdir(d)
        assert not os.path.exists(missing)


def test_a_relative_path_is_read_from_the_working_directory_of_the_call():
    with work() as (s, d, _):
        here = os.getcwd()
        os.chdir(d)
        try:
            df = komira.read_sql_table("orders", "sqlite:///shop.db", columns=["id"], session=s)
            assert scan_key(df).startswith(f"sqlite:{os.path.join(d, 'shop.db')} table=orders#"), scan_key(df)
        finally:
            os.chdir(here)
        assert ids_of(df) == [1, 2, 3]


def test_a_query_whose_result_repeats_a_column_name_is_refused_with_the_spelling_that_works():
    with work() as (s, _, path):
        refused(
            lambda: komira.read_sql_query("SELECT id, id FROM orders", con(path), session=s),
            "the database answered the column name 'id' more than once, which a frame does not hold: "
            "give each its own name in the query (for example `id AS id_2`)",
        )
        df = komira.read_sql_query("SELECT id, id AS id_2 FROM orders", con(path), session=s)
        assert df.columns == ["id", "id_2"]


def test_a_value_that_is_not_its_columns_type_raises_only_when_the_frame_runs():
    with work() as (s, d, _):
        path = os.path.join(d, "mismatch.db")
        run_sql(path, "CREATE TABLE m(n INTEGER)", "INSERT INTO m VALUES ('abc')", "INSERT INTO m VALUES (2)")
        message = (
            f"DATABASE_VALUE_TYPE_MISMATCH: read sqlite:{path} table=m column=n: "
            "declared as 'INTEGER' (BIGINT), found a value of storage class text"
        )
        # The probe steps no row, so the reader returns, and the first row fails at the terminal.
        df = komira.read_sql_table("m", con(path), session=s)
        assert df.columns == ["n"] and df.dtypes == {"n": "int64"}
        failed_in_stream(lambda: df.materialize().to_arrow(), "DATABASE_VALUE_TYPE_MISMATCH", message)
        # So does a query whose column is the table's, and a read through read_sql.
        failed_in_stream(
            lambda: komira.read_sql_query("SELECT n FROM m", con(path), session=s).materialize().to_arrow(),
            "DATABASE_VALUE_TYPE_MISMATCH",
            message.replace(" table=m", ""),
        )
        failed_in_stream(
            lambda: komira.read_sql("m", con(path), session=s).materialize().to_arrow(),
            "DATABASE_VALUE_TYPE_MISMATCH",
            message,
        )


def test_a_boolean_column_reads_as_bool_and_refuses_any_other_value_when_the_frame_runs():
    with work() as (s, d, _):
        path = os.path.join(d, "flags.db")
        run_sql(
            path,
            "CREATE TABLE f(id INTEGER, ok BOOLEAN)",
            "INSERT INTO f VALUES (1, 1), (2, 0), (3, NULL)",
            "CREATE TABLE g(id INTEGER, ok BOOLEAN)",
            "INSERT INTO g VALUES (1, 0), (2, 'true')",
        )
        df = komira.read_sql_table("f", con(path), session=s)
        assert df.dtypes == {"id": "int64", "ok": "bool"}, df.dtypes
        assert rows_of(df) == [{"id": 1, "ok": True}, {"id": 2, "ok": False}, {"id": 3, "ok": None}]
        bad = komira.read_sql_table("g", con(path), session=s)
        assert bad.dtypes == {"id": "int64", "ok": "bool"}, bad.dtypes
        failed_in_stream(
            lambda: bad.materialize().to_arrow(),
            "DATABASE_VALUE_TYPE_MISMATCH",
            f"DATABASE_VALUE_TYPE_MISMATCH: read sqlite:{path} table=g column=ok row=2: "
            "declared as 'BOOLEAN' (BOOLEAN), found a value of storage class text",
        )


def test_a_text_that_is_not_utf8_fails_when_the_frame_runs_without_the_value():
    with work() as (s, d, _):
        path = os.path.join(d, "bytes.db")
        run_sql(path, "CREATE TABLE b(t TEXT)", "INSERT INTO b VALUES (CAST(x'ff41' AS TEXT))")
        df = komira.read_sql_table("b", con(path), session=s)
        failed_in_stream(
            lambda: df.materialize().to_arrow(),
            "DATABASE_VALUE_UNREPRESENTABLE",
            f"DATABASE_VALUE_UNREPRESENTABLE: read sqlite:{path} table=b column=t: a TEXT value is not valid UTF-8",
        )


def test_a_table_that_gained_or_lost_a_column_after_the_read_is_refused_when_the_frame_runs():
    with work() as (s, d, path):
        df = komira.read_sql_table("orders", con(path), session=s)
        run_sql(path, "ALTER TABLE orders ADD COLUMN extra TEXT")
        failed_in_stream(
            lambda: df.materialize().to_arrow(),
            "DATABASE_SCHEMA_CHANGED",
            f"DATABASE_SCHEMA_CHANGED: read sqlite:{path} table=orders column=extra: the column is new",
        )
        other = os.path.join(d, "other.db")
        run_sql(other, "CREATE TABLE t(id INTEGER, n TEXT)", "INSERT INTO t VALUES (1, 'a')")
        df = komira.read_sql_table("t", con(other), session=s)
        run_sql(other, "DROP TABLE t", "CREATE TABLE t(id INTEGER)")
        failed_in_stream(
            lambda: df.materialize().to_arrow(),
            "DATABASE_SCHEMA_CHANGED",
            f"DATABASE_SCHEMA_CHANGED: read sqlite:{other} table=t column=n: the column is no longer there",
        )


# ---- the arguments --------------------------------------------------------------


def reasons():
    """The reason each refused argument gives, which the message follows its `name=value` with."""
    return {
        "index_col": "is refused because komira frames have no index: read without it, then call set_index on "
        "the result of to_pandas()",
        "chunksize": "reads the result in chunks, which komira does not do here: run the frame with "
        ".materialize().to_reader(), which hands out batches",
        "parse_dates": "is not read: cast the column to a date or timestamp with astype",
        "dtype": "is not read: cast the columns with astype",
        "dtype_backend": "is not read: a frame's types are Arrow types until to_pandas(); leave dtype_backend out",
    }


def test_every_argument_komira_refuses_is_refused_by_full_message_before_the_database_is_touched():
    with tempfile.TemporaryDirectory() as d:
        missing = con(os.path.join(os.path.realpath(d), "never.db"))
        reason = reasons()
        with komira.Session() as s:
            readers = {
                "read_sql": lambda **kw: komira.read_sql("orders", missing, session=s, **kw),
                "read_sql_query": lambda **kw: komira.read_sql_query("SELECT 1", missing, session=s, **kw),
                "read_sql_table": lambda **kw: komira.read_sql_table("orders", missing, session=s, **kw),
            }
            wants = {
                "index_col": (["id"], "['id']"),
                "chunksize": (10, "10"),
                "parse_dates": (["day"], "['day']"),
                "dtype": ({"id": "int32"}, "{'id': 'int32'}"),
                "dtype_backend": ("pyarrow", "'pyarrow'"),
            }
            for name, call in readers.items():
                for argument, (value, shown) in wants.items():
                    if argument == "dtype" and name == "read_sql_table":
                        continue
                    refused(lambda: call(**{argument: value}), f"{name}({argument}={shown}) {reason[argument]}")
            refused(
                lambda: komira.read_sql_table("orders", missing, schema="public", session=s),
                "read_sql_table(schema=...) is read on Postgres only; name the table without a schema",
            )
            assert os.listdir(d) == [], os.listdir(d)


def test_the_default_of_every_argument_and_coerce_float_are_served():
    with work() as (s, _, path):
        c = con(path)
        for df in (
            komira.read_sql("orders", c, None, True, None, None, None, None, komira._db._NO_DEFAULT, None, session=s),
            komira.read_sql("orders", c, coerce_float=False, session=s),
            komira.read_sql_table("orders", c, None, None, False, None, None, None, komira._db._NO_DEFAULT, session=s),
            komira.read_sql_table("orders", c, schema=None, coerce_float=False, session=s),
        ):
            assert rows_of(df) == ORDERS
        for df in (
            komira.read_sql_query("SELECT * FROM orders", c, None, True, None, None, None, None, komira._db._NO_DEFAULT, session=s),
            komira.read_sql_query("SELECT * FROM orders", c, coerce_float=False, params=None, session=s),
        ):
            assert rows_of(df) == ORDERS
        assert repr(komira._db._NO_DEFAULT) == "<no_default>"


def test_a_connection_object_and_a_string_komira_does_not_read_are_refused_at_every_reader():
    with work() as (s, _, path):
        connection = sqlite3.connect(path)
        try:
            for name, call in (
                ("read_sql", lambda c: komira.read_sql("orders", c, session=s)),
                ("read_sql_query", lambda c: komira.read_sql_query("SELECT 1", c, session=s)),
                ("read_sql_table", lambda c: komira.read_sql_table("orders", c, session=s)),
            ):
                refused(
                    lambda: call(connection),
                    f"{name}(con=<sqlite3.Connection>) reads through komira's own driver: {SPELLING}",
                )
                string = "postgresql://app:secret@db.example.com:5432/crm"
                e = failed(
                    lambda: call(string),
                    komira.UnsupportedOperation,
                    "DATABASE_LOCATION_REFUSED",
                    "bind",
                    f"DATABASE_LOCATION_REFUSED: {name}(con=...) is a postgresql URL, which komira does not read yet: {SPELLING}",
                )
                assert string not in str(e) and "secret" not in str(e), str(e)
                failed(
                    lambda: call(f"sqlite:///{path}?mode=ro"),
                    komira.UnsupportedOperation,
                    "DATABASE_LOCATION_REFUSED",
                    "bind",
                    f"DATABASE_LOCATION_REFUSED: {name}(con=...) has the query parameter 'mode', "
                    "which komira does not read on sqlite: remove it",
                )
                failed(
                    lambda: call("sqlite://"),
                    komira.UnsupportedOperation,
                    "DATABASE_LOCATION_REFUSED",
                    "bind",
                    f"DATABASE_LOCATION_REFUSED: {name}(con=...) names no database file, "
                    f"and an in-memory database has none komira can open: {SPELLING}",
                )
        finally:
            connection.close()


def test_params_komira_cannot_bind_are_refused_at_the_reader_before_the_database_is_touched():
    with work() as (s, _, path):
        c = con(path)
        refused(
            lambda: komira.read_sql_query("SELECT id FROM orders WHERE id = :id", c, params={"id": 1}, session=s),
            "read_sql_query(params=<dict>) is not read: pass a list or tuple of values for SQLite's ? placeholders",
        )
        refused(
            lambda: komira.read_sql("SELECT id FROM orders WHERE id = ?", c, params=[None], session=s),
            "read_sql(params[0]=None) is refused: SQLite binds no NULL through params, so write NULL in the query text",
        )
        refused(
            lambda: komira.read_sql_query("SELECT id FROM orders WHERE id = ?", c, params=[2**63], session=s),
            "read_sql_query(params[0]) is an int outside the range of a 64-bit integer, which SQLite binds: "
            "pass the value as text and cast it in the query",
        )
        aware = datetime.datetime(2026, 12, 1, tzinfo=datetime.timezone.utc)
        refused(
            lambda: komira.read_sql_query("SELECT id FROM orders WHERE at = ?", c, params=[aware], session=s),
            "read_sql_query(params[0]) is a datetime with a time zone, which SQLite has no type for: "
            "convert it to the zone you mean and pass it with tzinfo=None",
        )
        refused(
            lambda: komira.read_sql_query("SELECT id FROM orders WHERE id = ?", c, params=[object()], session=s),
            "read_sql_query(params[0]=<object>) is not a type SQLite binds: pass an int, float, str, bool, bytes, "
            "datetime.date or naive datetime.datetime",
        )


def test_an_argument_of_the_wrong_type_is_a_type_error_before_the_database_is_touched():
    with work() as (s, _, path):
        c = con(path)
        cases = [
            (lambda: komira.read_sql_table(5, c, session=s), "table_name must be a str, not int"),
            (lambda: komira.read_sql(None, c, session=s), "sql must be a str, not NoneType"),
            (lambda: komira.read_sql_query(b"SELECT 1", c, session=s), "sql must be a str, not bytes"),
            (lambda: komira.read_sql_table("orders", c, columns="id", session=s), "columns must be a list of column names, not str"),
            (lambda: komira.read_sql("orders", c, columns=[1], session=s), "a column name must be a str, not int"),
            (lambda: komira.read_sql_table("orders", c, session="s"), "session must be a komira Session, not str"),
        ]
        for call, message in cases:
            e = raised(call)
            assert type(e) is TypeError and str(e) == message, repr(e)


# ---- no database library --------------------------------------------------------

_CHILD = (
    "import json, os, sys\n"
    "sys.path[:] = json.loads(sys.argv[1])\n"
    "lib_dir, path = sys.argv[2], sys.argv[3]\n"
    "import komira\n"
    "from komira import _native\n"
    "NAMES = ('sqlite3', '_sqlite3', 'psycopg', 'psycopg2', 'pymysql', 'MySQLdb', 'sqlalchemy')\n"
    "found = [n for n in NAMES if n in sys.modules]\n"
    "assert not found, 'importing komira loaded ' + ', '.join(found)\n"
    "_native.load(os.path.join(lib_dir, 'libkomira'))\n"
    "with komira.Session() as s:\n"
    "    table = komira.read_sql_table('orders', 'sqlite:///' + path, session=s)\n"
    "    query = komira.read_sql_query('SELECT id FROM orders WHERE id > ?', 'sqlite:///' + path, params=[1], session=s)\n"
    "    rows = [table.materialize().to_arrow().num_rows, query.materialize().to_arrow().num_rows]\n"
    "found = [n for n in NAMES if n in sys.modules]\n"
    "print(json.dumps([rows, found]))\n"
)


def test_importing_komira_and_calling_a_reader_loads_no_database_module():
    with tempfile.TemporaryDirectory() as d:
        path = make_orders(os.path.realpath(d))
        argv = [sys.executable, "-I", "-S", "-c", _CHILD, json.dumps(sys.path), LIB_DIR[0], path]
        proc = subprocess.run(argv, stdin=subprocess.DEVNULL, capture_output=True, text=True)
        assert proc.returncode == 0, "the child failed\n--- stdout ---\n{}--- stderr ---\n{}".format(proc.stdout, proc.stderr)
        rows, found = json.loads(proc.stdout.strip().splitlines()[-1])
        assert rows == [3, 2], rows
        assert found == [], found


TESTS = [
    test_a_boolean_column_reads_as_bool_and_refuses_any_other_value_when_the_frame_runs,
    test_read_sql_table_reads_every_type_of_the_type_table,
    test_read_sql_table_columns_are_the_frames_own_selection_in_the_order_given,
    test_read_sql_table_matches_the_name_without_regard_to_ascii_case,
    test_a_frame_reads_the_rows_the_table_holds_when_it_runs,
    test_verbs_run_on_the_rows_sqlite_gave,
    test_read_sql_routes_a_table_name_to_a_table_read_and_other_text_to_a_query,
    test_read_sql_with_params_is_a_query_even_for_a_table_name,
    test_read_sql_columns_select_a_tables_columns_and_are_refused_for_a_query,
    test_read_sql_of_text_that_is_neither_a_table_nor_a_query_raises_the_querys_error,
    test_read_sql_of_a_missing_file_and_of_a_file_that_is_not_a_database_do_not_try_a_query,
    test_read_sql_query_binds_params_of_every_served_type_one_at_a_time,
    test_read_sql_query_binds_every_type_in_one_query_in_order,
    test_read_sql_query_with_eleven_params_binds_them_in_order,
    test_read_sql_query_refuses_a_count_of_params_that_is_not_the_querys,
    test_read_sql_query_refuses_text_that_holds_no_one_result_set_and_changes_nothing,
    test_read_sql_query_leaves_the_text_as_written,
    test_a_table_that_is_not_there_raises_at_the_reader_with_the_engines_message,
    test_a_file_that_is_not_there_is_a_storage_error_and_is_not_created,
    test_a_relative_path_is_read_from_the_working_directory_of_the_call,
    test_a_query_whose_result_repeats_a_column_name_is_refused_with_the_spelling_that_works,
    test_a_value_that_is_not_its_columns_type_raises_only_when_the_frame_runs,
    test_a_text_that_is_not_utf8_fails_when_the_frame_runs_without_the_value,
    test_a_table_that_gained_or_lost_a_column_after_the_read_is_refused_when_the_frame_runs,
    test_every_argument_komira_refuses_is_refused_by_full_message_before_the_database_is_touched,
    test_the_default_of_every_argument_and_coerce_float_are_served,
    test_a_connection_object_and_a_string_komira_does_not_read_are_refused_at_every_reader,
    test_params_komira_cannot_bind_are_refused_at_the_reader_before_the_database_is_touched,
    test_an_argument_of_the_wrong_type_is_a_type_error_before_the_database_is_touched,
    test_importing_komira_and_calling_a_reader_loads_no_database_module,
]

# The directory of libkomira, set by `main` for the test that starts a new interpreter.
LIB_DIR = [""]


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    LIB_DIR[0] = lib_dir
    _native.load(os.path.join(lib_dir, "libkomira"))
    assert komira.abi_version() >= 1011, komira.abi_version()
    for test in TESTS:
        test()
        print("ok", test.__name__)
    print("read_sql: {} cases over libkomira {}".format(len(TESTS), komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])
