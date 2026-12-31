# An append to a table that exists, against the fake server (loopback, port 0,
# TLS in `require` mode): the casts a write makes from the frame's types to
# the table's, as the tuples the fake logs and the refusals it ends with. The
# plan itself is held by test_postgres_write_types.
#
# What each test proves:
#   * test_pg_write_types_cast_int64_into_int4_sends_int4_bytes: an append of
#     an int64 frame column into an integer table column sends int4 tuples.
#   * test_pg_write_types_cast_value_that_does_not_fit_fails_the_copy: a value
#     outside smallint is DATABASE_CAST_FAILED naming its row of the write
#     across batches, and the log holds CopyFail and ROLLBACK, and only the
#     tuples of the batch before it.

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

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
comptime _USER = "komira"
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


def _append_script(oid: String) -> FakePgScript:
    """The script of an append to `public.t` whose `id` column has type `oid`
    and whose `name` is text."""
    var s = _script()
    s.add_query(
        _catalog(
            [String("id"), String("name")],
            [oid.copy(), String("25")],
            [False, False],
        )
    )
    s.add_copy_in(FakePgCopyIn(String(_COPY), 2))
    return s^


def test_pg_write_types_cast_int64_into_int4_sends_int4_bytes() raises:
    var body = _Body(mode=DATABASE_WRITE_APPEND_OR_CREATE, rows=2)
    var log = run_fake_postgres(_append_script("23"), body)
    assert_equal(body.error, "")
    assert_equal(body.written, 2)
    var seen = log.statements(0)
    assert_equal(len(seen), 4)
    assert_equal(seen[1], String(_CATALOG))
    assert_equal(seen[2], String(_COPY))
    var rows = log.copied_rows(0)
    assert_equal(len(rows), 2)
    var first = FakePgRow()
    first.add(FakePgValue.int4(1))
    first.add(FakePgValue.text("v1"))
    var second = FakePgRow()
    second.add(FakePgValue.int4(2))
    second.add(FakePgValue.text("v2"))
    assert_equal(rows[0], first.tuple_bytes())
    assert_equal(rows[1], second.tuple_bytes())


def test_pg_write_types_cast_value_that_does_not_fit_fails_the_copy() raises:
    var body = _Body(
        mode=DATABASE_WRITE_APPEND_OR_CREATE, batches=2, rows=2, first=32766
    )
    var log = run_fake_postgres(_append_script("21"), body)
    assert_equal(
        body.error,
        "DATABASE_CAST_FAILED: write "
        + _where(body.port)
        + " table=public.t column=id tls=require: row 3: the "
        + String(ArrowType.INT64)
        + " value does not fit smallint",
    )
    var seen = log.statements(0)
    assert_equal(len(seen), 4)
    assert_equal(seen[3], String(_ROLLBACK))
    assert_equal(log.copy_fails(0), 1)
    assert_equal(len(log.copied_rows(0)), 2)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
