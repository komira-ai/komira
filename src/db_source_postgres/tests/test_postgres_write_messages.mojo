# What the messages of a Postgres write hold: the code, the table, the column
# and SQLSTATE and the constraint's name, and never a value of a row, the
# server's own message text, the password or the user. Each assertion is the
# whole message, so a message that quoted anything else would differ; the
# markers are also searched for by name.
#
# What each test proves:
#   * test_write_messages_quote_no_value: a constraint refused at a row whose
#     text is a known marker is DATABASE_CONSTRAINT_VIOLATED naming the
#     constraint, with neither the marker, the fake's scripted message text,
#     the password nor the user in it.
#   * test_write_messages_cast_refusal_quotes_no_value: a text that is not a
#     UUID, sent to a uuid column, is DATABASE_CAST_FAILED naming the column
#     and the row of the write and not the text.
#   * test_write_messages_commit_unknown_quotes_no_value: the message of a lost
#     COMMIT holds no marker, password or user either.

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false

from arrow.arrow_types import ArrowType
from arrow.column_builder import ColumnBuilder
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.string_builder import ArrowStringBuilder
from db_postgres.wire.pg_config import PgTlsMode
from db_source import DbLogin, DbLoginSource
from db_source_postgres import (
    PostgresTableWriter,
    PostgresWriteTarget,
)
from komira_test_fake_postgres import (
    FakePgClient,
    FakePgCopyIn,
    FakePgQuery,
    FakePgRow,
    FakePgScript,
    FakePgValue,
    run_fake_postgres,
)
from plan_wire import (
    DATABASE_WRITE_APPEND_OR_CREATE,
    DATABASE_WRITE_CREATE,
    DATABASE_WRITE_DELETE_ROWS_OR_CREATE,
    DATABASE_WRITE_REPLACE,
)
from secret_store import SecretValue

comptime _CRED = "uri.3f9a0c1d2b7e4a51"
comptime _USER = "user-marker-2c7d"
comptime _PASSWORD = "pw-marker-7c1e"
comptime _BEGIN = "BEGIN"
comptime _COMMIT = "COMMIT"
comptime _ROLLBACK = "ROLLBACK"
comptime _CREATE = 'CREATE TABLE "public"."t" ("id" bigint, "name" text)'
comptime _CATALOG = (
    "SELECT a.attname::text, a.atttypid::text, (a.attnotnull AND NOT"
    " a.atthasdef)::text FROM pg_catalog.pg_attribute a WHERE a.attrelid ="
    " to_regclass(E'\"public\".\"t\"') AND a.attnum > 0 AND NOT"
    " a.attisdropped ORDER BY a.attnum"
)
comptime _DROP = 'DROP TABLE IF EXISTS "public"."t"'
comptime _DELETE = 'DELETE FROM "public"."t"'
comptime _COPY = 'COPY "public"."t" ("id", "name") FROM STDIN (FORMAT binary)'


comptime _RT = BlockingRuntime[NoopSink]


def _reactor() raises -> Reactor[NoopSink]:
    """A reactor for the calling thread: epoll on Linux, kqueue on macOS."""
    comptime backend = (
        BACKEND_KQUEUE if CompilationTarget.is_macos() else BACKEND_EPOLL
    )
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), backend)


struct StaticPgLogins(DbLoginSource):
    """The logins of a test: one sealed credential, the user and password it
    holds. Any other name is the message a session gives for a credential it
    holds no value for."""

    var credential: String
    var user: String
    var password: String

    def __init__(
        out self, var credential: String, var user: String, var password: String
    ):
        self.credential = credential^
        self.user = user^
        self.password = password^

    def login(self, credential: String, location: String) raises -> DbLogin:
        if credential != self.credential:
            raise Error(
                "CREDENTIAL_UNBOUND: credential="
                + credential
                + " has no sealed value on this session"
            )
        return DbLogin(self.user.copy(), SecretValue.from_string(self.password))


def _schema() raises -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field(String("id"), ArrowType.INT64, True))
    sb.add_field(Field(String("name"), ArrowType.STRING, True))
    return sb.build()


def _batch(first: Int, count: Int, marker: String = "") raises -> RecordBatch:
    """`count` rows: `id` from `first`, and `name` `v<id>` (or `marker`)."""
    var ib = ColumnBuilder[DType.int64].with_capacity(count)
    var sb = ArrowStringBuilder()
    for r in range(count):
        ib.append(Int64(first + r))
        var v = String("v") + String(first + r)
        if marker.byte_length() > 0:
            v = marker.copy()
        sb.push_bytes(Span(v.as_bytes()))
    var rbb = RecordBatchBuilder()
    rbb.add_column(ib^.materialize())
    rbb.add_column(sb^.build())
    return rbb.build(_schema())


def _tuple(id: Int, name: String) -> List[UInt8]:
    """The COPY tuple of a row of `_batch`, as the COPY stream holds it."""
    var row = FakePgRow()
    row.add(FakePgValue.int8(Int64(id)))
    row.add(FakePgValue.text(name))
    return row.tuple_bytes()


def _where(port: UInt16) -> String:
    return String("postgres://127.0.0.1:") + String(Int(port)) + String("/crm")


def _script(
    connections: Int = 1,
    commit_hang_up: Bool = False,
    var commit_sqlstate: String = "",
) -> FakePgScript:
    return FakePgScript(
        String(_USER),
        String(_PASSWORD),
        String("crm"),
        connections=connections,
        commit_sqlstate=commit_sqlstate^,
        commit_hang_up=commit_hang_up,
    )


def _catalog(
    names: List[String], oids: List[String], required: List[Bool]
) -> FakePgQuery:
    """The answer to the catalog statement of `public.t`: one row per
    column."""
    var q = FakePgQuery(
        String(_CATALOG),
        [String("attname"), String("atttypid"), String("required")],
    )
    for i in range(len(names)):
        q.add_row(
            [
                Optional(names[i]),
                Optional(oids[i]),
                Optional(String("true") if required[i] else String("false")),
            ]
        )
    return q^


struct _Body(FakePgClient):
    """The client side of a run: begins a write of `batches` batches of `rows`
    rows (`_batch`), and commits unless `commit` is False, keeping what the
    test asserts."""

    var mode: Int
    var schema: String
    var table: String
    var batches: Int
    var rows: Int
    var commit: Bool
    var password: String
    var marker: String
    var first: Int
    var port: UInt16
    var error: String
    var written: Int

    def __init__(
        out self,
        mode: Int = DATABASE_WRITE_CREATE,
        schema: String = "public",
        table: String = "t",
        batches: Int = 1,
        rows: Int = 2,
        commit: Bool = True,
        password: String = _PASSWORD,
        marker: String = "",
        first: Int = 1,
    ):
        self.mode = mode
        self.schema = schema
        self.table = table
        self.batches = batches
        self.rows = rows
        self.commit = commit
        self.password = password
        self.marker = marker
        self.first = first
        self.port = UInt16(0)
        self.error = String("")
        self.written = -1

    def run(mut self, port: UInt16) raises:
        self.port = port
        var target = PostgresWriteTarget(
            String("127.0.0.1"),
            port,
            String("crm"),
            PgTlsMode.require(),
            self.schema,
            self.table,
            String(_CRED),
        )
        var logins = StaticPgLogins(
            String(_CRED), String(_USER), self.password
        )
        try:
            var first = _batch(self.first, self.rows, self.marker)
            var writer = PostgresTableWriter[StaticPgLogins, _RT].begin(
                logins,
                target,
                self.mode,
                first.schema.copy(),
                _reactor(),
            )
            writer.append(first)
            for i in range(1, self.batches):
                writer.append(
                    _batch(self.first + i * self.rows, self.rows, self.marker)
                )
            if self.commit:
                self.written = writer.commit()
        except e:
            self.error = String(e)


comptime _MARKER = "marker-4e2a91-secret-row"


def _clean(message: String) raises:
    """The message holds no row value, no server text, no password and no
    user."""
    assert_false(String(_MARKER) in message)
    assert_false(String("scripted") in message)
    assert_false(String(_PASSWORD) in message)
    assert_false(String(_USER) in message)


def test_write_messages_quote_no_value() raises:
    var s = _script()
    s.add_query(FakePgQuery.command(String(_CREATE), String("CREATE TABLE")))
    s.add_copy_in(
        FakePgCopyIn.fail_at(
            String(_COPY), 2, 1, String("23505"), String("t_name_key")
        )
    )
    var body = _Body(rows=2, marker=String(_MARKER))
    _ = run_fake_postgres(s^, body)
    assert_equal(
        body.error,
        "DATABASE_CONSTRAINT_VIOLATED: write "
        + _where(body.port)
        + " table=public.t sqlstate=23505 tls=require: a row violates"
        " constraint t_name_key",
    )
    _clean(body.error)


def test_write_messages_cast_refusal_quotes_no_value() raises:
    var s = _script()
    s.add_query(
        _catalog(
            [String("id"), String("name")],
            [String("20"), String("2950")],
            [False, False],
        )
    )
    s.add_copy_in(FakePgCopyIn(String(_COPY), 2))
    var body = _Body(
        mode=DATABASE_WRITE_APPEND_OR_CREATE, rows=1, marker=String(_MARKER)
    )
    _ = run_fake_postgres(s^, body)
    assert_equal(
        body.error,
        "DATABASE_CAST_FAILED: write "
        + _where(body.port)
        + " table=public.t column=name tls=require: row 1: the text is not a"
        " UUID",
    )
    _clean(body.error)


def test_write_messages_commit_unknown_quotes_no_value() raises:
    var s = _script(commit_hang_up=True)
    s.add_query(FakePgQuery.command(String(_CREATE), String("CREATE TABLE")))
    s.add_copy_in(FakePgCopyIn(String(_COPY), 2))
    var body = _Body(marker=String(_MARKER))
    _ = run_fake_postgres(s^, body)
    assert_equal(
        body.error,
        "DATABASE_COMMIT_UNKNOWN: write "
        + _where(body.port)
        + " table=public.t tls=require: the connection was lost after COMMIT"
        " was sent, so the rows may or may not be in the table; komira does"
        " not retry the write",
    )
    _clean(body.error)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
