# The statements and the COPY stream of one Postgres table write, against the
# fake server (loopback, port 0, TLS in `require` mode) and the real wire
# client: what the connection sent in order, the tuples of the COPY, and how a
# write ends. The fake logs every SQL text a connection sent, so these tests
# assert the statements exactly.
#
# What each test proves:
#   * test_pg_write_framing_begin_copy_commit: a CREATE write sends BEGIN, the
#     CREATE TABLE, the COPY and COMMIT and nothing else, on one connection;
#     the tuples of two batches arrive in order as the fake's typed values
#     spell them, and `commit` answers the rows sent.
#   * test_pg_write_framing_row_error_rolls_back_with_exact_message: a server
#     that refuses the second tuple (NOT NULL, naming the column) ends the
#     write with the whole message, and the log holds BEGIN, the CREATE, the
#     COPY and ROLLBACK and no COMMIT.
#   * test_pg_write_framing_commit_lost_is_unknown_and_sent_once: a connection
#     that is closed when COMMIT is sent is DATABASE_COMMIT_UNKNOWN, by whole
#     message, with exactly one COMMIT, no ROLLBACK and one connection in the
#     log.
#   * test_pg_write_framing_commit_refused_is_not_rolled_back_again: a COMMIT
#     the server refuses is the mapped refusal and the writer sends no
#     ROLLBACK after it.
#   * test_pg_write_framing_dropped_writer_fails_the_copy_and_rolls_back: a
#     writer dropped after a batch sends CopyFail and ROLLBACK and never
#     COMMIT.
#   * test_pg_write_framing_wrong_password_is_auth_failed: a wrong password is
#     DATABASE_AUTH_FAILED naming the credential, before any statement.
#   * test_pg_write_framing_unbound_credential_passes_through: a login source
#     with no value for the credential is refused with its own message, and
#     no connection is made.
#   * test_pg_write_framing_a_batch_of_other_columns_is_refused: a batch that
#     is not begin's is refused by whole message, the write is rolled back and
#     the writer takes no more.
#   * test_pg_write_framing_commit_outcomes: what each answer to COMMIT means
#     (a lost connection, an ErrorResponse, a ROLLBACK tag, a COMMIT tag).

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
from db_source_postgres.postgres_table_writer import _commit_failure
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


struct _Mismatch(FakePgClient):
    """Begins a write of `_batch` columns, then gives it a batch of the `id`
    column alone, then a right batch."""

    var port: UInt16
    var refused: String
    var again: String

    def __init__(out self):
        self.port = UInt16(0)
        self.refused = String("")
        self.again = String("")

    def run(mut self, port: UInt16) raises:
        self.port = port
        var target = PostgresWriteTarget(
            String("127.0.0.1"),
            port,
            String("crm"),
            PgTlsMode.require(),
            String("public"),
            String("t"),
            String(_CRED),
        )
        var logins = StaticPgLogins(
            String(_CRED), String(_USER), String(_PASSWORD)
        )
        var first = _batch(1, 1)
        var writer = PostgresTableWriter[StaticPgLogins, _RT].begin(
            logins,
            target,
            DATABASE_WRITE_CREATE,
            first.schema.copy(),
            _reactor(),
        )
        var ib = ColumnBuilder[DType.int64].with_capacity(1)
        ib.append(Int64(1))
        var rbb = RecordBatchBuilder()
        rbb.add_column(ib^.materialize())
        var sb = SchemaBuilder()
        sb.add_field(Field(String("id"), ArrowType.INT64, True))
        var other = rbb.build(sb.build())
        try:
            writer.append(other)
        except e:
            self.refused = String(e)
        try:
            writer.append(first)
        except e:
            self.again = String(e)


def _create_script(connections: Int = 1) -> FakePgScript:
    var s = _script(connections)
    s.add_query(FakePgQuery.command(String(_CREATE), String("CREATE TABLE")))
    s.add_copy_in(FakePgCopyIn(String(_COPY), 2))
    return s^


def test_pg_write_framing_begin_copy_commit() raises:
    var body = _Body(batches=2, rows=2)
    var log = run_fake_postgres(_create_script(), body)
    assert_equal(body.error, "")
    assert_equal(body.written, 4)
    assert_equal(log.connections(), 1)
    assert_equal(log.user(0), String(_USER))
    assert_equal(log.database(0), "crm")
    var seen = log.statements(0)
    assert_equal(len(seen), 4)
    assert_equal(seen[0], String(_BEGIN))
    assert_equal(seen[1], String(_CREATE))
    assert_equal(seen[2], String(_COPY))
    assert_equal(seen[3], String(_COMMIT))
    var rows = log.copied_rows(0)
    assert_equal(len(rows), 4)
    assert_equal(rows[0], _tuple(1, "v1"))
    assert_equal(rows[1], _tuple(2, "v2"))
    assert_equal(rows[2], _tuple(3, "v3"))
    assert_equal(rows[3], _tuple(4, "v4"))
    assert_equal(log.copy_fails(0), 0)


def test_pg_write_framing_row_error_rolls_back_with_exact_message() raises:
    var s = _script()
    s.add_query(FakePgQuery.command(String(_CREATE), String("CREATE TABLE")))
    s.add_copy_in(
        FakePgCopyIn.fail_at(
            String(_COPY), 2, 2, String("23502"), String(""), String("id")
        )
    )
    var body = _Body(rows=3)
    var log = run_fake_postgres(s^, body)
    assert_equal(
        body.error,
        "DATABASE_CONSTRAINT_VIOLATED: write "
        + _where(body.port)
        + " table=public.t column=id sqlstate=23502 tls=require: a row"
        " violates a constraint",
    )
    assert_equal(body.written, -1)
    var seen = log.statements(0)
    assert_equal(len(seen), 4)
    assert_equal(seen[0], String(_BEGIN))
    assert_equal(seen[1], String(_CREATE))
    assert_equal(seen[2], String(_COPY))
    assert_equal(seen[3], String(_ROLLBACK))
    var rows = log.copied_rows(0)
    assert_equal(len(rows), 1)
    assert_equal(rows[0], _tuple(1, "v1"))


def test_pg_write_framing_commit_lost_is_unknown_and_sent_once() raises:
    var body = _Body()
    var log = run_fake_postgres(
        _create_script_hang_up(), body
    )
    assert_equal(
        body.error,
        "DATABASE_COMMIT_UNKNOWN: write "
        + _where(body.port)
        + " table=public.t tls=require: the connection was lost after COMMIT"
        " was sent, so the rows may or may not be in the table; komira does"
        " not retry the write",
    )
    assert_equal(log.connections(), 1)
    var seen = log.statements(0)
    assert_equal(len(seen), 4)
    assert_equal(seen[3], String(_COMMIT))
    var commits = 0
    for i in range(len(seen)):
        if seen[i] == String(_COMMIT):
            commits += 1
        assert_false(seen[i] == String(_ROLLBACK))
    assert_equal(commits, 1)


def _create_script_hang_up() -> FakePgScript:
    var s = _script(commit_hang_up=True)
    s.add_query(FakePgQuery.command(String(_CREATE), String("CREATE TABLE")))
    s.add_copy_in(FakePgCopyIn(String(_COPY), 2))
    return s^


def test_pg_write_framing_commit_refused_is_not_rolled_back_again() raises:
    var s = _script(commit_sqlstate=String("40001"))
    s.add_query(FakePgQuery.command(String(_CREATE), String("CREATE TABLE")))
    s.add_copy_in(FakePgCopyIn(String(_COPY), 2))
    var body = _Body()
    var log = run_fake_postgres(s^, body)
    assert_equal(
        body.error,
        "DATABASE_SERVER_ERROR: write "
        + _where(body.port)
        + " table=public.t sqlstate=40001 tls=require: the server refused the"
        " statement",
    )
    var seen = log.statements(0)
    assert_equal(len(seen), 4)
    assert_equal(seen[3], String(_COMMIT))


def test_pg_write_framing_dropped_writer_fails_the_copy_and_rolls_back() raises:
    var body = _Body(commit=False)
    var log = run_fake_postgres(_create_script(), body)
    assert_equal(body.error, "")
    var seen = log.statements(0)
    assert_equal(len(seen), 4)
    assert_equal(seen[2], String(_COPY))
    assert_equal(seen[3], String(_ROLLBACK))
    assert_equal(log.copy_fails(0), 1)
    assert_equal(len(log.copied_rows(0)), 2)


def test_pg_write_framing_wrong_password_is_auth_failed() raises:
    var body = _Body(password="wrong-pw-marker-91bd")
    var log = run_fake_postgres(_create_script(), body)
    assert_equal(
        body.error,
        "DATABASE_AUTH_FAILED: connect "
        + _where(body.port)
        + " sqlstate=28P01 tls=require credential="
        + String(_CRED),
    )
    assert_equal(len(log.statements(0)), 0)


def test_pg_write_framing_unbound_credential_passes_through() raises:
    var target = PostgresWriteTarget(
        String("127.0.0.1"),
        UInt16(1),
        String("crm"),
        PgTlsMode.require(),
        String("public"),
        String("t"),
        String(_CRED),
    )
    var logins = StaticPgLogins(
        String("other.credential"), String(_USER), String(_PASSWORD)
    )
    var message = String("")
    try:
        _ = PostgresTableWriter[StaticPgLogins, _RT].begin(
            logins,
            target,
            DATABASE_WRITE_CREATE,
            _schema(),
            _reactor(),
        )
    except e:
        message = String(e)
    assert_equal(
        message,
        "CREDENTIAL_UNBOUND: credential="
        + String(_CRED)
        + " has no sealed value on this session",
    )


def test_pg_write_framing_a_batch_of_other_columns_is_refused() raises:
    var body = _Mismatch()
    var log = run_fake_postgres(_create_script(), body)
    var location = _where(body.port) + " table=public.t"
    assert_equal(
        body.refused,
        "PostgresTableWriter: a batch for "
        + location
        + " does not hold the columns and types begin was given",
    )
    assert_equal(
        body.again,
        "PostgresTableWriter: the write to " + location + " is no longer open",
    )
    var seen = log.statements(0)
    assert_equal(len(seen), 4)
    assert_equal(seen[3], String(_ROLLBACK))
    assert_equal(log.copy_fails(0), 1)


def test_pg_write_framing_commit_outcomes() raises:
    var target = PostgresWriteTarget(
        String("db.example.com"),
        UInt16(5432),
        String("crm"),
        PgTlsMode.require(),
        String("public"),
        String("t"),
        String(_CRED),
    )
    var head = String("write postgres://db.example.com:5432/crm table=public.t")
    var lost = _commit_failure(target, True, String(""), String(""))
    assert_equal(
        String(lost.value()),
        "DATABASE_COMMIT_UNKNOWN: " + head + " tls=require: the connection was"
        " lost after COMMIT was sent, so the rows may or may not be in the"
        " table; komira does not retry the write",
    )
    var refused = _commit_failure(
        target, False, String("PgError[ERROR 40001]"), String("")
    )
    assert_equal(
        String(refused.value()),
        "DATABASE_SERVER_ERROR: " + head + " sqlstate=40001 tls=require: the"
        " server refused the statement",
    )
    var rolled = _commit_failure(target, False, String(""), String("ROLLBACK"))
    assert_equal(
        String(rolled.value()),
        "DATABASE_SERVER_ERROR: " + head + " tls=require: the server rolled the"
        " transaction back instead of committing it",
    )
    assert_false(Bool(_commit_failure(target, False, String(""), String("COMMIT"))))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
