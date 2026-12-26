"""`komira.read_sql`, `read_sql_query` and `read_sql_table` on a `postgresql:`
string, on the real libkomira against a loopback stand-in of a Postgres server
(postgres_fakes.py: TLS with http_core's committed leaf certificate, SCRAM-SHA-256
checked against the password, the extended-query probe and the binary COPY
stream, on 127.0.0.1 port 0). Checked:

- a query and a table are read over TLS with `sslmode=require` and the rows
  come back: the schema `public` by default, another schema when given,
  `columns` as the frame's selection, `read_sql` as a table first and a query
  when there is no such table, a verb over the read;
- the login: the server saw the user and the database of the string, the
  password went through SCRAM and appears in no SQL text, and a second read
  under another password but the same user, host and database is the
  session's value of the same credential name from then on;
- a wrong password raises the engine's `DATABASE_AUTH_FAILED` (a
  `CredentialsError`, step "bind") by full message, and the server's own error
  text, which holds the user and the password, is not in it;
- redaction: with a marker password, no message of a failing read, no log
  record of the `komira` logger at DEBUG, no `repr` of the frame, no SQL text
  the server received and no byte of the frame's plan holds the marker, the
  user or the connection string;
- a server that refuses TLS is `DATABASE_TLS_REQUIRED`;
- the stand-in records what a connection did (a refused TLS request, a
  startup, a failed login, a SQL text) before it sends the reply to it, so a
  test that reads a record after its call returned reads the final value.

The test is outside the `run/` family because it needs the certificate and
key as data (python/tests/BUCK, `read_postgres_test`).

    test_read_postgres.py --lib-dir <dir> --runtime-dir <dir>

`<dir>/libkomira/` is `//src/so:libkomira[runnable]` and `<dir>/leaf_cert.pem`
and `<dir>/leaf_key.pem` are http_core's TLS fixtures (`--runtime-dir`, which
the rule passes, is not read).
"""

import contextlib
import logging
import os
import struct
import sys
import types

import komira
from komira import _native
from postgres_fakes import PROTOCOL_3, SSL_REQUEST, FakePostgres, _Handler

USER = "uzr_marker"
PASSWORD = "pw_marker_8f3a"
WRONG = "wrong_marker_51c9"

ORDERS = (
    [("id", "int8"), ("name", "text"), ("price", "float8"), ("paid", "bool")],
    [(1, "ann", 2.5, True), (2, "bob", 3.25, False), (3, None, None, None)],
)
ROWS = [
    {"id": 1, "name": "ann", "price": 2.5, "paid": True},
    {"id": 2, "name": "bob", "price": 3.25, "paid": False},
    {"id": 3, "name": None, "price": None, "paid": None},
]
QUERY = "SELECT id, name FROM orders ORDER BY id"
QUERIES = {QUERY: ([("id", "int8"), ("name", "text")], [(1, "ann"), (2, "bob"), (3, None)])}

CERT = [""]


class Records(logging.Handler):
    def __init__(self):
        super().__init__(logging.DEBUG)
        self.lines = []

    def emit(self, record):
        self.lines.append(self.format(record))


def raised(call):
    try:
        call()
    except Exception as e:  # each caller checks the exact type
        return e
    raise AssertionError("the call raised nothing")


def rows_of(df, key="id"):
    return sorted(df.materialize().to_arrow().to_pylist(), key=lambda r: r[key])


@contextlib.contextmanager
def served(password=PASSWORD, tls=True):
    certificate = (os.path.join(CERT[0], "leaf_cert.pem"), os.path.join(CERT[0], "leaf_key.pem"))
    with FakePostgres(
        password, tables={"public.orders": ORDERS, "sales.orders": ORDERS}, queries=QUERIES, certificate=certificate if tls else None
    ) as fake, komira.Session() as session:
        yield fake, session
        assert fake.errors == [], fake.errors


def con(fake, password=PASSWORD, user=USER, database="crm", mode="require"):
    return f"postgresql://{user}:{password}@127.0.0.1:{fake.port}/{database}?sslmode={mode}"


def credential_of(fake, user=USER, database="crm"):
    return komira._db.parse_postgres_connection(con(fake, user=user, database=database), "read_sql").credential_name()


# ---- the rows -------------------------------------------------------------------


def test_read_sql_query_reads_the_rows_over_tls_and_scram():
    with served() as (fake, s):
        df = komira.read_sql_query(QUERY, con(fake), session=s)
        assert df.columns == ["id", "name"], df.columns
        assert df.dtypes == {"id": "int64", "name": "string"}, df.dtypes
        assert rows_of(df) == [{"id": 1, "name": "ann"}, {"id": 2, "name": "bob"}, {"id": 3, "name": None}]
        assert (USER, "crm") in fake.startups, fake.startups
        assert fake.auth_failures == 0
        assert any(text.startswith("COPY (") for text in fake.sql), fake.sql
        for text in fake.sql:
            assert PASSWORD not in text and USER not in text, text


def test_read_sql_table_reads_the_schema_public_by_default_and_another_when_given():
    with served() as (fake, s):
        df = komira.read_sql_table("orders", con(fake), session=s)
        assert df.columns == ["id", "name", "price", "paid"], df.columns
        assert df.dtypes == {"id": "int64", "name": "string", "price": "float64", "paid": "bool"}, df.dtypes
        assert rows_of(df) == ROWS
        assert 'SELECT * FROM "public"."orders"' in fake.sql, fake.sql
        other = komira.read_sql_table("orders", con(fake), schema="sales", session=s)
        assert rows_of(other) == ROWS
        assert 'SELECT * FROM "sales"."orders"' in fake.sql, fake.sql


def test_read_sql_table_columns_are_the_frames_own_selection_in_the_order_given():
    with served() as (fake, s):
        df = komira.read_sql_table("orders", con(fake), columns=["price", "id"], session=s)
        assert df.columns == ["price", "id"], df.columns
        got = sorted(df.materialize().to_arrow().to_pylist(), key=lambda r: r["id"])
        assert got == [{"price": 2.5, "id": 1}, {"price": 3.25, "id": 2}, {"price": None, "id": 3}], got


def test_read_sql_reads_a_table_first_and_a_query_when_there_is_no_such_table():
    with served() as (fake, s):
        assert rows_of(komira.read_sql("orders", con(fake), session=s)) == ROWS
        df = komira.read_sql(QUERY, con(fake), session=s)
        assert df.columns == ["id", "name"], df.columns
        assert rows_of(df)[0] == {"id": 1, "name": "ann"}


def test_verbs_run_on_the_rows_the_server_gave():
    with served() as (fake, s):
        df = komira.read_sql_table("orders", con(fake), session=s)
        got = df[df["id"] > 1][["id", "name"]].materialize().to_arrow().to_pylist()
        assert sorted(got, key=lambda r: r["id"]) == [{"id": 2, "name": "bob"}, {"id": 3, "name": None}], got


def test_a_table_that_is_not_there_raises_at_the_reader():
    with served() as (fake, s):
        e = raised(lambda: komira.read_sql_table("nothing", con(fake), session=s))
        assert isinstance(e, komira.KomiraError) and e.code == "DATABASE_TABLE_NOT_FOUND" and e.step == "bind", repr(e)
        assert str(e) == (
            f"bind: DATABASE_TABLE_NOT_FOUND: describe postgres://127.0.0.1:{fake.port}/crm table=public.nothing tls=require"
        ), str(e)


def test_the_password_of_a_later_read_is_the_value_of_the_same_credential_name():
    with served(password=PASSWORD) as (fake, s):
        assert rows_of(komira.read_sql_table("orders", con(fake), session=s)) == ROWS
        fake.password = WRONG
        e = raised(lambda: komira.read_sql_table("orders", con(fake), session=s))
        assert type(e) is komira.CredentialsError and e.code == "DATABASE_AUTH_FAILED", repr(e)
        assert rows_of(komira.read_sql_table("orders", con(fake, password=WRONG), session=s)) == ROWS


# ---- the failures ---------------------------------------------------------------


def test_a_wrong_password_raises_the_auth_failure_without_the_servers_text():
    with served() as (fake, s):
        e = raised(lambda: komira.read_sql_table("orders", con(fake, password=WRONG), session=s))
        assert type(e) is komira.CredentialsError, repr(e)
        assert (e.code, e.step) == ("DATABASE_AUTH_FAILED", "bind"), (e.code, e.step)
        name = credential_of(fake)
        assert str(e) == (
            f"bind: DATABASE_AUTH_FAILED: connect postgres://127.0.0.1:{fake.port}/crm sqlstate=28P01 tls=require credential={name}"
        ), str(e)
        assert fake.auth_failures == 1, fake.auth_failures
        for secret in (WRONG, PASSWORD, USER):
            assert secret not in str(e), str(e)


def test_a_server_that_refuses_tls_is_refused_by_name():
    with served(tls=False) as (fake, s):
        e = raised(lambda: komira.read_sql_table("orders", con(fake), session=s))
        assert type(e) is komira.StorageError, repr(e)
        assert (e.code, e.step) == ("DATABASE_TLS_REQUIRED", "bind"), (e.code, e.step)
        assert fake.refused_tls == 1, fake.refused_tls
        for secret in (PASSWORD, USER):
            assert secret not in str(e), str(e)


def state_of(obj):
    """Every attribute `obj` holds: its slots, through every class it derives from."""
    names = [n for cls in type(obj).__mro__ for n in getattr(cls, "__slots__", ())]
    return {n: getattr(obj, n, None) for n in names}


def test_no_marker_is_in_a_message_a_log_a_repr_or_a_plan():
    logger = logging.getLogger("komira")
    handler = Records()
    logger.addHandler(handler)
    level = logger.level
    logger.setLevel(logging.DEBUG)
    messages = []
    try:
        with served() as (fake, s):
            string = con(fake)
            df = komira.read_sql_table("orders", string, session=s)
            assert rows_of(df) == ROWS
            messages.append(repr(df))
            messages.append(str(state_of(df)))
            from komira._plan import encode_plan

            messages.append(encode_plan(df._plan, df._sources).SerializeToString().decode("latin-1"))
            for call in (
                lambda: komira.read_sql_table("orders", con(fake, password=WRONG), session=s),
                lambda: komira.read_sql_table("nothing", string, session=s),
                lambda: komira.read_sql_query("SELECT broken", string, session=s),
                lambda: komira.read_sql_table("orders", string, schema="nowhere", session=s),
            ):
                messages.append(str(raised(call)))
            messages.extend(fake.sql)
    finally:
        logger.removeHandler(handler)
        logger.setLevel(level)
    for text in messages + handler.lines:
        for secret in (PASSWORD, WRONG, USER, string, f"{USER}:"):
            assert secret not in text, text


# ---- the stand-in's own order: record, then reply -------------------------------


class ScriptedClient:
    """The socket of a handler, with the client's side of the talk scripted.

    `script` holds what the client sends, each entry bytes or a function of the
    last reply; an entry is taken when the handler has read all of the one
    before it, and the connection ends after the last. `sent` holds each reply
    with what `observe()` gave at the moment the handler sent it.
    """

    def __init__(self, script, observe):
        self.script = list(script)
        self.observe = observe
        self.sent = []
        self.unread = b""

    def recv(self, n):
        if not self.unread and self.script:
            step = self.script.pop(0)
            self.unread = step if isinstance(step, bytes) else step(self.sent[-1][0])
        out, self.unread = self.unread[:n], self.unread[n:]
        return out

    def sendall(self, data):
        self.sent.append((data, self.observe()))

    def close(self):
        pass


def startup_packet(code, body=b""):
    return struct.pack(">ii", len(body) + 8, code) + body


def client_message(kind, body):
    return kind + struct.pack(">i", len(body) + 4) + body


def handle(fake, client):
    """Serve `client` as a connection of `fake`, on this thread."""
    _Handler(client, ("127.0.0.1", 0), types.SimpleNamespace(fake=fake))
    assert fake.errors == [], fake.errors


def test_the_fake_counts_a_refused_tls_request_before_it_replies():
    with FakePostgres(PASSWORD) as fake:
        client = ScriptedClient([startup_packet(SSL_REQUEST)], lambda: fake.refused_tls)
        handle(fake, client)
        assert client.sent == [(b"N", 1)], client.sent


def test_the_fake_records_a_startup_and_a_failed_login_before_it_replies():
    first = b"n,,n=,r=abc"

    def wrong_proof(reply):
        # AuthenticationSASLContinue: kind, length and code are 9 bytes, then "r=<nonce>,s=...".
        nonce = reply[9:].split(b",")[0]
        return client_message(b"p", b"c=biws," + nonce + b",p=" + b"A" * 43 + b"=")

    script = [
        startup_packet(PROTOCOL_3, b"user\0" + USER.encode() + b"\0database\0crm\0\0"),
        client_message(b"p", b"SCRAM-SHA-256\0" + struct.pack(">i", len(first)) + first),
        wrong_proof,
    ]
    with FakePostgres(PASSWORD) as fake:
        client = ScriptedClient(script, lambda: (list(fake.startups), fake.auth_failures))
        handle(fake, client)
        startups = [(USER, "crm")]
        assert [reply[:1] for reply, _ in client.sent] == [b"R", b"R", b"E"], client.sent
        assert [seen for _, seen in client.sent] == [(startups, 0), (startups, 0), (startups, 1)], client.sent


def test_the_fake_records_a_sql_text_before_it_replies():
    script = [client_message(b"P", b"\0SELECT broken\0\0\0"), client_message(b"S", b""), client_message(b"Q", b"BEGIN\0"), client_message(b"X", b"")]
    with FakePostgres(PASSWORD) as fake:
        client = ScriptedClient(script, lambda: list(fake.sql))
        handler = _Handler.__new__(_Handler)  # the session alone: no startup, no login
        handler.sock = client
        handler._serve(fake)
        assert [reply[:1] for reply, _ in client.sent] == [b"E", b"Z", b"C"], client.sent
        parsed = ["SELECT broken"]
        assert [seen for _, seen in client.sent] == [parsed, parsed, parsed + ["BEGIN"]], client.sent


TESTS = [
    test_read_sql_query_reads_the_rows_over_tls_and_scram,
    test_read_sql_table_reads_the_schema_public_by_default_and_another_when_given,
    test_read_sql_table_columns_are_the_frames_own_selection_in_the_order_given,
    test_read_sql_reads_a_table_first_and_a_query_when_there_is_no_such_table,
    test_verbs_run_on_the_rows_the_server_gave,
    test_a_table_that_is_not_there_raises_at_the_reader,
    test_the_password_of_a_later_read_is_the_value_of_the_same_credential_name,
    test_a_wrong_password_raises_the_auth_failure_without_the_servers_text,
    test_a_server_that_refuses_tls_is_refused_by_name,
    test_no_marker_is_in_a_message_a_log_a_repr_or_a_plan,
    test_the_fake_counts_a_refused_tls_request_before_it_replies,
    test_the_fake_records_a_startup_and_a_failed_login_before_it_replies,
    test_the_fake_records_a_sql_text_before_it_replies,
]


def main(args):
    lib_dir = os.path.abspath(args[args.index("--lib-dir") + 1])
    CERT[0] = lib_dir
    _native.load(os.path.join(lib_dir, "libkomira"))
    assert komira.abi_version() >= 1015, komira.abi_version()
    for test in TESTS:
        test()
        print("ok", test.__name__)
    print("read_postgres: {} cases over libkomira {}".format(len(TESTS), komira.abi_version()))


if __name__ == "__main__":
    main(sys.argv[1:])
