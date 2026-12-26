"""The fake Postgres server, connections at the same time and scripted simple
queries (komira_test_fake_postgres): the same fake and the real client path as
test_fake_postgres.mojo.

What each test holds:

 1. Two clients connected at the same time are both served, in the order the
    queries ran; the log's `position` and `connection_of` follow that order.
 2. A scripted `FakePgQuery` answers a simple Query with text rows and a
    NULL, an ErrorResponse, or a bare CommandComplete after which the
    session goes on; `position` and `connection_of` say -1 for a statement
    never sent.
 3. `FakePgParse.hang_up` closes the connection with no answer, so the
    client's error is not a server's ErrorResponse; `commit_connection`
    refuses the COMMIT of that connection alone; `refuse_login_connection`
    refuses that connection's right password alone; a script of no
    connections serves none.
"""

from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime

from db_postgres.wire.connection import PgConfig, PgConnection
from db_postgres.wire.pg_config import PgTlsMode
from db_postgres.wire.pg_copy_op import pg_describe_columns
from db_postgres.wire.pg_types import PgRows

from komira_test_fake_postgres import (
    FakePgClient,
    FakePgColumn,
    FakePgLog,
    FakePgParse,
    FakePgQuery,
    FakePgScript,
    run_fake_postgres,
)

comptime BRT = BlockingRuntime[NoopSink]

comptime SELECT_T = 'SELECT * FROM "public"."t"'


def _t_script(connections: Int = 1) -> FakePgScript:
    var script = FakePgScript(
        "komira", "s3cret", "crm", tls_accept=True, connections=connections
    )
    var cols = List[FakePgColumn]()
    cols.append(FakePgColumn("id", 20))
    script.add_parse(FakePgParse.with_columns(String(SELECT_T), cols^))
    return script^


# =============================================================================
# 1. Connections at the same time, and the log's order
# =============================================================================
def _q_config(port: UInt16) -> PgConfig:
    var cfg = PgConfig(
        String("127.0.0.1"),
        port,
        String("komira"),
        String("s3cret"),
        String("crm"),
    )
    cfg.tls = PgTlsMode.require()
    return cfg^


def _row_texts(rows: PgRows) raises -> List[String]:
    """The column names joined by `,`, then each row's values joined by `|`
    (`NULL` for a NULL)."""
    var out = List[String]()
    var names = String("")
    for c in range(rows.column_count()):
        if c > 0:
            names += ","
        names += rows.column_name(c)
    out.append(names^)
    for r in range(rows.__len__()):
        var line = String("")
        for c in range(rows.column_count()):
            if c > 0:
                line += "|"
            var v = rows.row(r).get_opt_text(c)
            line += v.value() if v else String("NULL")
        out.append(line^)
    return out^


struct _Pair(FakePgClient):
    """Connects twice before it sends anything, queries the second connection
    and then the first."""

    var seen: List[String]
    var error: String

    def __init__(out self):
        self.seen = List[String]()
        self.error = String("")

    def run(mut self, port: UInt16) raises:
        var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        try:
            var a = PgConnection.connect[BRT](reactor, _q_config(port))
            var b = PgConnection.connect[BRT](reactor, _q_config(port))
            var from_b = _row_texts(b.query[BRT](reactor, String("SELECT 'b'")))
            var from_a = _row_texts(a.query[BRT](reactor, String("SELECT 'a'")))
            for line in from_b:
                self.seen.append("b: " + line)
            for line in from_a:
                self.seen.append("a: " + line)
            a.close()
            b.close()
        except e:
            self.error = String(e)


def _one_row(var sql: String, var value: String) -> FakePgQuery:
    var names = List[String]()
    names.append(String("v"))
    var q = FakePgQuery(sql^, names^)
    var row = List[Optional[String]]()
    row.append(Optional[String](value^))
    q.add_row(row^)
    return q^


def test_two_clients_connected_at_once_are_both_served() raises:
    var script = _t_script(connections=2)
    script.add_query(_one_row(String("SELECT 'a'"), String("from a")))
    script.add_query(_one_row(String("SELECT 'b'"), String("from b")))
    var body = _Pair()
    var log = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    assert_equal(len(body.seen), 4)
    assert_equal(body.seen[0], "b: v")
    assert_equal(body.seen[1], "b: from b")
    assert_equal(body.seen[2], "a: v")
    assert_equal(body.seen[3], "a: from a")
    assert_equal(log.connections(), 2)
    assert_true(log.ready(0))
    assert_true(log.ready(1))
    # The client connected A first and queried B first.
    assert_equal(log.connection_of(String("SELECT 'a'")), 0)
    assert_equal(log.connection_of(String("SELECT 'b'")), 1)
    assert_equal(log.position(1, String("SELECT 'b'")), 0)
    assert_equal(log.position(0, String("SELECT 'a'")), 1)
    assert_equal(log.position(0, String("SELECT 'b'")), -1)
    print("  ok: two clients connected at once are both served, in the order of their queries")


# =============================================================================
# 2. FakePgQuery
# =============================================================================
struct _Queries(FakePgClient):
    """Connects once, then runs each statement with `query` (or `execute`),
    keeping the rows, the affected count or the error text of each."""

    var sqls: List[String]
    var execute: Bool
    var seen: List[String]
    var error: String

    def __init__(out self, var sqls: List[String], execute: Bool = False):
        self.sqls = sqls^
        self.execute = execute
        self.seen = List[String]()
        self.error = String("")

    def run(mut self, port: UInt16) raises:
        var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        try:
            var conn = PgConnection.connect[BRT](reactor, _q_config(port))
            for sql in self.sqls:
                try:
                    if self.execute:
                        var n = conn.execute[BRT](reactor, sql)
                        self.seen.append(sql + " -> " + String(Int(n)))
                    else:
                        var lines = _row_texts(conn.query[BRT](reactor, sql))
                        for line in lines:
                            self.seen.append(sql + " -> " + line)
                except e:
                    self.seen.append(sql + " -> " + String(e))
            conn.close()
        except e:
            self.error = String(e)


def test_a_query_answers_text_rows_and_a_null() raises:
    var script = _t_script()
    var names = List[String]()
    names.append(String("relkind"))
    names.append(String("relpages"))
    var q = FakePgQuery(String("SELECT relkind, relpages"), names^)
    var first = List[Optional[String]]()
    first.append(Optional[String]("r"))
    first.append(Optional[String]("2500"))
    q.add_row(first^)
    var second = List[Optional[String]]()
    second.append(Optional[String]("v"))
    second.append(Optional[String]())
    q.add_row(second^)
    script.add_query(q^)
    var empty_names = List[String]()
    empty_names.append(String("n"))
    script.add_query(FakePgQuery(String("SELECT n WHERE false"), empty_names^))
    var sqls = List[String]()
    sqls.append(String("SELECT relkind, relpages"))
    sqls.append(String("SELECT n WHERE false"))
    var body = _Queries(sqls^)
    var log = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    assert_equal(len(body.seen), 4)
    assert_equal(body.seen[0], "SELECT relkind, relpages -> relkind,relpages")
    assert_equal(body.seen[1], "SELECT relkind, relpages -> r|2500")
    assert_equal(body.seen[2], "SELECT relkind, relpages -> v|NULL")
    assert_equal(body.seen[3], "SELECT n WHERE false -> n")
    var sql = log.statements(0)
    assert_equal(len(sql), 2)
    assert_equal(sql[0], "SELECT relkind, relpages")
    assert_equal(sql[1], "SELECT n WHERE false")
    print("  ok: a FakePgQuery answers text rows and a NULL, and a query with no rows")


def test_a_query_error_is_an_error_response() raises:
    var script = _t_script()
    script.add_query(
        FakePgQuery.error(String("SET TRANSACTION SNAPSHOT 'x'"), String("22023"))
    )
    var sqls = List[String]()
    sqls.append(String("SET TRANSACTION SNAPSHOT 'x'"))
    var body = _Queries(sqls^, execute=True)
    var log = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    assert_equal(len(body.seen), 1)
    assert_equal(
        body.seen[0],
        "SET TRANSACTION SNAPSHOT 'x' -> PgError[ERROR 22023]: scripted",
    )
    assert_equal(len(log.statements(0)), 1)
    print("  ok: a FakePgQuery error reaches the client as its SQLSTATE")


def test_a_query_command_completes_and_the_session_goes_on() raises:
    var script = _t_script()
    script.add_query(
        FakePgQuery.command(
            String("SET TRANSACTION SNAPSHOT '00000003-0000001B-1'"), String("SET")
        )
    )
    script.add_query(_one_row(String("SELECT 1"), String("1")))
    var sqls = List[String]()
    sqls.append(String("SET TRANSACTION SNAPSHOT '00000003-0000001B-1'"))
    sqls.append(String("SELECT 1"))
    sqls.append(String("SELECT 2"))
    var body = _Queries(sqls^, execute=True)
    var log = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    assert_equal(len(body.seen), 3)
    assert_equal(
        body.seen[0], "SET TRANSACTION SNAPSHOT '00000003-0000001B-1' -> 0"
    )
    assert_equal(body.seen[1], "SELECT 1 -> 1")
    assert_equal(
        body.seen[2],
        "SELECT 2 -> PgError[ERROR 42601]: a statement the fake does not hold",
    )
    assert_equal(len(log.statements(0)), 3)
    print("  ok: a FakePgQuery command completes with its tag and the session goes on")


def test_position_and_connection_of_say_minus_one_for_what_was_never_sent() raises:
    var log = FakePgLog()
    assert_equal(log.position(0, String("SELECT 1")), -1)
    assert_equal(log.connection_of(String("SELECT 1")), -1)
    var index = log.open_connection()
    log.record_sql(index, String("SELECT 1"))
    assert_equal(log.position(index, String("SELECT 1")), 0)
    assert_equal(log.position(index + 1, String("SELECT 1")), -1)
    assert_equal(log.position(index, String("SELECT 2")), -1)
    assert_equal(log.connection_of(String("SELECT 2")), -1)
    print("  ok: position and connection_of say -1 for what was never sent")


# =============================================================================
# 3. A hang-up, one connection's COMMIT, and no connection
# =============================================================================
struct _Describe(FakePgClient):
    """Connects once and describes `sql`, keeping the error text."""

    var sql: String
    var error: String

    def __init__(out self, var sql: String):
        self.sql = sql^
        self.error = String("")

    def run(mut self, port: UInt16) raises:
        var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        var conn = PgConnection.connect[BRT](reactor, _q_config(port))
        try:
            _ = pg_describe_columns[BRT](conn, reactor, self.sql)
        except e:
            self.error = String(e)
        conn.close()


def test_a_hang_up_closes_the_connection_with_no_answer() raises:
    var script = _t_script()
    script.add_parse(FakePgParse.hang_up(String("SELECT gone")))
    var body = _Describe(String("SELECT gone"))
    var log = run_fake_postgres(script^, body)
    assert_true(body.error != "")
    assert_true(not body.error.startswith("PgError["))
    assert_equal(len(log.statements(0)), 1)
    assert_equal(log.statements(0)[0], "SELECT gone")
    print("  ok: a hang-up closes the connection with no answer")


struct _Commits(FakePgClient):
    """Connects twice, one after the other, and COMMITs on each, keeping the
    answer of each."""

    var seen: List[String]

    def __init__(out self):
        self.seen = List[String]()

    def run(mut self, port: UInt16) raises:
        var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        for _ in range(2):
            var conn = PgConnection.connect[BRT](reactor, _q_config(port))
            try:
                var n = conn.execute[BRT](reactor, String("COMMIT"))
                self.seen.append(String(Int(n)))
            except e:
                self.seen.append(String(e))
            conn.close()


def test_commit_connection_refuses_the_commit_of_that_connection_alone() raises:
    var script = FakePgScript(
        "komira",
        "s3cret",
        "crm",
        tls_accept=True,
        connections=2,
        commit_sqlstate="40001",
        commit_connection=1,
    )
    var body = _Commits()
    var log = run_fake_postgres(script^, body)
    assert_equal(len(body.seen), 2)
    assert_equal(body.seen[0], "0")
    assert_equal(body.seen[1], "PgError[ERROR 40001]: scripted")
    assert_equal(log.connections(), 2)
    print("  ok: commit_connection refuses the COMMIT of that connection alone")


struct _Connects(FakePgClient):
    """Connects twice, one after the other, keeping "ok" or the error of
    each."""

    var seen: List[String]

    def __init__(out self):
        self.seen = List[String]()

    def run(mut self, port: UInt16) raises:
        var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        for _ in range(2):
            try:
                var conn = PgConnection.connect[BRT](reactor, _q_config(port))
                self.seen.append(String("ok"))
                conn.close()
            except e:
                self.seen.append(String(e))


def test_refuse_login_connection_refuses_that_connections_login_alone() raises:
    var script = FakePgScript(
        "komira",
        "s3cret",
        "crm",
        tls_accept=True,
        connections=2,
        refuse_login_connection=1,
    )
    var body = _Connects()
    var log = run_fake_postgres(script^, body)
    assert_equal(len(body.seen), 2)
    assert_equal(body.seen[0], "ok")
    assert_equal(
        body.seen[1], "PgError[FATAL 28P01]: password authentication failed"
    )
    assert_true(log.ready(0))
    assert_true(not log.ready(1))
    print("  ok: refuse_login_connection refuses that connection's login alone")


struct _Nothing(FakePgClient):
    """Connects to nothing."""

    var ran: Bool

    def __init__(out self):
        self.ran = False

    def run(mut self, port: UInt16) raises:
        self.ran = True


def test_a_script_of_no_connections_serves_none() raises:
    var script = _t_script(connections=0)
    var body = _Nothing()
    var log = run_fake_postgres(script^, body)
    assert_true(body.ran)
    assert_equal(log.connections(), 0)
    print("  ok: a script of no connections serves none")


def main() raises:
    print("== komira_test_fake_postgres, concurrent and queries ==")
    test_two_clients_connected_at_once_are_both_served()
    test_a_query_answers_text_rows_and_a_null()
    test_a_query_error_is_an_error_response()
    test_a_query_command_completes_and_the_session_goes_on()
    test_position_and_connection_of_say_minus_one_for_what_was_never_sent()
    test_a_hang_up_closes_the_connection_with_no_answer()
    test_commit_connection_refuses_the_commit_of_that_connection_alone()
    test_refuse_login_connection_refuses_that_connections_login_alone()
    test_a_script_of_no_connections_serves_none()
    print("== PASSED ==")
