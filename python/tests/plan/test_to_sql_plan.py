"""`DataFrame.to_sql` (komira/_db.py) with no libkomira: a frame over a Parquet
scan whose schema is made here, on a session stand-in that records the plan
bytes it is given. Checked:

- the plan holds typed fields only: the bytes the call sends are the bytes of
  an envelope built from typed protobuf fields alone (format version 7, the
  plan, and a write target whose database case holds the kind, the absolute
  path, the table and the mode, with format and codec unset); the spellings of
  one file, `sqlite:///<relative>`, `sqlite:////<absolute>`, `sqlite://<path>`
  and the percent-escaped ones, give identical bytes, and no byte holds a
  `sqlite:` prefix or an escape;
- each `if_exists` is its write mode, and the call returns what the session
  answers;
- `index`, `chunksize` and `method="multi"` are accepted and change no byte;
- every refusal that comes before the library is called, by class and full
  message, and that the session is not asked: `name`, `if_exists`, `schema`,
  `index`, `index_label`, `chunksize`, `dtype`, `method`, a connection object,
  and each connection string `parse_sqlite_connection` refuses, in the words of
  a write;
- a `postgres://`, `postgresql://` or `postgresql+<driver>://` string writes a
  Postgres table: the plan is built from typed fields (kind Postgres, host,
  port, database, TLS mode, schema, table, mode and `access.credential`), two
  strings that differ only in the password give the same bytes, no byte holds
  the password or the user, the login is sealed on the session before the
  write, and each refusal (schema, string) is made before anything is sealed
  or sent;
- the readers' messages are the words they were: the parser says write only
  when it is asked to.

    test_to_sql_plan.py
"""

import contextlib
import os
import sys
import tempfile

from komira import _db, _ops
from komira._errors import UnsupportedOperation
from komira._frame import DataFrame
from komira._plan import encode_plan, parquet_source
from komira._plan._wire import arrow_id, field, pb

# Never opened: the scan only names the file, and the schema is given here.
PATH = "/data/orders.parquet"
FIELDS = (("id", "int64"), ("name", "string"))
SPELLING = 'pass con="sqlite:///<path>"'
MODES = (
    ("fail", pb.DATABASE_WRITE_MODE_CREATE),
    ("replace", pb.DATABASE_WRITE_MODE_REPLACE),
    ("append", pb.DATABASE_WRITE_MODE_APPEND_OR_CREATE),
    ("delete_rows", pb.DATABASE_WRITE_MODE_DELETE_ROWS_OR_CREATE),
)


class Stub:
    """A session that records the plans of the writes it is given and answers
    `count` rows written."""

    def __init__(self, count=7):
        self.writes = []
        self.sealed = []
        self.count = count

    def _seal_credential(self, credential):
        self.sealed.append(credential)

    def _plan_write(self, plan):
        self.writes.append(plan)
        return self.count


def frame(stub):
    schema = pb.WireSchema(fields=[field(n, arrow_id(t), True) for n, t in FIELDS])
    sources = {PATH: parquet_source(PATH, schema.SerializeToString())}
    scan = _ops.scan(PATH, "parquet", tuple(_ops.Field(n, t) for n, t in FIELDS))
    return DataFrame._new(stub, scan, sources), scan, sources


def typed_envelope(scan, sources, path, table, mode):
    """The envelope of a write to a table, written out from typed fields alone."""
    plan = encode_plan(scan, sources).plan
    return pb.WirePlanEnvelope(
        format_version=7,
        plan=plan,
        write_target=pb.WireWriteTarget(
            database=pb.WireDatabaseTable(kind=pb.DATABASE_KIND_SQLITE, path=path, table=table, mode=mode)
        ),
    )


@contextlib.contextmanager
def working_directory():
    here = os.getcwd()
    with tempfile.TemporaryDirectory() as d:
        d = os.path.realpath(d)
        os.chdir(d)
        try:
            yield d
        finally:
            os.chdir(here)


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def refuses(call, cls, message, stub, code=None, step=None):
    e = raised(call)
    assert type(e) is cls, repr(e)
    assert str(e) == message, str(e)
    assert (getattr(e, "code", None), getattr(e, "step", None)) == (code, step), (e.code, e.step)
    assert stub.writes == [], "the session was asked to write"
    assert stub.sealed == [], "the session was asked to seal a login"


def location(reason, code="DATABASE_LOCATION_REFUSED"):
    return f"{code}: to_sql(con=...) {reason}"


# --- the plan holds typed fields only -------------------------------------------------


def test_to_sql_plan_has_only_typed_fields():
    spellings = [
        "sqlite:////data/shop.db",
        "SQLITE:////data/shop.db",
        "sqlite:///%2Fdata%2Fshop.db",
        "sqlite:///%2fdata/%73hop.db",
        "sqlite:////data/../data/shop.db",
    ]
    stub = Stub()
    df, scan, sources = frame(stub)
    golden = typed_envelope(scan, sources, "/data/shop.db", "orders", pb.DATABASE_WRITE_MODE_CREATE)
    for con in spellings:
        assert df.to_sql("orders", con) == 7, con
    assert len(stub.writes) == len(spellings)
    assert set(stub.writes) == {golden.SerializeToString()}, "the spellings of one file gave different bytes"
    sent = pb.WirePlanEnvelope.FromString(stub.writes[0])
    assert sent == golden
    assert sent.format_version == 7
    assert [d.name for d, _ in sent.ListFields()] == ["format_version", "plan", "write_target"]
    assert [d.name for d, _ in sent.write_target.ListFields()] == ["database"]
    assert sent.write_target.format == 0 and sent.write_target.codec == 0
    assert [d.name for d, _ in sent.write_target.database.ListFields()] == ["kind", "path", "table", "mode"]
    for text in (b"sqlite:", b"SQLITE", b"%2", b"%7", b"..", b"://"):
        assert text not in stub.writes[0], text


def typed_postgres_envelope(scan, sources, *, host, port, database, tls, schema, table, mode, credential):
    """The envelope of a write to a Postgres table, from typed fields alone."""
    plan = encode_plan(scan, sources).plan
    envelope = pb.WirePlanEnvelope(
        format_version=7,
        plan=plan,
        write_target=pb.WireWriteTarget(
            database=pb.WireDatabaseTable(
                kind=pb.DATABASE_KIND_POSTGRES,
                host=host,
                port=port,
                database=database,
                tls=tls,
                schema=schema,
                table=table,
                mode=mode,
            )
        ),
    )
    envelope.write_target.database.access.credential = credential
    return envelope


def test_to_sql_postgres_plan_has_only_typed_fields():
    stub = Stub()
    df, scan, sources = frame(stub)
    conn = _db.parse_postgres_connection("postgresql://app:pw-one-zq9@db.example.com:6543/crm", "to_sql")
    golden = typed_postgres_envelope(
        scan,
        sources,
        host="db.example.com",
        port=6543,
        database="crm",
        tls=pb.DATABASE_TLS_MODE_VERIFY_FULL,
        schema="public",
        table="orders",
        mode=pb.DATABASE_WRITE_MODE_CREATE,
        credential=conn.credential_name(),
    )
    spellings = [
        "postgresql://app:pw-one-zq9@db.example.com:6543/crm",
        "postgres://app:pw-one-zq9@db.example.com:6543/crm",
        "postgresql+psycopg2://app:pw-one-zq9@db.example.com:6543/crm?sslmode=verify-full",
        "postgresql://app:another-zq9@db.example.com:6543/crm",
    ]
    for con in spellings:
        assert df.to_sql("orders", con) == 7, con
    assert set(stub.writes) == {golden.SerializeToString()}, "strings of one database gave different bytes"
    sent = pb.WirePlanEnvelope.FromString(stub.writes[0])
    assert sent == golden
    assert [d.name for d, _ in sent.write_target.ListFields()] == ["database"]
    assert [d.name for d, _ in sent.write_target.database.ListFields()] == [
        "kind",
        "host",
        "port",
        "database",
        "tls",
        "schema",
        "table",
        "mode",
        "access",
    ]
    for text in (b"pw-one-zq9", b"another-zq9", b"app:", b"postgres", b"sslmode", b"://"):
        assert text not in stub.writes[0], text
    assert len(stub.sealed) == len(spellings), "each write seals its login first"


def test_to_sql_postgres_schema_tls_and_mode_are_the_plans():
    stub = Stub()
    df, scan, sources = frame(stub)
    df.to_sql(
        "Orders",
        "postgresql://app:pw@db.example.com/crm?sslmode=require",
        schema="sales",
        if_exists="delete_rows",
    )
    table = pb.WirePlanEnvelope.FromString(stub.writes[0]).write_target.database
    assert (table.host, table.port, table.database, table.schema, table.table) == (
        "db.example.com",
        5432,
        "crm",
        "sales",
        "Orders",
    )
    assert table.tls == pb.DATABASE_TLS_MODE_REQUIRE
    assert table.mode == pb.DATABASE_WRITE_MODE_DELETE_ROWS_OR_CREATE
    assert table.access.credential.startswith("uri.")


def test_to_sql_postgres_seals_the_login_before_the_write():
    stub = Stub()
    order = []
    stub._seal_credential = lambda credential: order.append("seal")
    stub._plan_write = lambda plan: order.append("write") or 4
    df, _, _ = frame(stub)
    assert df.to_sql("t", "postgresql://app:pw@db.example.com/crm") == 4
    assert order == ["seal", "write"]


def test_to_sql_postgres_refuses_a_schema_before_sealing_anything():
    stub = Stub()
    df, _, _ = frame(stub)
    con = "postgresql://app:pw-zq9@db.example.com/crm"
    refuses(
        lambda: df.to_sql("t", con, schema=""),
        UnsupportedOperation,
        "to_sql(schema='') is not supported: name the schema, or leave it out for 'public'",
        stub,
    )
    refuses(
        lambda: df.to_sql("t", con, schema="a\x00b"),
        UnsupportedOperation,
        "to_sql(schema='a\\x00b') is not supported: a schema name holds no NUL byte",
        stub,
    )
    refuses(lambda: df.to_sql("t", con, schema=7), TypeError, "to_sql schema must be a str, not int", stub)
    refuses(lambda: df.to_sql("t", con, schema="a\ud800"), ValueError, "to_sql schema is not valid UTF-8", stub)


def test_to_sql_postgres_refuses_a_string_komira_does_not_read_with_no_password_in_the_message():
    stub = Stub()
    df, _, _ = frame(stub)
    cases = [
        (
            "postgresql://app@db.example.com/crm",
            _db.CredentialsError,
            "CREDENTIAL_UNBOUND: to_sql(con=...) has no password, which komira reads from the URL alone "
            '(no ~/.pgpass, no environment): pass con="postgresql://<user>:<password>@<host>[:<port>]/<database>"',
        ),
        (
            "postgresql://app:pw-zq9@db.example.com/crm?sslmode=disable",
            UnsupportedOperation,
            "DATABASE_LOCATION_REFUSED: to_sql(con=...) has an sslmode other than verify-full or require, "
            "which komira does not read: write sslmode=verify-full (the default) or sslmode=require",
        ),
    ]
    for con, cls, message in cases:
        e = raised(lambda: df.to_sql("t", con))
        assert type(e) is cls, repr(e)
        assert str(e) == message, str(e)
        assert "pw-zq9" not in str(e)
    assert stub.writes == [] and stub.sealed == []


def test_to_sql_relative_spellings_of_one_file_give_identical_bytes():
    with working_directory() as d:
        stub = Stub()
        df, scan, sources = frame(stub)
        for con in ("sqlite:///shop.db", "sqlite://shop.db", "sqlite:///%73hop.db", "sqlite:///./shop.db"):
            df.to_sql("t", con)
        want = typed_envelope(scan, sources, os.path.join(d, "shop.db"), "t", pb.DATABASE_WRITE_MODE_CREATE)
        assert set(stub.writes) == {want.SerializeToString()}
        assert pb.WirePlanEnvelope.FromString(stub.writes[0]).write_target.database.path == os.path.join(d, "shop.db")


def test_to_sql_if_exists_is_the_write_mode_of_the_plan():
    for if_exists, mode in MODES:
        stub = Stub(count=3)
        df, scan, sources = frame(stub)
        assert df.to_sql("orders", "sqlite:////data/shop.db", if_exists=if_exists) == 3, if_exists
        want = typed_envelope(scan, sources, "/data/shop.db", "orders", mode)
        assert stub.writes == [want.SerializeToString()], if_exists


def test_to_sql_keeps_the_table_name_as_written():
    stub = Stub()
    df, scan, sources = frame(stub)
    for table in ("Orders", 'we"ird name', "o;DROP TABLE x", "ünï"):
        df.to_sql(table, "sqlite:////data/shop.db")
    tables = [pb.WirePlanEnvelope.FromString(w).write_target.database.table for w in stub.writes]
    assert tables == ["Orders", 'we"ird name', "o;DROP TABLE x", "ünï"]


def test_to_sql_index_chunksize_and_multi_method_change_no_byte():
    stub = Stub()
    df, _, _ = frame(stub)
    df.to_sql("t", "sqlite:////data/shop.db")
    df.to_sql("t", "sqlite:////data/shop.db", index=False, chunksize=500, method="multi")
    df.to_sql("t", "sqlite:////data/shop.db", index=True, method=None)
    assert len(set(stub.writes)) == 1


def test_to_sql_is_the_frames_own_verb_and_a_write_root_over_the_frames_plan():
    stub = Stub()
    df, scan, sources = frame(stub)
    filtered = df[df["id"] > 1]
    filtered.to_sql("t", "sqlite:////data/shop.db")
    sent = pb.WirePlanEnvelope.FromString(stub.writes[0])
    assert sent.plan == encode_plan(filtered._plan, filtered._sources).plan
    assert sent.plan != encode_plan(scan, sources).plan


# --- the refusals before the library -------------------------------------------------


def test_to_sql_refuses_each_argument_by_name_before_the_session():
    stub = Stub()
    df, _, _ = frame(stub)
    con = "sqlite:////data/shop.db"
    cases = [
        (
            lambda: df.to_sql("t", con, schema="main"),
            UnsupportedOperation,
            "to_sql(schema='main') is not supported: SQLite has no schemas: write the table without a schema",
        ),
        (
            lambda: df.to_sql("t", con, index_label="id"),
            UnsupportedOperation,
            "to_sql(index_label='id') is not supported: komira writes no index column, so none has a label: "
            "leave it out",
        ),
        (
            lambda: df.to_sql("t", con, dtype={"id": "INTEGER"}),
            UnsupportedOperation,
            "to_sql(dtype=...) is not supported: komira writes each column with the SQLite type of its own "
            "type: cast the column with astype instead",
        ),
        (
            lambda: df.to_sql("t", con, method=lambda *args: None),
            UnsupportedOperation,
            "to_sql(method=<function>) is not supported: komira runs no Python on the rows it writes: "
            'use method=None or method="multi"',
        ),
        (
            lambda: df.to_sql("t", con, method="single"),
            UnsupportedOperation,
            "to_sql(method='single') is not supported: use method=None or method=\"multi\"",
        ),
        (
            lambda: df.to_sql("t", con, if_exists="upsert"),
            UnsupportedOperation,
            "to_sql(if_exists='upsert') is not supported: use 'fail', 'replace', 'append' or 'delete_rows'",
        ),
        (
            lambda: df.to_sql("t", con, if_exists=None),
            TypeError,
            "to_sql if_exists must be a str, not NoneType",
        ),
        (lambda: df.to_sql("", con), UnsupportedOperation, "to_sql(name='') is not supported: name the table"),
        (
            lambda: df.to_sql("a\x00b", con),
            UnsupportedOperation,
            "to_sql(name='a\\x00b') is not supported: a table name holds no NUL byte",
        ),
        (lambda: df.to_sql(3, con), TypeError, "to_sql name must be a str, not int"),
        (lambda: df.to_sql("a\ud800", con), ValueError, "to_sql name is not valid UTF-8"),
        (lambda: df.to_sql("t", con, index=1), TypeError, "to_sql index must be a bool, not int"),
        (
            lambda: df.to_sql("t", con, chunksize=0),
            UnsupportedOperation,
            "to_sql(chunksize=0) is not supported: pass a positive int or None",
        ),
        (
            lambda: df.to_sql("t", con, chunksize=-5),
            UnsupportedOperation,
            "to_sql(chunksize=-5) is not supported: pass a positive int or None",
        ),
        (
            lambda: df.to_sql("t", con, chunksize=1.5),
            TypeError,
            "to_sql chunksize must be a positive int or None, not float",
        ),
        (
            lambda: df.to_sql("t", con, chunksize=True),
            TypeError,
            "to_sql chunksize must be a positive int or None, not bool",
        ),
    ]
    for call, cls, message in cases:
        refuses(call, cls, message, stub)


def test_to_sql_refuses_a_connection_object_in_the_words_of_a_write():
    class Connection:
        pass

    Connection.__module__ = "sqlite3"
    Connection.__qualname__ = "Connection"
    stub = Stub()
    df, _, _ = frame(stub)
    refuses(
        lambda: df.to_sql("t", Connection()),
        UnsupportedOperation,
        f"to_sql(con=<sqlite3.Connection>) writes through komira's own driver: {SPELLING}",
        stub,
    )
    refuses(
        lambda: df.to_sql("t", None),
        UnsupportedOperation,
        f"to_sql(con=<NoneType>) writes through komira's own driver: {SPELLING}",
        stub,
    )


def test_to_sql_refuses_each_connection_string_in_the_words_of_a_write():
    stub = Stub()
    df, _, _ = frame(stub)
    cases = [
        ("mysql://u@db.example.com/db", f"is a mysql URL, which komira does not write yet: {SPELLING}", None),
        ("oracle://db.example.com/db", f"is a oracle URL, which komira does not write: {SPELLING}", None),
        (
            "sqlite+pysqlite:///x.db",
            f"names a driver after sqlite: komira writes through its own driver, so {SPELLING}",
            None,
        ),
        ("shop.db", f"is not a URL: {SPELLING}", None),
        ("sqlite:///x.db?mode=ro", "has the query parameter 'mode', which komira does not write on sqlite: remove it", None),
        ("sqlite:///x.db?", "has a query string, which komira does not write on sqlite: remove it", None),
        ("sqlite:///x.db#f", "has a fragment: remove it, and write a '#' in the path as %23", None),
        (
            "sqlite://",
            f"names no database file, and an in-memory database has none komira can open: {SPELLING}",
            None,
        ),
        ("sqlite:///:memory:", f"names no database file, and an in-memory database has none komira can open: {SPELLING}", None),
        ("sqlite:///%00x", "has a path that holds a NUL character", None),
        ("sqlite:///%ff", "has a percent-escape that is not valid UTF-8", None),
        (
            "sqlite:///file:x.db",
            "has a path that starts with 'file:', a SQLite URI, which komira does not write",
            None,
        ),
        (
            "sqlite:///s3://b/x.db",
            "names a database file at a URL, and a SQLite file is written to a local path",
            "STORAGE_URL_REFUSED",
        ),
    ]
    for con, reason, code in cases:
        code = code or "DATABASE_LOCATION_REFUSED"
        refuses(
            lambda: df.to_sql("t", con), UnsupportedOperation, location(reason, code), stub, code=code, step="bind"
        )


def test_the_parser_says_read_unless_it_is_asked_to_write():
    e = raised(lambda: _db.parse_sqlite_connection("postgresql://db.example.com/db", "read_sql"))
    assert str(e) == f"DATABASE_LOCATION_REFUSED: read_sql(con=...) is a postgresql URL, which komira does not read yet: {SPELLING}"
    e = raised(lambda: _db.parse_sqlite_connection(object(), "read_sql"))
    assert str(e) == f"read_sql(con=<object>) reads through komira's own driver: {SPELLING}"
    e = raised(lambda: _db.parse_sqlite_connection("sqlite:///x.db?a=1", "read_sql"))
    assert str(e) == (
        "DATABASE_LOCATION_REFUSED: read_sql(con=...) has the query parameter 'a', "
        "which komira does not read on sqlite: remove it"
    )
    e = raised(lambda: _db.parse_sqlite_connection("sqlite:///s3://b/x", "read_sql"))
    assert str(e) == (
        "STORAGE_URL_REFUSED: read_sql(con=...) names a database file at a URL, "
        "and a SQLite file is read from a local path"
    )


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print(f"to_sql plan: {len(tests)} checks passed")


if __name__ == "__main__":
    main()
    sys.exit(0)
