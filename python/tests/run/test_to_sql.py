"""`DataFrame.to_sql` on the real libkomira, into SQLite files made and read
back here with the standard library's `sqlite3`, in a directory removed
afterwards (komira/_db.py, docs/design/database_table_write.md). Checked:

- test_to_sql_if_exists_modes: `fail` creates a table and raises
  `DatabaseError` (`DATABASE_TABLE_EXISTS`, step "execute") on an existing one,
  leaving the file's bytes as they were; `replace` drops the table and
  creates it from the frame, also when the old table had other columns;
  `append` adds the rows to a table and creates a missing one; `delete_rows`
  empties a table and keeps its columns, and creates a missing one. Each call
  returns the rows written, and the table read back with `sqlite3` is what
  pandas' `to_sql` leaves for the same mode (values, NULLs, column names and
  order); a verb over the frame (a filter) writes the rows the frame has;
- test_to_sql_refuses_by_name: every argument komira refuses, a connection
  object and a string komira does not write, by exact message and class,
  before the library is called, and no file is created by any of them;
- test_to_sql_constraint_violation_is_a_database_error: a row a table's NOT
  NULL refuses raises `DatabaseError` with its code, step and full message,
  which names the table and the row and holds no value, and the table keeps
  the rows it had; an append of a column the table lacks raises
  `DATABASE_COLUMN_MISMATCH` and writes nothing;
- test_to_sql_a_failed_write_leaves_the_session_usable: the session answers the
  next write and read after a refused write;
- test_to_sql_relative_path_is_the_working_directory_of_the_call;
- importing komira and calling `to_sql` loads no database module (`sqlite3`,
  `psycopg`, `pymysql`, `sqlalchemy`, ...), in a new interpreter.

The test is of the `run/` family (python/tests/BUCK): `to_sql_test` runs on the
real libkomira on each supported minor, with the generated plan modules,
protobuf 7.36.2 and pyarrow.

    test_to_sql.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]` (`--runtime-dir`, which
the rule passes, is not read).
"""

import contextlib
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import types

import pyarrow as pa
import pyarrow.parquet as pq

import komira
from komira import _native

SPELLING = 'pass con="sqlite:///<path>"'
PG = "postgresql://u:secret@db.example.com/db"  # never connected to: each use is refused first

IDS = [1, 2, 3]
NAMES = ["ann", "bob", None]
PRICES = [2.5, None, 3.25]
SCHEMA = pa.schema([("id", pa.int64()), ("name", pa.string()), ("price", pa.float64())])
ROWS = [(1, "ann", 2.5), (2, "bob", None), (3, None, 3.25)]
# A text that is in a row the writer refuses and in no message.
MARKER = "marker-value-4e1f"

# The reason each refusal of the engine gives after `execute: <CODE>: write sqlite:<path> table=<t>`
# (`column=<c>` too, when it names one), as src/db_sqlite/src/db_sqlite/table_writer.mojo words it.
REASONS = {
    "DATABASE_TABLE_EXISTS": "the table already exists",
    "DATABASE_COLUMN_MISMATCH": "the table has no such column",
    "DATABASE_CONSTRAINT_VIOLATED": "row {row} violates a {kind} constraint",
}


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


def refused(call, message, cls=None):
    """`call` raises exactly the `message` of an `UnsupportedOperation` (or `cls`) with no code."""
    return failed(call, cls or komira.UnsupportedOperation, None, None, message)


def engine_message(code, path, table, column=None, **reason):
    where = f"write sqlite:{path} table={table}" + (f" column={column}" if column else "")
    return f"execute: {code}: {where}: {REASONS[code].format(**reason)}"


@contextlib.contextmanager
def workspace():
    """A session, the frame of `ROWS`, and an empty `db` directory, in a
    directory removed afterwards."""
    with tempfile.TemporaryDirectory() as work:
        work = os.path.realpath(work)
        source = os.path.join(work, "rows.parquet")
        pq.write_table(pa.Table.from_pydict({"id": IDS, "name": NAMES, "price": PRICES}, schema=SCHEMA), source)
        db = os.path.join(work, "db")
        os.mkdir(db)
        with komira.Session() as s:
            df = komira.read_parquet(source, session=s)
            yield s, types.SimpleNamespace(work=work, db=db, df=df, path=lambda n="shop.db": os.path.join(db, n))


def con(path):
    return "sqlite:///" + path


def run_sql(path, *statements):
    connection = sqlite3.connect(path)
    try:
        for statement in statements:
            connection.execute(statement)
        connection.commit()
    finally:
        connection.close()


def select(path, text):
    connection = sqlite3.connect(path)
    try:
        return connection.execute(text).fetchall()
    finally:
        connection.close()


def columns_of(path, table):
    return [row[1] for row in select(path, f'PRAGMA table_info("{table}")')]


def file_bytes(path):
    with open(path, "rb") as f:
        return f.read()


# ---- the modes ------------------------------------------------------------------


def test_to_sql_if_exists_modes():
    with workspace() as (s, w):
        df, path = w.df, w.path()
        c = con(path)

        # "fail" (the default) creates a missing table, and refuses an existing one.
        assert not os.path.exists(path)
        assert df.to_sql("t", c) == 3
        assert select(path, "SELECT id, name, price FROM t ORDER BY id") == ROWS
        assert columns_of(path, "t") == ["id", "name", "price"]
        before = file_bytes(path)
        failed(
            lambda: df.to_sql("t", c),
            komira.DatabaseError,
            "DATABASE_TABLE_EXISTS",
            "execute",
            engine_message("DATABASE_TABLE_EXISTS", path, "t"),
        )
        assert isinstance(raised(lambda: df.to_sql("t", c, if_exists="fail")), ValueError)
        assert file_bytes(path) == before, "a refused fail changed the file"
        assert select(path, "SELECT count(*) FROM t") == [(3,)]

        # "append" adds to the table, and creates a missing one in the same file.
        assert df[df["id"] > 1].to_sql("t", c, if_exists="append") == 2
        assert select(path, "SELECT id, name, price FROM t ORDER BY rowid") == ROWS + ROWS[1:]
        assert df.to_sql("fresh", c, if_exists="append") == 3
        assert select(path, "SELECT id, name, price FROM fresh ORDER BY id") == ROWS

        # "delete_rows" empties the table and keeps its columns, and creates a missing one.
        run_sql(path, "CREATE TABLE kept(id INTEGER PRIMARY KEY, name TEXT, price REAL, note TEXT DEFAULT 'n')")
        run_sql(path, "INSERT INTO kept(id, name, price) VALUES (9, 'old', 1.0)")
        assert df.to_sql("kept", c, if_exists="delete_rows") == 3
        assert select(path, "SELECT id, name, price, note FROM kept ORDER BY id") == [r + ("n",) for r in ROWS]
        assert columns_of(path, "kept") == ["id", "name", "price", "note"]
        assert df.to_sql("made", c, if_exists="delete_rows") == 3
        assert select(path, "SELECT id, name, price FROM made ORDER BY id") == ROWS

        # "replace" drops the table, so its old columns and rows are gone.
        run_sql(path, "CREATE TABLE old(other TEXT, id INTEGER)", "INSERT INTO old VALUES ('x', 9)")
        assert df[df["id"] < 3].to_sql("old", c, if_exists="replace") == 2
        assert columns_of(path, "old") == ["id", "name", "price"]
        assert select(path, "SELECT id, name, price FROM old ORDER BY id") == ROWS[:2]
        assert df.to_sql("never_there", c, if_exists="replace") == 3
        assert select(path, "SELECT id, name, price FROM never_there ORDER BY id") == ROWS

        # index, chunksize and method="multi" change nothing about the result.
        assert df.to_sql("opts", c, index=False, chunksize=2, method="multi") == 3
        assert select(path, "SELECT id, name, price FROM opts ORDER BY id") == ROWS

        # The session reads what it wrote, through komira's own reader.
        again = komira.read_sql_table("t", c, session=s)
        assert sorted(again.materialize().to_arrow().column("id").to_pylist()) == [1, 2, 2, 3, 3]


def test_to_sql_a_table_name_is_one_identifier_however_it_is_spelled():
    with workspace() as (_, w):
        path = w.path()
        for table in ('we"ird name', "o;DROP TABLE x", "Mixed Case", "select"):
            assert w.df.to_sql(table, con(path)) == 3, table
        assert sorted(r[0] for r in select(path, "SELECT name FROM sqlite_master WHERE type = 'table'")) == sorted(
            ['we"ird name', "o;DROP TABLE x", "Mixed Case", "select"]
        )


def test_to_sql_relative_path_is_the_working_directory_of_the_call():
    with workspace() as (_, w):
        here = os.getcwd()
        os.chdir(w.db)
        try:
            assert w.df.to_sql("t", "sqlite:///rel.db") == 3
        finally:
            os.chdir(here)
        assert os.listdir(w.db) == ["rel.db"]
        assert select(w.path("rel.db"), "SELECT id FROM t ORDER BY id") == [(1,), (2,), (3,)]


# ---- the refusals ---------------------------------------------------------------


def test_to_sql_refuses_by_name():
    class Connection:
        pass

    Connection.__module__ = "sqlite3"
    Connection.__qualname__ = "Connection"
    with workspace() as (s, w):
        df, path = w.df, w.path()
        c = con(path)
        cases = [
            (
                lambda: df.to_sql("t", c, schema="main"),
                komira.UnsupportedOperation,
                "to_sql(schema='main') is not supported: SQLite has no schemas: write the table without a schema",
            ),
            (
                lambda: df.to_sql("t", c, index_label="id"),
                komira.UnsupportedOperation,
                "to_sql(index_label='id') is not supported: komira writes no index column, so none has a label: "
                "leave it out",
            ),
            (
                lambda: df.to_sql("t", c, dtype={"id": "INTEGER"}),
                komira.UnsupportedOperation,
                "to_sql(dtype=...) is not supported: komira writes each column with the SQLite type of its own "
                "type: cast the column with astype instead",
            ),
            (
                lambda: df.to_sql("t", c, method=print),
                komira.UnsupportedOperation,
                "to_sql(method=<builtin_function_or_method>) is not supported: komira runs no Python on the rows it "
                'writes: use method=None or method="multi"',
            ),
            (
                lambda: df.to_sql("t", c, if_exists="upsert"),
                komira.UnsupportedOperation,
                "to_sql(if_exists='upsert') is not supported: use 'fail', 'replace', 'append' or 'delete_rows'",
            ),
            (
                lambda: df.to_sql("t", c, chunksize=0),
                komira.UnsupportedOperation,
                "to_sql(chunksize=0) is not supported: pass a positive int or None",
            ),
            (lambda: df.to_sql("t", c, chunksize="9"), TypeError,
             "to_sql chunksize must be a positive int or None, not str"),
            (lambda: df.to_sql("t", c, index="yes"), TypeError, "to_sql index must be a bool, not str"),
            (lambda: df.to_sql(7, c), TypeError, "to_sql name must be a str, not int"),
            (
                lambda: df.to_sql("t", PG, schema=""),
                komira.UnsupportedOperation,
                "to_sql(schema='') is not supported: name the schema, or leave it out for 'public'",
            ),
            (
                lambda: df.to_sql("t", PG, schema="a\x00b"),
                komira.UnsupportedOperation,
                "to_sql(schema='a\\x00b') is not supported: a schema name holds no NUL byte",
            ),
            (lambda: df.to_sql("t", PG, schema=3), TypeError, "to_sql schema must be a str, not int"),
            (
                lambda: df.to_sql("t", Connection()),
                komira.UnsupportedOperation,
                f"to_sql(con=<sqlite3.Connection>) writes through komira's own driver: {SPELLING}",
            ),
        ]
        for call, cls, message in cases:
            e = raised(call)
            assert type(e) is cls and str(e) == message, repr(e)
            assert (getattr(e, "code", None), getattr(e, "step", None)) == (None, None), repr(e)
        for string, reason in (
            ("mysql://u@db.example.com/db", f"is a mysql URL, which komira does not write yet: {SPELLING}"),
            ("sqlite:///x.db?mode=ro", "has the query parameter 'mode', which komira does not write on sqlite: remove it"),
        ):
            failed(
                lambda: df.to_sql("t", string),
                komira.UnsupportedOperation,
                "DATABASE_LOCATION_REFUSED",
                "bind",
                f"DATABASE_LOCATION_REFUSED: to_sql(con=...) {reason}",
            )
        assert os.listdir(w.db) == [], "a refused call created a file"
        assert not os.path.exists(path)
        assert df.to_sql("t", c) == 3, "the session did not write after the refusals"


# ---- failures of the write ------------------------------------------------------


def test_to_sql_constraint_violation_is_a_database_error():
    with workspace() as (s, w):
        path = w.path()
        c = con(path)
        marked = os.path.join(w.work, "marked.parquet")
        table = pa.Table.from_pydict({"id": [1, 2, 3], "name": ["ann", MARKER, None], "price": PRICES}, schema=SCHEMA)
        pq.write_table(table, marked)
        run_sql(
            path,
            "CREATE TABLE t(id INTEGER, name TEXT NOT NULL, price REAL)",
            "INSERT INTO t VALUES (7, 'keep', 1.0)",
        )
        before = file_bytes(path)
        e = failed(
            lambda: komira.read_parquet(marked, session=s).to_sql("t", c, if_exists="append"),
            komira.DatabaseError,
            "DATABASE_CONSTRAINT_VIOLATED",
            "execute",
            engine_message("DATABASE_CONSTRAINT_VIOLATED", path, "t", row=3, kind="NOT NULL"),
        )
        assert isinstance(e, komira.KomiraError) and isinstance(e, ValueError)
        assert MARKER not in str(e)
        assert select(path, "SELECT id, name, price FROM t") == [(7, "keep", 1.0)]
        assert file_bytes(path) == before, "a rolled-back write changed the file"

        # A column the table lacks is refused before a row is written.
        run_sql(path, "CREATE TABLE narrow(id INTEGER, name TEXT)")
        failed(
            lambda: w.df.to_sql("narrow", c, if_exists="append"),
            komira.DatabaseError,
            "DATABASE_COLUMN_MISMATCH",
            "execute",
            engine_message("DATABASE_COLUMN_MISMATCH", path, "narrow", column="price"),
        )
        assert select(path, "SELECT count(*) FROM narrow") == [(0,)]


def test_to_sql_a_failed_write_leaves_the_session_usable():
    with workspace() as (s, w):
        path = w.path()
        c = con(path)
        assert w.df.to_sql("t", c) == 3
        assert isinstance(raised(lambda: w.df.to_sql("t", c)), komira.DatabaseError)
        assert w.df.to_sql("u", c) == 3
        assert select(path, "SELECT count(*) FROM u") == [(3,)]
        assert sorted(komira.read_sql_table("u", c, session=s).materialize().to_arrow().column("id").to_pylist()) == IDS


# ---- no database library --------------------------------------------------------

_CHILD = (
    "import json, os, sys\n"
    "sys.path[:] = json.loads(sys.argv[1])\n"
    "lib_dir, source, db = sys.argv[2], sys.argv[3], sys.argv[4]\n"
    "import komira\n"
    "from komira import _native\n"
    "NAMES = ('sqlite3', '_sqlite3', 'psycopg', 'psycopg2', 'pymysql', 'MySQLdb', 'sqlalchemy')\n"
    "found = [n for n in NAMES if n in sys.modules]\n"
    "assert not found, 'importing komira loaded ' + ', '.join(found)\n"
    "_native.load(os.path.join(lib_dir, 'libkomira'))\n"
    "with komira.Session() as s:\n"
    "    rows = komira.read_parquet(source, session=s).to_sql('t', 'sqlite:///' + db)\n"
    "found = [n for n in NAMES if n in sys.modules]\n"
    "print(json.dumps([rows, found]))\n"
)


def test_importing_komira_and_calling_to_sql_loads_no_database_module():
    with workspace() as (_, w):
        source = os.path.join(w.work, "rows.parquet")
        argv = [sys.executable, "-I", "-S", "-c", _CHILD, json.dumps(sys.path), LIB_DIR[0], source, w.path()]
        proc = subprocess.run(argv, stdin=subprocess.DEVNULL, capture_output=True, text=True)
        assert proc.returncode == 0, "the child failed\n--- stdout ---\n{}--- stderr ---\n{}".format(proc.stdout, proc.stderr)
        rows, found = json.loads(proc.stdout.strip().splitlines()[-1])
        assert rows == 3, rows
        assert found == [], found
        assert select(w.path(), "SELECT id FROM t ORDER BY id") == [(1,), (2,), (3,)]


TESTS = [
    test_to_sql_if_exists_modes,
    test_to_sql_a_table_name_is_one_identifier_however_it_is_spelled,
    test_to_sql_relative_path_is_the_working_directory_of_the_call,
    test_to_sql_refuses_by_name,
    test_to_sql_constraint_violation_is_a_database_error,
    test_to_sql_a_failed_write_leaves_the_session_usable,
    test_importing_komira_and_calling_to_sql_loads_no_database_module,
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
    print("to_sql: {} cases over libkomira {}".format(len(TESTS), komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])
