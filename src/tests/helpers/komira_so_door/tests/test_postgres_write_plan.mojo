# komira_plan_stream over an envelope whose target is a table of a Postgres
# server: what libkomira does with a `DataFrame.to_sql` plan given a
# `postgresql://` connection.
#
# Every plan reads a SQLite source table made in this run's scratch directory
# and carries a Postgres target built by `plan_to_bytes_with_database_target`
# that names a credential, never a user or a password. The server is the fake
# Postgres (loopback, port 0, TLS in `require` mode); the session on the
# published libkomira seals a `Password` credential under the name the plan
# holds (komira_credential_add, komira_credential_set and
# komira_credential_seal), so the login the write makes is the session's own.
# A refusal is status -3, and its message is komira_last_error's.
#
# What each test proves, each through libkomira:
#   * test_a_postgres_target_writes_the_rows_and_answers_the_count: three rows
#     are written to a new table and the answer is the one-row `Count` 3; the
#     fake's log holds BEGIN, the CREATE TABLE, the COPY and COMMIT on one
#     connection, logged in as the sealed user, and the tuples it received
#     are the three rows. Catches a plan whose Postgres target is written as
#     a SQLite file, a login that is not the session's credential, and a
#     write that does not answer the rows it sent.
#   * test_a_refused_row_leaves_a_rollback_and_a_message_without_the_value: the
#     server refuses the second row (a NOT NULL violation naming a constraint
#     and a column); the refusal is status -3 at step `execute` with code
#     `DATABASE_CONSTRAINT_VIOLATED` and the message `execute:
#     DATABASE_CONSTRAINT_VIOLATED: ...` naming the table, the column and the
#     sqlstate, holding neither the row's marker value, the server's own text,
#     the password nor the user, and the log ends in ROLLBACK with no COMMIT.
#     Catches a failed write that is committed and a message that quotes a
#     value.
#   * test_the_plan_bytes_hold_the_credential_name_and_no_password: the bytes
#     of the plan hold the credential's name and neither the password nor the
#     user. Catches a plan that carries a secret.
#   * test_an_unsealed_credential_refuses_before_any_connection: a plan naming
#     a credential the session has not sealed is refused with status -3 at
#     step `execute` with code `CREDENTIAL_UNBOUND`, its message naming the
#     credential, with no connection made and no password in the text.
#     Catches a write that connects before it has a login.
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.table import Table
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue
from db_source_postgres.postgres_write_sql import (
    pg_copy_in_sql,
    pg_create_table_sql,
)
from db_source_postgres.postgres_write_types import (
    PgWriteColumn,
    pg_write_column,
)
from db_source_sqlite.sqlite_scan_binding import sqlite_table_binding
from db_sqlite import SqliteDatabase
from komira_so_door import SoRefusal
from komira_so_session import KOMIRA_BIND_SESSION, SoSession
from komira_test_fake_postgres import (
    FakePgClient,
    FakePgCopyIn,
    FakePgQuery,
    FakePgRow,
    FakePgScript,
    FakePgValue,
    run_fake_postgres,
)
from plan_ir.logical_plan import LogicalPlan
from plan_wire import (
    DATABASE_TLS_REQUIRE,
    DATABASE_WRITE_CREATE,
    DatabaseTableTarget,
    plan_to_bytes_with_database_target,
)
from runtime_paths import test_tmpdir
from scan_source.source_variant import SourceVariant

# The values of src/so/abi/komira.tsv.
comptime KOMIRA_CRED_PASSWORD: Int32 = 9
comptime KOMIRA_FIELD_USER: Int32 = 14
comptime KOMIRA_FIELD_PASSWORD: Int32 = 15
comptime KOMIRA_STEP_EXECUTE = 5
# KOMIRA_ERR_ENGINE: the status of a refused plan.
comptime KOMIRA_ERR_ENGINE = -3

comptime RT = BlockingRuntime[NoopSink]
comptime _CRED = "uri.3f9a0c1d2b7e4a51"
comptime _USER = "user-marker-4b8e"
comptime _PASSWORD = "pw-marker-7c1e"
comptime _MARKER = "row-marker-5d2a"
comptime _BEGIN = "BEGIN"
comptime _COMMIT = "COMMIT"
comptime _ROLLBACK = "ROLLBACK"


def _schema() raises -> Schema:
    """The columns `a` (INT64) and `b` (STRING), both nullable."""
    var sb = SchemaBuilder()
    sb.add_field(Field(String("a"), ArrowType.INT64, True))
    sb.add_field(Field(String("b"), ArrowType.STRING, True))
    return sb.build()


def _scan(path: String, table: String) raises -> LogicalPlan:
    var binding = sqlite_table_binding(path, table, _schema())
    return LogicalPlan.scan_from_source(
        SourceVariant.from_binding(binding^), _schema(), None
    )


def _source(name: String, rows: Int, marker_at: Int) raises -> String:
    """A SQLite file `name` in the scratch directory whose table `src` holds
    `rows` rows (a = 1 ..= rows, b = 'v<a>'), the `b` of row `marker_at` the
    marker."""
    var path = test_tmpdir() + "/" + name
    var stmts = List[String]()
    stmts.append(String("CREATE TABLE src (a INTEGER, b TEXT)"))
    stmts.append(
        String(
            "WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM c"
            " WHERE i < "
        )
        + String(rows)
        + String(") INSERT INTO src SELECT i, CASE WHEN i = ")
        + String(marker_at)
        + String(" THEN '")
        + String(_MARKER)
        + String("' ELSE 'v' || i END FROM c")
    )
    var rt = RT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var db = SqliteDatabase(path)
    for i in range(len(stmts)):
        _ = db.execute[RT](reactor, stmts[i], List[DbValue]())
    return path


def _columns() raises -> List[PgWriteColumn]:
    """What the writer maps the source's two columns to."""
    var columns = List[PgWriteColumn]()
    columns.append(
        pg_write_column(String("a"), ArrowType.INT64, False, 0, 0).value().copy()
    )
    columns.append(
        pg_write_column(String("b"), ArrowType.STRING, False, 0, 0).value().copy()
    )
    return columns^


def _names() -> List[String]:
    var names = List[String]()
    names.append(String("a"))
    names.append(String("b"))
    return names^


def _script() raises -> FakePgScript:
    var script = FakePgScript(
        String(_USER), String(_PASSWORD), String("crm"), connections=1
    )
    script.add_query(
        FakePgQuery.command(
            pg_create_table_sql(String("public"), String("t"), _columns()),
            String("CREATE TABLE"),
        )
    )
    return script^


def _copy_sql() -> String:
    return pg_copy_in_sql(String("public"), String("t"), _names())


def _contains(haystack: List[UInt8], needle: String) -> Bool:
    var n = needle.as_bytes()
    var m = len(n)
    if m == 0 or len(haystack) < m:
        return False
    for i in range(len(haystack) - m + 1):
        var same = True
        for j in range(m):
            if haystack[i + j] != n[j]:
                same = False
                break
        if same:
            return True
    return False


def _plan_bytes(
    source: String, port: UInt16, credential: String
) raises -> List[UInt8]:
    return plan_to_bytes_with_database_target(
        _scan(source, String("src")),
        DatabaseTableTarget.postgres(
            String("127.0.0.1"),
            Int(port),
            String("crm"),
            DATABASE_TLS_REQUIRE,
            String("public"),
            String("t"),
            DATABASE_WRITE_CREATE,
            credential,
        ),
    )


struct _Body(FakePgClient):
    """The client side of a run: a session on libkomira that seals the
    credential (when `seal` is set) and runs the plan the fake's port gives.
    When `refuse` is set the plan is expected to be refused and the refusal is
    kept; otherwise its answer is the `Count`."""

    var source: String
    var credential: String
    var seal: Bool
    var refuse: Bool
    var count: Int64
    var error: String
    var refusal: Optional[SoRefusal]
    var plan: List[UInt8]
    var port: UInt16

    def __init__(
        out self,
        var source: String,
        var credential: String = String(_CRED),
        seal: Bool = True,
        refuse: Bool = False,
    ):
        self.source = source^
        self.credential = credential^
        self.seal = seal
        self.refuse = refuse
        self.count = Int64(-1)
        self.error = String("")
        self.refusal = None
        self.plan = List[UInt8]()
        self.port = UInt16(0)

    def run(mut self, port: UInt16) raises:
        self.port = port
        var s = SoSession.open()
        if self.seal:
            var id = s.credential_add(KOMIRA_CRED_PASSWORD, String(_CRED))
            s.credential_set(id, KOMIRA_FIELD_USER, String(_USER))
            s.credential_set(id, KOMIRA_FIELD_PASSWORD, String(_PASSWORD))
            s.credential_seal(id, KOMIRA_BIND_SESSION)
        self.plan = _plan_bytes(self.source, port, self.credential)
        try:
            if self.refuse:
                self.refusal = Optional(s.door.refusal(self.plan))
            else:
                self.count = _count(s.door.run(self.plan))
        except e:
            self.error = String(e)


def _count(result: Table) raises -> Int64:
    assert_equal(result.num_chunks(), 1)
    assert_equal(result.schema().num_columns(), 1)
    assert_equal(result.schema().field_name(0), String("Count"))
    assert_true(not result.schema().field_nullable(0), "Count is NOT NULL")
    return result.chunk(0).column_at(0).as_primitive[DType.int64]().get(0)


def _tuple(a: Int64, b: String) -> List[UInt8]:
    var row = FakePgRow()
    row.add(FakePgValue.int8(a))
    row.add(FakePgValue.text(b))
    return row.tuple_bytes()


def test_a_postgres_target_writes_the_rows_and_answers_the_count() raises:
    var script = _script()
    script.add_copy_in(FakePgCopyIn(_copy_sql(), 2))
    var body = _Body(_source("pg_write_rows.db", 3, 0))
    var log = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    assert_equal(body.count, Int64(3))
    assert_equal(log.connections(), 1)
    assert_equal(log.user(0), String(_USER))
    assert_true(log.tls(0))
    var sent = log.statements(0)
    assert_equal(len(sent), 4)
    assert_equal(sent[0], String(_BEGIN))
    assert_equal(
        sent[1], pg_create_table_sql(String("public"), String("t"), _columns())
    )
    assert_equal(sent[2], _copy_sql())
    assert_equal(sent[3], String(_COMMIT))
    var rows = log.copied_rows(0)
    assert_equal(len(rows), 3)
    assert_true(rows[0] == _tuple(1, "v1"))
    assert_true(rows[1] == _tuple(2, "v2"))
    assert_true(rows[2] == _tuple(3, "v3"))


def test_a_refused_row_leaves_a_rollback_and_a_message_without_the_value() raises:
    var script = _script()
    script.add_copy_in(
        FakePgCopyIn.fail_at(
            _copy_sql(), 2, 2, String("23502"), String("t_a_not_null"), String("a")
        )
    )
    var body = _Body(_source("pg_write_refused.db", 3, 2), refuse=True)
    var log = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    assert_true(Bool(body.refusal), "a refused write was not refused")
    ref refusal = body.refusal.value()
    assert_equal(refusal.status, KOMIRA_ERR_ENGINE)
    assert_equal(refusal.step, KOMIRA_STEP_EXECUTE)
    assert_equal(refusal.code, String("DATABASE_CONSTRAINT_VIOLATED"))
    assert_equal(
        refusal.message,
        String("execute: DATABASE_CONSTRAINT_VIOLATED: write postgres://127.0.0.1:")
        + String(body.port)
        + "/crm table=public.t column=a sqlstate=23502 tls=require: a row"
        " violates constraint t_a_not_null",
    )
    assert_false(String(_MARKER) in refusal.message)
    assert_false("scripted" in refusal.message)
    assert_false(String(_PASSWORD) in refusal.message)
    assert_false(String(_USER) in refusal.message)
    var sent = log.statements(0)
    assert_equal(sent[0], String(_BEGIN))
    assert_equal(sent[len(sent) - 1], String(_ROLLBACK))
    for i in range(len(sent)):
        assert_true(sent[i] != String(_COMMIT), "a refused write was committed")
    var rows = log.copied_rows(0)
    assert_equal(len(rows), 1)
    assert_true(rows[0] == _tuple(1, "v1"))


def test_the_plan_bytes_hold_the_credential_name_and_no_password() raises:
    var script = _script()
    script.add_copy_in(FakePgCopyIn(_copy_sql(), 2))
    var body = _Body(_source("pg_write_plan_bytes.db", 1, 0))
    _ = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    assert_true(_contains(body.plan, String(_CRED)))
    assert_false(_contains(body.plan, String(_PASSWORD)))
    assert_false(_contains(body.plan, String(_USER)))


def test_an_unsealed_credential_refuses_before_any_connection() raises:
    var script = _script()
    script.add_copy_in(FakePgCopyIn(_copy_sql(), 2))
    var body = _Body(_source("pg_write_unsealed.db", 1, 0), seal=False, refuse=True)
    var log = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    assert_true(Bool(body.refusal), "an unsealed write was not refused")
    ref refusal = body.refusal.value()
    assert_equal(refusal.status, KOMIRA_ERR_ENGINE)
    assert_equal(refusal.step, KOMIRA_STEP_EXECUTE)
    assert_equal(refusal.code, String("CREDENTIAL_UNBOUND"))
    assert_equal(
        refusal.message,
        "execute: CREDENTIAL_UNBOUND: credential="
        + String(_CRED)
        + " has no sealed value on this session",
    )
    assert_false(String(_PASSWORD) in refusal.message)
    assert_equal(log.connections(), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
