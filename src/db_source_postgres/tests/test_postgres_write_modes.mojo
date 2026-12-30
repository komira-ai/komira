# The modes of a Postgres table write, the refusals that need no row and the
# SQL texts, against the fake server (loopback, port 0, TLS in `require` mode)
# and the real wire client. The fake logs every statement a connection sent,
# so each test asserts the statements exactly.
#
# What each test proves:
#   * test_pg_write_modes_create_makes_the_table_and_refuses_an_existing_one:
#     CREATE sends BEGIN, CREATE TABLE, the COPY and COMMIT; a CREATE the
#     server answers 42P07 is DATABASE_TABLE_EXISTS by whole message with
#     BEGIN, CREATE, ROLLBACK.
#   * test_pg_write_modes_replace_drops_then_creates: REPLACE sends DROP TABLE
#     IF EXISTS before CREATE TABLE.
#   * test_pg_write_modes_append_creates_a_missing_table_and_appends_to_one:
#     APPEND_OR_CREATE reads the catalog and creates the table when it has no
#     column, and sends no CREATE when it has.
#   * test_pg_write_modes_delete_rows_empties_an_existing_table: DELETE_ROWS_OR
#     _CREATE sends DELETE FROM after the catalog for a table that exists and
#     none for one that does not.
#   * test_pg_write_modes_a_frame_that_does_not_fit_is_refused_before_any_row:
#     a frame column the table lacks, a NOT NULL column with no default the
#     frame lacks and a column komira does not cast are DATABASE_COLUMN_MISMATCH
#     and DATABASE_CAST_FAILED by whole message; the log holds BEGIN, the
#     catalog and ROLLBACK, and no COPY.
#   * test_pg_write_modes_server_refusals_are_mapped_by_sqlstate: 42501, a
#     refused COPY, class 22 at the end of the COPY, a refused BEGIN and any
#     other SQLSTATE are DATABASE_PRIVILEGE_DENIED, DATABASE_CAST_FAILED and
#     DATABASE_SERVER_ERROR by whole message, with ROLLBACK once BEGIN has
#     run.
#   * test_pg_write_modes_an_empty_schema_is_the_search_path: no schema gives
#     `"t"` in every statement and `table=t` in the messages.
#   * test_pg_write_modes_location_refusals_need_no_connection: an empty,
#     NUL-holding or over-long table, schema or column name, a duplicate column
#     and a frame with no column are DATABASE_LOCATION_REFUSED by whole
#     message, and a mode that is not one of the four is refused; no login is
#     asked.
#   * test_pg_write_modes_the_refusal_mapping: a failure text with no SQLSTATE
#     is DATABASE_TRANSPORT, a named message passes through and every class of
#     a server's refusal has its code and reason.
#   * test_pg_write_sql_texts: the text of every statement a write sends, the
#     quoting of a name with a double quote and the escape-string literal of
#     the catalog statement.
#   * test_pg_write_target_location: the location a login is asked for.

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
from db_source_postgres.postgres_table_writer import _write_refusal
from db_source_postgres.postgres_write_sql import (
    pg_copy_in_sql,
    pg_create_table_sql,
    pg_delete_rows_sql,
    pg_drop_table_sql,
    pg_table_columns_sql,
    pg_write_table_name,
)
from db_source_postgres.postgres_write_types import PgWriteColumn, pg_write_column
from komira_test_fake_postgres import (
    FakePgClient,
    FakePgCopyIn,
    FakePgQuery,
    FakePgRow,
    FakePgScript,
    FakePgValue,
    run_fake_postgres,
)
from komira_test_fake_postgres import FakePgLog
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


def _create_script(
    var begin_sqlstate: String = "", connections: Int = 1
) -> FakePgScript:
    var s = FakePgScript(
        String(_USER),
        String(_PASSWORD),
        String("crm"),
        connections=connections,
        begin_sqlstate=begin_sqlstate^,
    )
    s.add_query(FakePgQuery.command(String(_CREATE), String("CREATE TABLE")))
    s.add_copy_in(FakePgCopyIn(String(_COPY), 2))
    return s^


def _statements(log: FakePgLog) -> String:
    """The statements of connection 0, one per line."""
    var out = String("")
    var seen = log.statements(0)
    for i in range(len(seen)):
        out += seen[i] + String("\n")
    return out^


def _lines(a: String, b: String = "", c: String = "", d: String = "", e: String = "") -> String:
    var out = a + String("\n")
    for s in [b.copy(), c.copy(), d.copy(), e.copy()]:
        if s.byte_length() > 0:
            out += s + String("\n")
    return out^


def _no_rows_catalog() -> FakePgQuery:
    return _catalog(List[String](), List[String](), List[Bool]())


def _existing_catalog() -> FakePgQuery:
    return _catalog(
        [String("id"), String("name")],
        [String("20"), String("25")],
        [False, False],
    )


def test_pg_write_modes_create_makes_the_table_and_refuses_an_existing_one() raises:
    var body = _Body()
    var log = run_fake_postgres(_create_script(), body)
    assert_equal(body.error, "")
    assert_equal(body.written, 2)
    assert_equal(
        _statements(log), _lines(_BEGIN, _CREATE, _COPY, _COMMIT)
    )
    var s = _script()
    s.add_query(FakePgQuery.error(String(_CREATE), String("42P07")))
    var again = _Body()
    var second = run_fake_postgres(s^, again)
    assert_equal(
        again.error,
        "DATABASE_TABLE_EXISTS: write "
        + _where(again.port)
        + " table=public.t sqlstate=42P07 tls=require: the table already"
        " exists",
    )
    assert_equal(_statements(second), _lines(_BEGIN, _CREATE, _ROLLBACK))


def test_pg_write_modes_replace_drops_then_creates() raises:
    var s = _create_script()
    s.add_query(
        FakePgQuery.command(String(_DROP), String("DROP TABLE"))
    )
    var body = _Body(mode=DATABASE_WRITE_REPLACE)
    var log = run_fake_postgres(s^, body)
    assert_equal(body.error, "")
    assert_equal(
        _statements(log), _lines(_BEGIN, _DROP, _CREATE, _COPY, _COMMIT)
    )


def test_pg_write_modes_append_creates_a_missing_table_and_appends_to_one() raises:
    var missing = _create_script()
    missing.add_query(_no_rows_catalog())
    var body = _Body(mode=DATABASE_WRITE_APPEND_OR_CREATE)
    var log = run_fake_postgres(missing^, body)
    assert_equal(body.error, "")
    assert_equal(
        _statements(log), _lines(_BEGIN, _CATALOG, _CREATE, _COPY, _COMMIT)
    )
    var existing = _script()
    existing.add_query(_existing_catalog())
    existing.add_copy_in(FakePgCopyIn(String(_COPY), 2))
    var more = _Body(mode=DATABASE_WRITE_APPEND_OR_CREATE)
    var second = run_fake_postgres(existing^, more)
    assert_equal(more.error, "")
    assert_equal(more.written, 2)
    assert_equal(_statements(second), _lines(_BEGIN, _CATALOG, _COPY, _COMMIT))
    assert_equal(len(second.copied_rows(0)), 2)


def test_pg_write_modes_delete_rows_empties_an_existing_table() raises:
    var existing = _script()
    existing.add_query(_existing_catalog())
    existing.add_query(FakePgQuery.command(String(_DELETE), String("DELETE 3")))
    existing.add_copy_in(FakePgCopyIn(String(_COPY), 2))
    var body = _Body(mode=DATABASE_WRITE_DELETE_ROWS_OR_CREATE)
    var log = run_fake_postgres(existing^, body)
    assert_equal(body.error, "")
    assert_equal(
        _statements(log), _lines(_BEGIN, _CATALOG, _DELETE, _COPY, _COMMIT)
    )
    var missing = _create_script()
    missing.add_query(_no_rows_catalog())
    var created = _Body(mode=DATABASE_WRITE_DELETE_ROWS_OR_CREATE)
    var second = run_fake_postgres(missing^, created)
    assert_equal(created.error, "")
    assert_equal(
        _statements(second), _lines(_BEGIN, _CATALOG, _CREATE, _COPY, _COMMIT)
    )


def _refused_append(var catalog: FakePgQuery) raises -> String:
    """The statements and the refusal of an append to a table `catalog`
    describes."""
    var s = _script()
    s.add_query(catalog^)
    var body = _Body(mode=DATABASE_WRITE_APPEND_OR_CREATE)
    var log = run_fake_postgres(s^, body)
    assert_equal(_statements(log), _lines(_BEGIN, _CATALOG, _ROLLBACK))
    return body.error + String("|") + _where(body.port)


def test_pg_write_modes_a_frame_that_does_not_fit_is_refused_before_any_row() raises:
    var lacking = _refused_append(
        _catalog([String("id")], [String("20")], [False])
    ).split("|")
    assert_equal(
        String(lacking[0]),
        "DATABASE_COLUMN_MISMATCH: write "
        + String(lacking[1])
        + " table=public.t column=name tls=require: the table has no such"
        " column",
    )
    var required = _refused_append(
        _catalog(
            [String("id"), String("name"), String("extra")],
            [String("20"), String("25"), String("20")],
            [False, False, True],
        )
    ).split("|")
    assert_equal(
        String(required[0]),
        "DATABASE_COLUMN_MISMATCH: write "
        + String(required[1])
        + " table=public.t column=extra tls=require: the column is NOT NULL"
        " without a default and the frame does not give it",
    )
    var cast = _refused_append(
        _catalog(
            [String("id"), String("name")],
            [String("16"), String("25")],
            [False, False],
        )
    ).split("|")
    assert_equal(
        String(cast[0]),
        "DATABASE_CAST_FAILED: write "
        + String(cast[1])
        + " table=public.t column=id tls=require: komira does not cast "
        + String(ArrowType.INT64)
        + " to boolean",
    )
    var unknown = _refused_append(
        _catalog(
            [String("id"), String("name")],
            [String("20"), String("600")],
            [False, False],
        )
    ).split("|")
    assert_equal(
        String(unknown[0]),
        "DATABASE_CAST_FAILED: write "
        + String(unknown[1])
        + " table=public.t column=name tls=require: komira does not cast "
        + String(ArrowType.STRING)
        + " to 'point'",
    )


def test_pg_write_modes_server_refusals_are_mapped_by_sqlstate() raises:
    # 42501 on the CREATE.
    var s = _script()
    s.add_query(FakePgQuery.error(String(_CREATE), String("42501")))
    var body = _Body()
    var log = run_fake_postgres(s^, body)
    assert_equal(
        body.error,
        "DATABASE_PRIVILEGE_DENIED: write "
        + _where(body.port)
        + " table=public.t sqlstate=42501 tls=require: the server refused the"
        " privilege the write needs",
    )
    assert_equal(_statements(log), _lines(_BEGIN, _CREATE, _ROLLBACK))
    # 42501 on the catalog statement.
    var cat = _script()
    cat.add_query(FakePgQuery.error(String(_CATALOG), String("42501")))
    var catalog_body = _Body(mode=DATABASE_WRITE_APPEND_OR_CREATE)
    var catalog_log = run_fake_postgres(cat^, catalog_body)
    assert_equal(
        catalog_body.error,
        "DATABASE_PRIVILEGE_DENIED: write "
        + _where(catalog_body.port)
        + " table=public.t sqlstate=42501 tls=require: the server refused the"
        " privilege the write needs",
    )
    assert_equal(_statements(catalog_log), _lines(_BEGIN, _CATALOG, _ROLLBACK))
    # A COPY the server refuses to start.
    var c = _script()
    c.add_query(FakePgQuery.command(String(_CREATE), String("CREATE TABLE")))
    c.add_copy_in(FakePgCopyIn.refuse(String(_COPY), String("42501")))
    var refused = _Body()
    var refused_log = run_fake_postgres(c^, refused)
    assert_equal(
        refused.error,
        "DATABASE_PRIVILEGE_DENIED: write "
        + _where(refused.port)
        + " table=public.t sqlstate=42501 tls=require: the server refused the"
        " privilege the write needs",
    )
    assert_equal(
        _statements(refused_log), _lines(_BEGIN, _CREATE, _COPY, _ROLLBACK)
    )
    # Class 22 when the COPY ends.
    var v = _script()
    v.add_query(FakePgQuery.command(String(_CREATE), String("CREATE TABLE")))
    v.add_copy_in(
        FakePgCopyIn.fail_at(
            String(_COPY), 2, 1, String("22003"), String(""), String("id")
        )
    )
    var value = _Body()
    var value_log = run_fake_postgres(v^, value)
    assert_equal(
        value.error,
        "DATABASE_CAST_FAILED: write "
        + _where(value.port)
        + " table=public.t column=id sqlstate=22003 tls=require: the server"
        " refused a value of the frame",
    )
    assert_equal(
        _statements(value_log), _lines(_BEGIN, _CREATE, _COPY, _ROLLBACK)
    )
    # Any other SQLSTATE, on the CREATE and on BEGIN.
    var o = _script()
    o.add_query(FakePgQuery.error(String(_CREATE), String("53100")))
    var other = _Body()
    _ = run_fake_postgres(o^, other)
    assert_equal(
        other.error,
        "DATABASE_SERVER_ERROR: write "
        + _where(other.port)
        + " table=public.t sqlstate=53100 tls=require: the server refused the"
        " statement",
    )
    var begin = _Body()
    var begin_log = run_fake_postgres(
        _create_script(begin_sqlstate=String("25006")), begin
    )
    assert_equal(
        begin.error,
        "DATABASE_SERVER_ERROR: write "
        + _where(begin.port)
        + " table=public.t sqlstate=25006 tls=require: the server refused the"
        " statement",
    )
    assert_equal(_statements(begin_log), _lines(_BEGIN))


def test_pg_write_modes_an_empty_schema_is_the_search_path() raises:
    var s = _script()
    s.add_query(
        FakePgQuery.command(
            String('CREATE TABLE "t" ("id" bigint, "name" text)'),
            String("CREATE TABLE"),
        )
    )
    s.add_copy_in(
        FakePgCopyIn(
            String('COPY "t" ("id", "name") FROM STDIN (FORMAT binary)'), 2
        )
    )
    var body = _Body(schema="")
    var log = run_fake_postgres(s^, body)
    assert_equal(body.error, "")
    assert_equal(
        _statements(log),
        _lines(
            _BEGIN,
            'CREATE TABLE "t" ("id" bigint, "name" text)',
            'COPY "t" ("id", "name") FROM STDIN (FORMAT binary)',
            _COMMIT,
        ),
    )
    var e = _script()
    e.add_query(
        FakePgQuery.error(
            String('CREATE TABLE "t" ("id" bigint, "name" text)'),
            String("42P07"),
        )
    )
    var exists = _Body(schema="")
    _ = run_fake_postgres(e^, exists)
    assert_equal(
        exists.error,
        "DATABASE_TABLE_EXISTS: write "
        + _where(exists.port)
        + " table=t sqlstate=42P07 tls=require: the table already exists",
    )


def _repeat(c: String, n: Int) -> String:
    var out = String("")
    for _ in range(n):
        out += c
    return out^


def _with_nul() -> String:
    var b = List[UInt8]()
    b.append(UInt8(97))
    b.append(UInt8(0))
    b.append(UInt8(98))
    return String(unsafe_from_utf8=b)


def _begin_refused(
    schema: String, table: String, frame: Schema, mode: Int = DATABASE_WRITE_CREATE
) -> String:
    """The refusal of a begin whose login source holds no value: a begin that
    got as far as the login would say CREDENTIAL_UNBOUND."""
    var target = PostgresWriteTarget(
        String("127.0.0.1"),
        UInt16(1),
        String("crm"),
        PgTlsMode.require(),
        schema,
        table,
        String(_CRED),
    )
    var logins = StaticPgLogins(String("other"), String(_USER), String(_PASSWORD))
    try:
        _ = PostgresTableWriter[StaticPgLogins, _RT].begin(
            logins, target, mode, frame, _reactor()
        )
    except e:
        return String(e)
    return String("")


def test_pg_write_modes_location_refusals_need_no_connection() raises:
    var head = String("DATABASE_LOCATION_REFUSED: write postgres://127.0.0.1:1/crm")
    var tail = String(" tls=require: ")
    var frame = _schema()
    assert_equal(
        _begin_refused("public", "", frame), head + tail + "the table name is empty"
    )
    assert_equal(
        _begin_refused("public", _with_nul(), frame),
        head + tail + "the table name holds a NUL byte",
    )
    var cut = String(" bytes, where Postgres cuts an identifier")
    assert_equal(
        _begin_refused("public", _repeat("a", 64), frame),
        head + tail + "the table name is longer than 63" + cut,
    )
    assert_equal(
        _begin_refused("public", _repeat("a", 63), frame).startswith("DATABASE_LOCATION_REFUSED"),
        False,
    )
    assert_equal(
        _begin_refused(_with_nul(), "t", frame),
        head + tail + "the schema name holds a NUL byte",
    )
    assert_equal(
        _begin_refused(_repeat("s", 64), "t", frame),
        head + tail + "the schema name is longer than 63" + cut,
    )
    var table = String(" table=public.t")
    assert_equal(
        _begin_refused("public", "t", Schema()),
        head + table + tail + "the frame has no columns",
    )
    var twice = SchemaBuilder()
    twice.add_field(Field(String("id"), ArrowType.INT64, True))
    twice.add_field(Field(String("id"), ArrowType.STRING, True))
    assert_equal(
        _begin_refused("public", "t", twice.build()),
        head + table + " column=id" + tail + "the frame has two columns of this name",
    )
    var blank = SchemaBuilder()
    blank.add_field(Field(String("id"), ArrowType.INT64, True))
    blank.add_field(Field(String(""), ArrowType.INT64, True))
    assert_equal(
        _begin_refused("public", "t", blank.build()),
        head + tail + "the name of column 2 of the frame is empty",
    )
    var holding = SchemaBuilder()
    holding.add_field(Field(_with_nul(), ArrowType.INT64, True))
    assert_equal(
        _begin_refused("public", "t", holding.build()),
        head + tail + "the name of column 1 of the frame holds a NUL byte",
    )
    assert_equal(
        _begin_refused("public", "t", frame, 9),
        "PostgresTableWriter: mode must be one of the DATABASE_WRITE_*"
        " constants, got 9",
    )
    assert_equal(
        _begin_refused("public", "t", frame, 0),
        "PostgresTableWriter: mode must be one of the DATABASE_WRITE_*"
        " constants, got 0",
    )
    assert_equal(
        _begin_refused("public", "t", frame),
        "CREDENTIAL_UNBOUND: credential="
        + String(_CRED)
        + " has no sealed value on this session",
    )


def test_pg_write_modes_the_refusal_mapping() raises:
    var target = PostgresWriteTarget(
        String("db.example.com"),
        UInt16(5432),
        String("crm"),
        PgTlsMode.require(),
        String("public"),
        String("t"),
        String(_CRED),
    )
    var head = String("write postgres://db.example.com:5432/crm")
    assert_equal(
        String(_write_refusal(String("PgError[transport]: reset"), target)),
        "DATABASE_TRANSPORT: " + head + " tls=require",
    )
    assert_equal(
        String(_write_refusal(String("connection reset"), target)),
        "DATABASE_TRANSPORT: " + head + " tls=require",
    )
    var named = String(
        "DATABASE_TLS_REQUIRED: connect postgres://db.example.com:5432/crm"
        " sqlstate=08P01 tls=require"
    )
    assert_equal(String(_write_refusal(named, target)), named)
    assert_equal(
        String(
            _write_refusal(
                String("PgError[ERROR 23505] constraint=t_pkey column=id"),
                target,
            )
        ),
        "DATABASE_CONSTRAINT_VIOLATED: "
        + head
        + " table=public.t column=id sqlstate=23505 tls=require: a row"
        " violates constraint t_pkey",
    )
    assert_equal(
        String(_write_refusal(String("PgError[ERROR 23514] constraint=chk"), target)),
        "DATABASE_CONSTRAINT_VIOLATED: "
        + head
        + " table=public.t sqlstate=23514 tls=require: a row violates"
        " constraint chk",
    )
    assert_equal(
        String(_write_refusal(String("PgError[ERROR 23502]"), target)),
        "DATABASE_CONSTRAINT_VIOLATED: "
        + head
        + " table=public.t sqlstate=23502 tls=require: a row violates a"
        " constraint",
    )
    assert_equal(
        String(_write_refusal(String("PgError[ERROR 42P07]"), target)),
        "DATABASE_TABLE_EXISTS: "
        + head
        + " table=public.t sqlstate=42P07 tls=require: the table already"
        " exists",
    )
    assert_equal(
        String(_write_refusal(String("PgError[ERROR 22P02] column=n"), target)),
        "DATABASE_CAST_FAILED: "
        + head
        + " table=public.t column=n sqlstate=22P02 tls=require: the server"
        " refused a value of the frame",
    )
    assert_equal(
        String(_write_refusal(String("PgError[FATAL 57P01]"), target)),
        "DATABASE_SERVER_ERROR: "
        + head
        + " table=public.t sqlstate=57P01 tls=require: the server refused the"
        " statement",
    )


def test_pg_write_sql_texts() raises:
    assert_equal(pg_write_table_name("public", "t"), '"public"."t"')
    assert_equal(pg_write_table_name("", "t"), '"t"')
    assert_equal(pg_write_table_name('a"b', 'c"d'), '"a""b"."c""d"')
    var columns = List[PgWriteColumn]()
    columns.append(pg_write_column("id", ArrowType.INT64, False, 0, 0).value().copy())
    columns.append(pg_write_column('we"ird', ArrowType.DECIMAL128, False, 20, 3).value().copy())
    assert_equal(
        pg_create_table_sql("s", "t", columns),
        'CREATE TABLE "s"."t" ("id" bigint, "we""ird" numeric(20,3))',
    )
    assert_equal(pg_drop_table_sql("s", "t"), 'DROP TABLE IF EXISTS "s"."t"')
    assert_equal(pg_delete_rows_sql("s", "t"), 'DELETE FROM "s"."t"')
    assert_equal(
        pg_copy_in_sql("s", "t", [String("a"), String('b"c')]),
        'COPY "s"."t" ("a", "b""c") FROM STDIN (FORMAT binary)',
    )
    assert_equal(pg_table_columns_sql("public", "t"), String(_CATALOG))
    assert_equal(
        pg_table_columns_sql("s'x", "t\\y"),
        "SELECT a.attname::text, a.atttypid::text, (a.attnotnull AND NOT"
        " a.atthasdef)::text FROM pg_catalog.pg_attribute a WHERE a.attrelid ="
        " to_regclass(E'\"s''x\".\"t\\\\y\"') AND a.attnum > 0 AND NOT"
        " a.attisdropped ORDER BY a.attnum",
    )


def test_pg_write_target_location() raises:
    var with_schema = PostgresWriteTarget(
        String("db.example.com"),
        UInt16(5432),
        String("crm"),
        PgTlsMode.require(),
        String("public"),
        String("t"),
        String(_CRED),
    )
    assert_equal(
        with_schema.location(),
        "postgres://db.example.com:5432/crm table=public.t",
    )
    var bare = PostgresWriteTarget(
        String("db.example.com"),
        UInt16(5432),
        String("crm"),
        PgTlsMode.verify_full(),
        String(""),
        String("t"),
        String(_CRED),
    )
    assert_equal(bare.location(), "postgres://db.example.com:5432/crm table=t")
    assert_equal(
        String(bare.site().message("DATABASE_X", "write")),
        "DATABASE_X: write postgres://db.example.com:5432/crm",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
