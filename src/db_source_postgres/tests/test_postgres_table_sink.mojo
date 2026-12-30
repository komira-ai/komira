# PostgresTableSink as a `Sink`, without an engine, against the fake server
# (loopback, port 0, TLS in `require` mode): the rows a finished sink wrote,
# the count `rows()` gives only after `finish`, a sink dropped after a batch,
# and the refusals of a sink used out of order.
#
# What each test proves:
#   * test_a_finished_sink_has_written_its_batches_and_counts_them: two
#     batches given to one sink are COPY tuples of one transaction that
#     ended with COMMIT, in order, and `rows()` is 0 before `finish` and 4
#     after. Catches a sink that commits too early or late, or counts rows it
#     did not write.
#   * test_a_sink_dropped_after_a_batch_rolls_back: a sink that took a batch
#     and was dropped leaves BEGIN, the CREATE, the COPY, CopyFail and
#     ROLLBACK in the log and no COMMIT. Catches a sink that commits as it is
#     dropped.
#   * test_a_sink_used_before_init_sink_refuses_by_name: `accept_batch` and
#     `finish` before `init_sink` raise `PostgresTableSink: init_sink has not
#     been called`, word for word, with no connection made.
#   * test_a_second_init_sink_is_refused: after one `init_sink` that
#     succeeded, a second raises `PostgresTableSink: init_sink has been called
#     already`, word for word, and the first writer's transaction is not
#     touched.
#   * test_init_sink_refuses_with_the_writers_message: a CREATE onto a table
#     that exists raises the writer's DATABASE_TABLE_EXISTS message
#     unchanged.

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
from db_source_postgres import PostgresTableSink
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


struct _SinkBody(FakePgClient):
    """Drives one sink as far as `steps` says: 0 `init_sink`, 1 one batch, 2
    a second batch, 3 `finish`; `twice` calls `init_sink` a second time and
    keeps its message."""

    var steps: Int
    var port: UInt16
    var error: String
    var before: Int
    var after: Int
    var twice: Bool
    var second: String

    def __init__(out self, steps: Int, twice: Bool = False):
        self.steps = steps
        self.twice = twice
        self.second = String("")
        self.port = UInt16(0)
        self.error = String("")
        self.before = -1
        self.after = -1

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
        var sink = PostgresTableSink[StaticPgLogins, _RT](
            logins, target, DATABASE_WRITE_CREATE, _reactor()
        )
        try:
            sink.init_sink(_schema())
            if self.twice:
                try:
                    sink.init_sink(_schema())
                except again:
                    self.second = String(again)
            if self.steps >= 1:
                sink.accept_batch(_batch(1, 2))
            if self.steps >= 2:
                sink.accept_batch(_batch(3, 2))
            self.before = sink.rows()
            if self.steps >= 3:
                sink.finish()
                self.after = sink.rows()
        except e:
            self.error = String(e)


def _sink_script() -> FakePgScript:
    var s = _script()
    s.add_query(FakePgQuery.command(String(_CREATE), String("CREATE TABLE")))
    s.add_copy_in(FakePgCopyIn(String(_COPY), 2))
    return s^


def test_a_finished_sink_has_written_its_batches_and_counts_them() raises:
    var body = _SinkBody(3)
    var log = run_fake_postgres(_sink_script(), body)
    assert_equal(body.error, "")
    assert_equal(body.before, 0)
    assert_equal(body.after, 4)
    var seen = log.statements(0)
    assert_equal(len(seen), 4)
    assert_equal(seen[0], String(_BEGIN))
    assert_equal(seen[1], String(_CREATE))
    assert_equal(seen[2], String(_COPY))
    assert_equal(seen[3], String(_COMMIT))
    var rows = log.copied_rows(0)
    assert_equal(len(rows), 4)
    for i in range(4):
        assert_equal(rows[i], _tuple(i + 1, "v" + String(i + 1)))


def test_a_sink_dropped_after_a_batch_rolls_back() raises:
    var body = _SinkBody(1)
    var log = run_fake_postgres(_sink_script(), body)
    assert_equal(body.error, "")
    assert_equal(body.before, 0)
    var seen = log.statements(0)
    assert_equal(len(seen), 4)
    assert_equal(seen[2], String(_COPY))
    assert_equal(seen[3], String(_ROLLBACK))
    assert_equal(log.copy_fails(0), 1)
    for i in range(len(seen)):
        assert_false(seen[i] == String(_COMMIT))


def test_a_sink_used_before_init_sink_refuses_by_name() raises:
    var target = PostgresWriteTarget(
        String("127.0.0.1"),
        UInt16(1),
        String("crm"),
        PgTlsMode.require(),
        String("public"),
        String("t"),
        String(_CRED),
    )
    var logins = StaticPgLogins(String(_CRED), String(_USER), String(_PASSWORD))
    var sink = PostgresTableSink[StaticPgLogins, _RT](
        logins, target, DATABASE_WRITE_CREATE, _reactor()
    )
    var want = String("PostgresTableSink: init_sink has not been called")
    var accepted = String("")
    try:
        sink.accept_batch(_batch(1, 1))
    except e:
        accepted = String(e)
    assert_equal(accepted, want)
    var finished = String("")
    try:
        sink.finish()
    except e:
        finished = String(e)
    assert_equal(finished, want)
    assert_equal(sink.rows(), 0)


def test_init_sink_refuses_with_the_writers_message() raises:
    var s = _script()
    s.add_query(FakePgQuery.error(String(_CREATE), String("42P07")))
    var body = _SinkBody(0)
    var log = run_fake_postgres(s^, body)
    assert_equal(
        body.error,
        "DATABASE_TABLE_EXISTS: write "
        + _where(body.port)
        + " table=public.t sqlstate=42P07 tls=require: the table already"
        " exists",
    )
    assert_equal(len(log.statements(0)), 3)


def test_a_second_init_sink_is_refused() raises:
    var body = _SinkBody(0, True)
    var log = run_fake_postgres(_sink_script(), body)
    assert_equal(body.error, "")
    assert_equal(
        body.second, "PostgresTableSink: init_sink has been called already"
    )
    var seen = log.statements(0)
    assert_equal(len(seen), 4)
    assert_equal(seen[3], String(_ROLLBACK))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
