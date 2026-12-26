"""`komira.pl.read_database` and `read_database_uri` on the real libkomira,
over SQLite files made here with the standard library's `sqlite3` in a
directory removed afterwards (komira/pl/_database.py,
docs/design/database_source.md, "The polars-shaped skin"). One test per
argument of polars' two signatures, plus:

- `partition_on`, with and without `partition_range`, returns exactly the
  rows of one read: NULLs in the column, values below and above the range,
  the 64-bit limits, more partitions than values, one partition, an empty
  result and a column of only NULLs; verbs and a limit run over it;
- a `partition_on` column that is not in the result, that does not read as
  an integer, or a query that cannot be read as a subquery is refused at the
  reader with the engine's message, code and step "bind";
- every argument komira refuses is refused by full message before the
  database is touched, and an argument of the wrong type is a `TypeError`;
- a frame is lazy: it reads the rows the database holds when it runs;
- importing komira.pl and calling the readers loads no database module, in a
  new interpreter.

The test is of the `run/` family (python/tests/BUCK): `read_database_test`
runs on the real libkomira on each supported minor, with the generated plan
modules, protobuf 7.36.2 and pyarrow.

    test_read_database.py --lib-dir <dir> --runtime-dir <dir>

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

import komira
import komira.pl as kpl
from komira import _native

INT64_MIN = -(2**63)
INT64_MAX = 2**63 - 1

# The rows of `events`: NULLs, values below and above (0, 9), the 64-bit
# limits, and a value twice.
EVENTS = [
    (7, "click"),
    (None, "view"),
    (-5, "click"),
    (3, None),
    (100, "view"),
    (0, "click"),
    (None, "buy"),
    (9, "view"),
    (5, "click"),
    (5, "buy"),
    (INT64_MAX, "view"),
    (INT64_MIN, "click"),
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


def refused(call, message):
    """`call` raises exactly the `UnsupportedOperation` `message`, which has no code."""
    return failed(call, komira.UnsupportedOperation, None, None, message)


def type_error(call, message):
    e = raised(call)
    assert type(e) is TypeError and str(e) == message, repr(e)


def value_error(call, message):
    e = raised(call)
    assert type(e) is ValueError and str(e) == message, repr(e)


def run_sql(path, *statements, rows=()):
    connection = sqlite3.connect(path)
    try:
        for statement in statements:
            connection.execute(statement)
        if rows:
            connection.executemany("INSERT INTO events VALUES (?, ?)", rows)
        connection.commit()
    finally:
        connection.close()


@contextlib.contextmanager
def work():
    """A session, a directory removed afterwards, and the path of `events.db` in it."""
    with tempfile.TemporaryDirectory() as d:
        d = os.path.realpath(d)
        path = os.path.join(d, "events.db")
        run_sql(path, "CREATE TABLE events(id INTEGER, kind TEXT)", rows=EVENTS)
        with komira.Session() as s:
            yield s, d, path


@contextlib.contextmanager
def missing():
    """A session and the connection string of a file that is not there, in a
    directory that must stay empty."""
    with tempfile.TemporaryDirectory() as d:
        d = os.path.realpath(d)
        with komira.Session() as s:
            yield s, "sqlite:///" + os.path.join(d, "never.db")
        assert os.listdir(d) == [], os.listdir(d)


def uri(path):
    return "sqlite:///" + path


def rows_of(lf):
    """The frame's rows, as (id, kind) tuples, NULLs first then by value."""
    table = lf.collect().to_arrow()
    rows = list(zip(table.column("id").to_pylist(), table.column("kind").to_pylist()))
    return sorted(rows, key=lambda r: (r[0] is not None, r[0] or 0, r[1] or ""))


def sorted_events(rows=EVENTS):
    return sorted(rows, key=lambda r: (r[0] is not None, r[0] or 0, r[1] or ""))


ALL = "SELECT id, kind FROM events"


# ---- read_database ---------------------------------------------------------------


def test_read_database_query_is_sent_as_written_and_answers_a_lazy_frame():
    with work() as (s, _, path):
        lf = kpl.read_database(
            "SELECT id, kind FROM events WHERE kind = 'click' -- SQLite's own SQL\n", uri(path), session=s
        )
        assert type(lf) is kpl.LazyFrame
        assert lf.columns == ["id", "kind"]
        assert {k: str(v) for k, v in lf.schema.items()} == {"id": "int64", "kind": "string"}
        assert rows_of(lf) == sorted_events([r for r in EVENTS if r[1] == "click"])
        type_error(lambda: kpl.read_database(5, uri(path), session=s), "query must be a str, not int")
        type_error(
            lambda: kpl.read_database(["SELECT 1"], uri(path), session=s), "query must be a str, not list"
        )


def test_read_database_frame_reads_the_rows_the_database_holds_when_it_runs():
    with work() as (s, _, path):
        lf = kpl.read_database("SELECT id, kind FROM events WHERE kind = 'new'", uri(path), session=s)
        run_sql(path, rows=[(42, "new")])
        assert rows_of(lf) == [(42, "new")]


def test_read_database_connection_takes_the_sqlite_strings_and_refuses_the_rest():
    spelling = 'pass connection="sqlite:///<path>"'
    with work() as (s, d, path):
        relative = os.path.relpath(path)
        for c in (uri(path), "sqlite:///" + relative, "sqlite://" + relative, "sqlite:////" + path.lstrip("/")):
            assert rows_of(kpl.read_database(ALL, c, session=s)) == sorted_events(), c
        connection = sqlite3.connect(path)
        try:
            refused(
                lambda: kpl.read_database(ALL, connection, session=s),
                f"read_database(connection=<sqlite3.Connection>) reads through komira's own driver: {spelling}",
            )
        finally:
            connection.close()
        pg_spelling = 'pass connection="postgresql://<user>:<password>@<host>[:<port>]/<database>"'
        failed(
            lambda: kpl.read_database(ALL, "postgresql://app@db.example.com:5432/crm?sslmode=require", session=s),
            komira.CredentialsError,
            "CREDENTIAL_UNBOUND",
            "bind",
            "CREDENTIAL_UNBOUND: read_database(connection=...) has no password, which komira reads from the URL "
            f"alone (no ~/.pgpass, no environment): {pg_spelling}",
        )
        e = failed(
            lambda: kpl.read_database_uri(ALL, "postgres://app:secret@db.example.com/crm?sslmode=disable", session=s),
            komira.UnsupportedOperation,
            "DATABASE_LOCATION_REFUSED",
            "bind",
            "DATABASE_LOCATION_REFUSED: read_database_uri(uri=...) has an sslmode other than verify-full or "
            "require, which komira does not read: write sslmode=verify-full (the default) or sslmode=require",
        )
        assert "secret" not in str(e), str(e)
        failed(
            lambda: kpl.read_database(ALL, "Driver={SQLite3};Database=events.db", session=s),
            komira.UnsupportedOperation,
            "DATABASE_LOCATION_REFUSED",
            "bind",
            f"DATABASE_LOCATION_REFUSED: read_database(connection=...) is not a URL: {spelling}",
        )
        assert os.listdir(d) == ["events.db"], os.listdir(d)


def test_read_database_iter_batches_is_refused_naming_the_reader_that_hands_out_batches():
    with missing() as (s, c):
        refused(
            lambda: kpl.read_database(ALL, c, iter_batches=True, session=s),
            "read_database(iter_batches=True) reads the result in batches, which komira does not do here: "
            "run the frame with .collect().to_reader(), which hands out batches",
        )


def test_read_database_batch_size_is_refused_naming_the_reader_that_hands_out_batches():
    with missing() as (s, c):
        refused(
            lambda: kpl.read_database(ALL, c, batch_size=1000, session=s),
            "read_database(batch_size=1000) reads the result in batches, which komira does not do here: "
            "run the frame with .collect().to_reader(), which hands out batches",
        )


def test_read_database_schema_overrides_casts_the_named_columns_after_the_read():
    with work() as (s, _, path):
        lf = kpl.read_database(
            "SELECT id, kind FROM events WHERE id BETWEEN 0 AND 9",
            uri(path),
            schema_overrides={"id": "float64"},
            session=s,
        )
        assert {k: str(v) for k, v in lf.schema.items()} == {"id": "double", "kind": "string"}
        table = lf.sort("id").collect().to_arrow()
        assert table.column("id").to_pylist() == [0.0, 3.0, 5.0, 5.0, 7.0, 9.0]
        assert lf.columns == ["id", "kind"]
        e = raised(lambda: kpl.read_database(ALL, uri(path), schema_overrides={"nope": "int64"}, session=s))
        assert type(e) is KeyError, repr(e)
        assert e.args == ("no column named 'nope' in this frame; the frame's columns are: id, kind",), e.args
        type_error(
            lambda: kpl.read_database(ALL, uri(path), schema_overrides=[("id", "int64")], session=s),
            "schema_overrides must be a dict of column names to dtypes, not list",
        )
        # An empty dict casts nothing.
        assert rows_of(kpl.read_database(ALL, uri(path), schema_overrides={}, session=s)) == sorted_events()


def test_read_database_infer_schema_length_other_than_100_is_refused():
    with missing() as (s, c):
        for value in (10, None):
            refused(
                lambda: kpl.read_database(ALL, c, infer_schema_length=value, session=s),
                f"read_database(infer_schema_length={value!r}) is not read: komira takes each column's type "
                "from the database and infers none; leave infer_schema_length out",
            )


def test_read_database_execute_options_are_refused():
    with missing() as (s, c):
        refused(
            lambda: kpl.read_database(ALL, c, execute_options={"parameters": [1]}, session=s),
            "read_database(execute_options={'parameters': [1]}) is not read: komira sends the query to the "
            "database as written; write the values into the query text",
        )


def test_read_database_session_is_the_session_the_frame_runs_on():
    with work() as (s, _, path):
        lf = kpl.read_database(ALL, uri(path), session=s)
        assert lf._session is s
        type_error(
            lambda: kpl.read_database(ALL, uri(path), session="s"), "session must be a komira.Session, not str"
        )


def test_read_database_defaults_given_by_name_are_served():
    with work() as (s, _, path):
        lf = kpl.read_database(
            ALL,
            uri(path),
            iter_batches=False,
            batch_size=None,
            schema_overrides=None,
            infer_schema_length=100,
            execute_options=None,
            session=s,
        )
        assert rows_of(lf) == sorted_events()


# ---- read_database_uri -----------------------------------------------------------


def test_read_database_uri_query_is_sent_as_written_and_a_list_of_queries_is_refused():
    with work() as (s, _, path):
        lf = kpl.read_database_uri("SELECT id, kind FROM events WHERE id > 8 AND id < 101", uri(path), session=s)
        assert type(lf) is kpl.LazyFrame
        assert rows_of(lf) == [(9, "view"), (100, "view")]
        refused(
            lambda: kpl.read_database_uri([ALL, ALL], uri(path), session=s),
            "read_database_uri(query=<list>) is refused: komira reads one query, and partition_on splits it; "
            "read each query with its own call and stack the frames with komira.pl.concat",
        )
        type_error(lambda: kpl.read_database_uri(None, uri(path), session=s), "query must be a str, not NoneType")


def test_read_database_uri_uri_takes_the_sqlite_strings_and_refuses_the_rest():
    spelling = 'pass uri="sqlite:///<path>"'
    with work() as (s, _, path):
        relative = os.path.relpath(path)
        for c in (uri(path), "sqlite://" + relative):
            assert rows_of(kpl.read_database_uri(ALL, c, session=s)) == sorted_events(), c
        connection = sqlite3.connect(path)
        try:
            refused(
                lambda: kpl.read_database_uri(ALL, connection, session=s),
                f"read_database_uri(uri=<sqlite3.Connection>) reads through komira's own driver: {spelling}",
            )
        finally:
            connection.close()
        failed(
            lambda: kpl.read_database_uri(ALL, "mysql://app:secret@db.example.com/crm", session=s),
            komira.UnsupportedOperation,
            "DATABASE_LOCATION_REFUSED",
            "bind",
            "DATABASE_LOCATION_REFUSED: read_database_uri(uri=...) is a mysql URL, which komira does not read "
            f"yet: {spelling}",
        )
        failed(
            lambda: kpl.read_database_uri(ALL, uri(path) + "?mode=ro", session=s),
            komira.UnsupportedOperation,
            "DATABASE_LOCATION_REFUSED",
            "bind",
            "DATABASE_LOCATION_REFUSED: read_database_uri(uri=...) has the query parameter 'mode', which "
            "komira does not read on sqlite: remove it",
        )


def test_partition_on_returns_the_rows_of_one_read_including_nulls_and_values_outside_partition_range():
    with work() as (s, _, path):
        one_read = rows_of(kpl.read_database_uri(ALL, uri(path), session=s))
        assert one_read == sorted_events()
        cases = [
            {"partition_num": 3, "partition_range": (0, 9)},
            {"partition_num": 4},
            {"partition_num": 1},
            {"partition_num": 50, "partition_range": [0, 2]},
            {"partition_num": 2, "partition_range": (1000, 2000)},
            {"partition_num": 3, "partition_range": (INT64_MIN, INT64_MAX)},
        ]
        for kw in cases:
            lf = kpl.read_database_uri(ALL, uri(path), partition_on="id", session=s, **kw)
            assert rows_of(lf) == one_read, kw
        # An empty result, and a column whose only values are NULL.
        empty = kpl.read_database_uri(ALL + " WHERE id = 1", uri(path), partition_on="id", partition_num=3, session=s)
        assert rows_of(empty) == []
        nulls = kpl.read_database_uri(
            ALL + " WHERE id IS NULL", uri(path), partition_on="id", partition_num=3, session=s
        )
        assert rows_of(nulls) == [(None, "buy"), (None, "view")]


def test_verbs_and_a_limit_run_over_a_partitioned_read():
    with work() as (s, _, path):
        lf = kpl.read_database_uri(
            ALL, uri(path), partition_on="id", partition_num=3, partition_range=(0, 9), session=s
        )
        clicks = lf.filter(kpl.col("kind") == "click").select("id").sort("id").collect().to_arrow()
        assert clicks.column("id").to_pylist() == [INT64_MIN, -5, 0, 5, 7]
        assert lf.head(4).collect().to_arrow().num_rows == 4
        assert lf.sort("id", nulls_last=True).head(2).collect().to_arrow().column("id").to_pylist() == [INT64_MIN, -5]


def test_a_partition_column_komira_cannot_split_on_is_refused_at_the_reader():
    with work() as (s, _, path):
        where = f"bind: DATABASE_PARTITION_UNSUPPORTED: read sqlite:{path}"
        for query, column, reason in (
            (
                ALL,
                "kind",
                "column=kind: partition_on needs a column whose declared type reads as BIGINT, and its declared "
                "type is 'TEXT'",
            ),
            (
                "SELECT id + 1 AS next, kind FROM events",
                "next",
                "column=next: partition_on needs a column whose declared type reads as BIGINT, and its declared "
                "type is ''",
            ),
            (ALL, "ID", "column=ID: partition_on names no column of the query's result"),
            (
                ALL + ";",
                "id",
                "column=id: partition_on reads the query as SELECT * FROM (<query>) AS p, and SQLite cannot "
                "prepare it so: write the query as one SELECT with no ';' at its end",
            ),
        ):
            failed(
                lambda: kpl.read_database_uri(query, uri(path), partition_on=column, partition_num=2, session=s),
                komira.UnsupportedOperation,
                "DATABASE_PARTITION_UNSUPPORTED",
                "bind",
                f"{where} {reason}",
            )
        # The same query without partition_on reads; with a semicolon too.
        assert rows_of(kpl.read_database_uri(ALL + ";", uri(path), session=s)) == sorted_events()


def test_partition_arguments_out_of_their_domain_are_refused_before_the_database_is_touched():
    with missing() as (s, c):
        read = lambda **kw: kpl.read_database_uri(ALL, c, session=s, **kw)  # noqa: E731
        value_error(
            lambda: read(partition_num=4),
            "read_database_uri(partition_num=4) is read only with partition_on: name the integer column to "
            "split the read on",
        )
        value_error(
            lambda: read(partition_range=(0, 9)),
            "read_database_uri(partition_range=(0, 9)) is read only with partition_on: name the integer column "
            "to split the read on",
        )
        value_error(
            lambda: read(partition_on="id"),
            "read_database_uri(partition_on='id') needs partition_num, the number of ranges to read",
        )
        value_error(lambda: read(partition_on="", partition_num=2), "read_database_uri(partition_on='') names no column")
        for num in (0, -1, INT64_MAX + 1):
            value_error(
                lambda: read(partition_on="id", partition_num=num),
                f"read_database_uri(partition_num={num}) must be from 1 to {INT64_MAX}",
            )
        value_error(
            lambda: read(partition_on="id", partition_num=2, partition_range=(9, 0)),
            "read_database_uri(partition_range=(9, 0)) has its first value above its second",
        )
        value_error(
            lambda: read(partition_on="id", partition_num=2, partition_range=(0, INT64_MAX + 1)),
            f"read_database_uri(partition_range=(0, {INT64_MAX + 1})) holds a value outside the range of a "
            "64-bit integer",
        )
        value_error(
            lambda: read(partition_on="id", partition_num=2, partition_range=(0, 1, 2)),
            "read_database_uri(partition_range=(0, 1, 2)) must hold two ints, the lowest and highest values "
            "of the range",
        )
        type_error(lambda: read(partition_on=1, partition_num=2), "partition_on must be a str, not int")
        type_error(lambda: read(partition_on="id", partition_num=True), "partition_num must be an int, not bool")
        type_error(lambda: read(partition_on="id", partition_num=2.0), "partition_num must be an int, not float")
        type_error(
            lambda: read(partition_on="id", partition_num=2, partition_range="0,9"),
            "partition_range must be a tuple of two ints, not str",
        )
        type_error(
            lambda: read(partition_on="id", partition_num=2, partition_range=(0, 9.5)),
            "a value of partition_range must be an int, not float",
        )


def test_read_database_uri_protocol_is_refused():
    with missing() as (s, c):
        refused(
            lambda: kpl.read_database_uri(ALL, c, protocol="binary", session=s),
            "read_database_uri(protocol='binary') is not read: komira reads through its own driver, which "
            "speaks each database's own protocol; leave protocol out",
        )


def test_read_database_uri_engine_is_refused():
    with missing() as (s, c):
        for engine in ("connectorx", "adbc"):
            refused(
                lambda: kpl.read_database_uri(ALL, c, engine=engine, session=s),
                f"read_database_uri(engine={engine!r}) is not read: komira reads through its own driver, not "
                "connectorx or ADBC; leave engine out",
            )


def test_read_database_uri_execute_options_are_refused():
    with missing() as (s, c):
        refused(
            lambda: kpl.read_database_uri(ALL, c, execute_options={"parameters": [1]}, session=s),
            "read_database_uri(execute_options={'parameters': [1]}) is not read: komira sends the query to the "
            "database as written; write the values into the query text",
        )


def test_read_database_uri_pre_execution_query_is_refused():
    with missing() as (s, c):
        refused(
            lambda: kpl.read_database_uri(ALL, c, pre_execution_query="PRAGMA cache_size = 1", session=s),
            "read_database_uri(pre_execution_query='PRAGMA cache_size = 1') is not read: komira runs the one "
            "query in a read-only transaction and nothing before it; leave pre_execution_query out",
        )


def test_read_database_uri_schema_overrides_casts_the_named_columns_after_the_read():
    with work() as (s, _, path):
        lf = kpl.read_database_uri(
            "SELECT id, kind FROM events WHERE id BETWEEN 0 AND 9",
            uri(path),
            partition_on="id",
            partition_num=2,
            schema_overrides={"id": "int32"},
            session=s,
        )
        assert {k: str(v) for k, v in lf.schema.items()} == {"id": "int32", "kind": "string"}
        assert sorted(lf.collect().to_arrow().column("id").to_pylist()) == [0, 3, 5, 5, 7, 9]


def test_read_database_uri_session_is_the_session_the_frame_runs_on():
    with work() as (s, _, path):
        assert kpl.read_database_uri(ALL, uri(path), session=s)._session is s
        type_error(
            lambda: kpl.read_database_uri(ALL, uri(path), session=1), "session must be a komira.Session, not int"
        )


def test_read_database_uri_defaults_given_by_name_are_served():
    with work() as (s, _, path):
        lf = kpl.read_database_uri(
            ALL,
            uri(path),
            partition_on=None,
            partition_range=None,
            partition_num=None,
            protocol=None,
            engine=None,
            schema_overrides=None,
            execute_options=None,
            pre_execution_query=None,
            session=s,
        )
        assert rows_of(lf) == sorted_events()


# ---- no database library --------------------------------------------------------

_CHILD = (
    "import json, os, sys\n"
    "sys.path[:] = json.loads(sys.argv[1])\n"
    "lib_dir, path = sys.argv[2], sys.argv[3]\n"
    "import komira\n"
    "import komira.pl as kpl\n"
    "from komira import _native\n"
    "NAMES = ('sqlite3', '_sqlite3', 'psycopg', 'psycopg2', 'pymysql', 'MySQLdb', 'sqlalchemy', 'connectorx',"
    " 'adbc_driver_manager', 'polars')\n"
    "found = [n for n in NAMES if n in sys.modules]\n"
    "assert not found, 'importing komira.pl loaded ' + ', '.join(found)\n"
    "_native.load(os.path.join(lib_dir, 'libkomira'))\n"
    "with komira.Session() as s:\n"
    "    one = kpl.read_database('SELECT id FROM events', 'sqlite:///' + path, session=s)\n"
    "    split = kpl.read_database_uri('SELECT id FROM events', 'sqlite:///' + path, partition_on='id',"
    " partition_num=2, session=s)\n"
    "    rows = [one.collect().to_arrow().num_rows, split.collect().to_arrow().num_rows]\n"
    "found = [n for n in NAMES if n in sys.modules]\n"
    "print(json.dumps([rows, found]))\n"
)


def test_importing_komira_pl_and_calling_the_readers_loads_no_database_module():
    with tempfile.TemporaryDirectory() as d:
        path = os.path.join(os.path.realpath(d), "events.db")
        run_sql(path, "CREATE TABLE events(id INTEGER, kind TEXT)", rows=EVENTS)
        argv = [sys.executable, "-I", "-S", "-c", _CHILD, json.dumps(sys.path), LIB_DIR[0], path]
        proc = subprocess.run(argv, stdin=subprocess.DEVNULL, capture_output=True, text=True)
        assert proc.returncode == 0, "the child failed\n--- stdout ---\n{}--- stderr ---\n{}".format(proc.stdout, proc.stderr)
        rows, found = json.loads(proc.stdout.strip().splitlines()[-1])
        assert rows == [len(EVENTS), len(EVENTS)], rows
        assert found == [], found


TESTS = [
    test_read_database_query_is_sent_as_written_and_answers_a_lazy_frame,
    test_read_database_frame_reads_the_rows_the_database_holds_when_it_runs,
    test_read_database_connection_takes_the_sqlite_strings_and_refuses_the_rest,
    test_read_database_iter_batches_is_refused_naming_the_reader_that_hands_out_batches,
    test_read_database_batch_size_is_refused_naming_the_reader_that_hands_out_batches,
    test_read_database_schema_overrides_casts_the_named_columns_after_the_read,
    test_read_database_infer_schema_length_other_than_100_is_refused,
    test_read_database_execute_options_are_refused,
    test_read_database_session_is_the_session_the_frame_runs_on,
    test_read_database_defaults_given_by_name_are_served,
    test_read_database_uri_query_is_sent_as_written_and_a_list_of_queries_is_refused,
    test_read_database_uri_uri_takes_the_sqlite_strings_and_refuses_the_rest,
    test_partition_on_returns_the_rows_of_one_read_including_nulls_and_values_outside_partition_range,
    test_verbs_and_a_limit_run_over_a_partitioned_read,
    test_a_partition_column_komira_cannot_split_on_is_refused_at_the_reader,
    test_partition_arguments_out_of_their_domain_are_refused_before_the_database_is_touched,
    test_read_database_uri_protocol_is_refused,
    test_read_database_uri_engine_is_refused,
    test_read_database_uri_execute_options_are_refused,
    test_read_database_uri_pre_execution_query_is_refused,
    test_read_database_uri_schema_overrides_casts_the_named_columns_after_the_read,
    test_read_database_uri_session_is_the_session_the_frame_runs_on,
    test_read_database_uri_defaults_given_by_name_are_served,
    test_importing_komira_pl_and_calling_the_readers_loads_no_database_module,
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
    print("read_database: {} cases over libkomira {}".format(len(TESTS), komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])
