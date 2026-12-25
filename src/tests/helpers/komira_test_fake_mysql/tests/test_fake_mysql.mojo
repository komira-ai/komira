"""komira_test_fake_mysql: the fake MySQL server, driven by the real client
(`MysqlConnection`: connect, query, prepare, quit) over TLS on a loopback
port, the client body and the fake on two threads.

What each test holds:

  1. A login with the scripted password over TLS (the fast path, the client
     trusting http_core's test root, host 127.0.0.1) reaches OK; the fake logs
     the user, the database and the TLS session; scripted OK, ERR and
     resultset answers reach the client with their column definitions, values
     and NULLs; an unscripted text is ERR 1064 and logged; the ERR text of the
     fake quotes the user and the password the client sent and the client's
     message holds neither; quit is logged.
  2. A text added twice answers in order and the last answer repeats.
  3. Length-encoded values of 251 bytes and of 65536 bytes arrive whole.
  4. A COM_STMT_PREPARE answers its scripted columns (none, or several), a
     scripted ERR, or ERR 1064 for an unscripted text; every COM_STMT_CLOSE
     is counted; statement ids count from 1 per connection.
  5. The full path (0x01 0x04, the password and a NUL) logs in; an empty
     password logs in on the fast path.
  6. An auth switch to mysql_native_password is refused by the client by name.
  7. A wrong password or a wrong user is ERR 1045 on both paths; a database
     other than the scripted one is ERR 1049.
  8. A greeting without CLIENT_SSL is DATABASE_TLS_REQUIRED and nothing is
     logged but the connection.
  9. A resultset whose closing EOF says more results follow is
     DATABASE_QUERY_NOT_ONE_RESULT; a resultset cut by a close is
     DATABASE_TRANSPORT.
 10. Several connections are served in sequence and logged apart; a client
     that finishes before the scripted number of connections ends the run.
 11. A failure of either side is rethrown, named by side.
 12. The log answers for a connection that never was.
"""

from std.pathlib import Path
from std.testing import (
    TestSuite,
    assert_equal,
    assert_false,
    assert_true,
)

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.reactor.socket_setup import wait_readable
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.tcp_stream import TcpStream

from mysql_wire import (
    MYSQL_COLUMNS,
    MYSQL_CONNECTED,
    MYSQL_DONE,
    MYSQL_ROW,
    MYSQL_WANT_READ,
    MysqlConnection,
    MysqlLocation,
)

from komira_test_fake_mysql import (
    FAKE_MY_AUTH_FAST,
    FAKE_MY_AUTH_FULL,
    FAKE_MY_AUTH_NATIVE,
    FAKE_MY_CHARSET_BINARY,
    FAKE_MY_TLS_ROOT_PATH,
    FAKE_MY_TYPE_LONG,
    FAKE_MY_TYPE_NEWDECIMAL,
    FAKE_MY_TYPE_VAR_STRING,
    FakeMyAnswer,
    FakeMyClient,
    FakeMyColumn,
    FakeMyLog,
    FakeMyRow,
    FakeMyScript,
    run_fake_mysql,
)

comptime BRT = BlockingRuntime[NoopSink]

comptime CRED = "uri.0123456789abcdef"

# What a body does after it connects.
comptime _QUERIES = 0
comptime _REPEATS = 1
comptime _LONG_VALUES = 2
comptime _PREPARES = 3
comptime _CONNECT_ONLY = 4
comptime _MORE_RESULTS = 5
comptime _CUT_ROWS = 6
comptime _TWICE = 7
comptime _RAISES = 8
comptime _RAW_BAD_PACKET = 9
comptime _NOTHING = 10

comptime SELECT_ROWS = "SELECT a, b FROM t"
comptime SELECT_N = "SELECT n"
comptime SELECT_BIG = "SELECT big"
comptime SELECT_MORE = "SELECT more"
comptime SELECT_CUT = "SELECT cut"
comptime SELECT_MISSING = "SELECT * FROM missing"
comptime DO_SET = "SET x = 1"


def _join(lines: List[String]) -> String:
    var out = String("")
    for i in range(len(lines)):
        if i > 0:
            out += "\n"
        out += lines[i]
    return out^


def _wait(conn: MysqlConnection, want: UInt8) raises:
    """Wait until the socket is readable when the poll asked to read; a poll
    that asked to write is called again at once."""
    if want == MYSQL_WANT_READ:
        _ = wait_readable(Int32(-1), conn.fd(), -1)


struct _Body(FakeMyClient):
    """The client side of a test: connects the way a reader does, then does
    what `scenario` says, keeping what it saw for the test to assert."""

    var scenario: Int
    var user: String
    var password: String
    var database: String
    var port: UInt16
    var error: String
    var seen: List[String]

    def __init__(
        out self,
        scenario: Int,
        user: String = "komira",
        password: String = "s3cret",
        database: String = "shop",
    ):
        self.scenario = scenario
        self.user = user
        self.password = password
        self.database = database
        self.port = UInt16(0)
        self.error = String("")
        self.seen = List[String]()

    def location(self) -> String:
        return (
            "mysql://127.0.0.1:" + String(Int(self.port)) + "/" + self.database
        )

    def _connect(mut self, mut reactor: Reactor[NoopSink]) raises -> MysqlConnection:
        var stream = TcpStream.connect_loopback[NoopSink](reactor, self.port)
        var conn = MysqlConnection(
            stream^,
            MysqlLocation(String("127.0.0.1"), self.port, self.database),
            self.user,
            String(CRED),
            Optional[String](Path(FAKE_MY_TLS_ROOT_PATH).read_text()),
        )
        for _ in range(1000000):
            var r: UInt8
            try:
                r = conn.poll_connect(self.password.as_bytes())
            except e:
                raise Error(String(e))
            if r == MYSQL_CONNECTED:
                return conn^
            _wait(conn, r)
        raise Error("the connect did not finish")

    def _note_columns(mut self, conn: MysqlConnection):
        """Note each column definition `conn` holds."""
        for c in conn.columns():
            self.seen.append(
                "column "
                + c.name
                + " schema="
                + c.schema
                + " table="
                + c.table
                + " org_table="
                + c.org_table
                + " org_name="
                + c.org_name
                + " type="
                + String(Int(c.type_code))
                + " flags="
                + String(Int(c.flags))
                + " length="
                + String(Int(c.length))
                + " decimals="
                + String(Int(c.decimals))
                + " charset="
                + String(Int(c.charset))
            )

    def _drive(mut self, mut conn: MysqlConnection, prepared: Bool = False) raises:
        """Poll the started command to its end, noting what it returns. A
        prepare answers its result columns in `columns()` when it is done,
        not as an event, so `prepared` notes them then."""
        for _ in range(1000000):
            var r: UInt8
            try:
                r = conn.poll()
            except e:
                self.seen.append(String(e))
                return
            if r == MYSQL_COLUMNS:
                self._note_columns(conn)
            elif r == MYSQL_ROW:
                var row = conn.take_row()
                var line = String("row")
                for i in range(row.column_count()):
                    if row.is_null(i):
                        line += " NULL"
                    else:
                        line += " " + String(len(row.value(i)))
                        if len(row.value(i)) < 20:
                            line += ":" + row.text(i)
                self.seen.append(line)
            elif r == MYSQL_DONE:
                if prepared:
                    self._note_columns(conn)
                self.seen.append("done")
                return
            else:
                _wait(conn, r)
        raise Error("the command did not finish")

    def _query(mut self, mut conn: MysqlConnection, sql: String) raises:
        self.seen.append("query " + sql)
        try:
            conn.start_query(sql)
        except e:
            raise Error(String(e))
        self._drive(conn)

    def _prepare(mut self, mut conn: MysqlConnection, sql: String) raises:
        self.seen.append("prepare " + sql)
        try:
            conn.start_prepare(sql)
        except e:
            raise Error(String(e))
        self._drive(conn, prepared=True)

    def _quit(mut self, mut conn: MysqlConnection) raises:
        try:
            conn.start_quit()
        except e:
            raise Error(String(e))
        self._drive(conn)

    def run(mut self, port: UInt16) raises:
        self.port = port
        var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        if self.scenario == _RAISES:
            raise Error("the body gave up")
        if self.scenario == _NOTHING:
            return
        if self.scenario == _RAW_BAD_PACKET:
            # Read nothing, send a packet that is no SSLRequest: the fake
            # fails and closes.
            var stream = TcpStream.connect_loopback[NoopSink](reactor, port)
            var packet: List[UInt8] = [1, 0, 0, 1, 0x00]
            _ = stream.write[NoopSink](reactor, Span[UInt8](packet))
            var buf = Array[UInt8, 1](fill=0)
            for _ in range(8):
                _ = stream.read[NoopSink](reactor, Span[UInt8](buf)[0:1])
            return
        try:
            var conn = self._connect(reactor)
            if self.scenario == _QUERIES:
                self._queries(conn)
            elif self.scenario == _REPEATS:
                for _ in range(3):
                    self._query(conn, SELECT_N)
                self._quit(conn)
            elif self.scenario == _LONG_VALUES:
                self._query(conn, SELECT_BIG)
            elif self.scenario == _PREPARES:
                self._prepares(conn)
            elif self.scenario == _MORE_RESULTS:
                self._query(conn, SELECT_MORE)
            elif self.scenario == _CUT_ROWS:
                self._query(conn, SELECT_CUT)
            elif self.scenario == _TWICE:
                self._quit(conn)
                var second = self._connect(reactor)
                self._query(second, DO_SET)
        except e:
            self.error = String(e)

    def _queries(mut self, mut conn: MysqlConnection) raises:
        self._query(conn, DO_SET)
        self._query(conn, SELECT_ROWS)
        self._query(conn, SELECT_MISSING)
        self._query(conn, "SELECT unscripted")
        self._quit(conn)

    def _prepares(mut self, mut conn: MysqlConnection) raises:
        self._prepare(conn, "SELECT id, price FROM t")
        self._prepare(conn, "SELECT id, price FROM t")
        self._prepare(conn, "DO 1")
        self._prepare(conn, "SELECT * FROM gone")
        self._prepare(conn, "SELECT unscripted")
        self._quit(conn)


def _script(
    password: String = "s3cret",
    auth: UInt8 = FAKE_MY_AUTH_FAST,
    tls: Bool = True,
    connections: Int = 1,
    user: String = "komira",
) -> FakeMyScript:
    return FakeMyScript(user, password, "shop", auth, tls, connections)


def _rows_script() -> FakeMyScript:
    var script = _script()
    script.add_query(DO_SET, FakeMyAnswer.ok())
    var columns = List[FakeMyColumn]()
    columns.append(FakeMyColumn("a", FAKE_MY_TYPE_LONG, 0x4203, 11, 0, FAKE_MY_CHARSET_BINARY))
    columns.append(FakeMyColumn("b", FAKE_MY_TYPE_NEWDECIMAL, 0x1001, 12, 2, FAKE_MY_CHARSET_BINARY))
    columns.append(FakeMyColumn("c", FAKE_MY_TYPE_VAR_STRING, 0, 1020))
    var rows = List[FakeMyRow]()
    var first = FakeMyRow()
    first.add_text("7")
    first.add_text("1.50")
    first.add_text("abc")
    rows.append(first^)
    var second = FakeMyRow()
    second.add_null()
    second.add_text("")
    var raw: List[UInt8] = [72, 105]
    second.add_bytes(raw)
    rows.append(second^)
    script.add_query(SELECT_ROWS, FakeMyAnswer.rows(columns^, rows^))
    script.add_query(SELECT_MISSING, FakeMyAnswer.error(1146, "42S02"))
    return script^


def _column_line(
    name: String, type_code: Int, flags: Int, length: Int, decimals: Int, charset: Int
) -> String:
    return (
        "column "
        + name
        + " schema=shop table= org_table= org_name="
        + name
        + " type="
        + String(type_code)
        + " flags="
        + String(flags)
        + " length="
        + String(length)
        + " decimals="
        + String(decimals)
        + " charset="
        + String(charset)
    )


# =============================================================================
# 1. A login, and the answers of a script
# =============================================================================
def test_login_and_scripted_answers_reach_the_client() raises:
    var body = _Body(_QUERIES)
    var log = run_fake_mysql(_rows_script(), body)
    assert_equal(body.error, "")
    var expected = List[String]()
    expected.append("query SET x = 1")
    expected.append("done")
    expected.append("query SELECT a, b FROM t")
    expected.append(_column_line("a", 3, 0x4203, 11, 0, 63))
    expected.append(_column_line("b", 246, 0x1001, 12, 2, 63))
    expected.append(_column_line("c", 253, 0, 1020, 0, 255))
    expected.append("row 1:7 4:1.50 3:abc")
    expected.append("row NULL 0: 2:Hi")
    expected.append("done")
    expected.append("query SELECT * FROM missing")
    expected.append(
        "DATABASE_SERVER_ERROR: query "
        + body.location()
        + " at=query error=1146 sqlstate=42S02"
    )
    expected.append("query SELECT unscripted")
    expected.append(
        "DATABASE_SERVER_ERROR: query "
        + body.location()
        + " at=query error=1064 sqlstate=42000"
    )
    expected.append("done")
    assert_equal(_join(body.seen), _join(expected))
    assert_equal(log.connections(), 1)
    assert_equal(log.user(0), "komira")
    assert_equal(log.database(0), "shop")
    assert_true(log.tls(0))
    assert_true(log.logged_in(0))
    var queries = List[String]()
    queries.append(DO_SET)
    queries.append(SELECT_ROWS)
    queries.append(SELECT_MISSING)
    queries.append("SELECT unscripted")
    assert_equal(_join(log.queries(0)), _join(queries))
    assert_equal(len(log.prepares(0)), 0)
    assert_equal(log.closes(0), 0)
    assert_true(log.quit(0))


# =============================================================================
# 2. Repeated texts answer in order
# =============================================================================
def test_a_text_added_twice_answers_in_order_and_the_last_repeats() raises:
    var script = _script()
    var one = List[FakeMyColumn]()
    one.append(FakeMyColumn("n", FAKE_MY_TYPE_LONG))
    var first_rows = List[FakeMyRow]()
    var r1 = FakeMyRow()
    r1.add_text("1")
    first_rows.append(r1^)
    var second_rows = List[FakeMyRow]()
    var r2 = FakeMyRow()
    r2.add_text("2")
    second_rows.append(r2^)
    script.add_query(SELECT_N, FakeMyAnswer.rows(one.copy(), first_rows^))
    script.add_query(SELECT_N, FakeMyAnswer.rows(one^, second_rows^))
    var body = _Body(_REPEATS)
    var log = run_fake_mysql(script^, body)
    assert_equal(body.error, "")
    var column = _column_line("n", 3, 0, 0, 0, 255)
    var expected = List[String]()
    for value in ["1", "2", "2"]:
        expected.append("query " + SELECT_N)
        expected.append(column)
        expected.append("row 1:" + String(value))
        expected.append("done")
    expected.append("done")
    assert_equal(_join(body.seen), _join(expected))
    assert_equal(len(log.queries(0)), 3)


# =============================================================================
# 3. Long values
# =============================================================================
def test_values_of_251_and_65536_bytes_arrive_whole() raises:
    # One row of three columns: a 250-byte value (a one-byte length), a
    # 251-byte one (0xFC and a two-byte length) and a 65536-byte one (0xFD and
    # a three-byte length), each read back whole by the real client.
    var script = _script()
    var columns = List[FakeMyColumn]()
    columns.append(FakeMyColumn("a", FAKE_MY_TYPE_VAR_STRING))
    columns.append(FakeMyColumn("b", FAKE_MY_TYPE_VAR_STRING))
    columns.append(FakeMyColumn("c", FAKE_MY_TYPE_VAR_STRING))
    var rows = List[FakeMyRow]()
    var row = FakeMyRow()
    row.add_text("x" * 250)
    row.add_text("y" * 251)
    row.add_text("z" * 65536)
    rows.append(row^)
    script.add_query(SELECT_BIG, FakeMyAnswer.rows(columns^, rows^))
    var body = _Body(_LONG_VALUES)
    _ = run_fake_mysql(script^, body)
    assert_equal(body.error, "")
    var expected = List[String]()
    expected.append("query " + SELECT_BIG)
    for name in ["a", "b", "c"]:
        expected.append(_column_line(String(name), 253, 0, 0, 0, 255))
    expected.append("row 250 251 65536")
    expected.append("done")
    assert_equal(_join(body.seen), _join(expected))


# =============================================================================
# 4. Prepare
# =============================================================================
def test_prepare_answers_columns_errors_and_counts_closes() raises:
    var script = _script()
    var columns = List[FakeMyColumn]()
    columns.append(FakeMyColumn("id", FAKE_MY_TYPE_LONG, 0x4203, 11, 0, FAKE_MY_CHARSET_BINARY))
    columns.append(FakeMyColumn("price", FAKE_MY_TYPE_NEWDECIMAL, 0x1001, 12, 2, FAKE_MY_CHARSET_BINARY))
    script.add_prepare("SELECT id, price FROM t", columns^)
    script.add_prepare("DO 1", List[FakeMyColumn]())
    script.add_prepare_error("SELECT * FROM gone", 1146, "42S02")
    var body = _Body(_PREPARES)
    var log = run_fake_mysql(script^, body)
    assert_equal(body.error, "")
    var expected = List[String]()
    for _ in range(2):
        expected.append("prepare SELECT id, price FROM t")
        expected.append(_column_line("id", 3, 0x4203, 11, 0, 63))
        expected.append(_column_line("price", 246, 0x1001, 12, 2, 63))
        expected.append("done")
    expected.append("prepare DO 1")
    expected.append("done")
    expected.append("prepare SELECT * FROM gone")
    expected.append(
        "DATABASE_SERVER_ERROR: query "
        + body.location()
        + " at=prepare error=1146 sqlstate=42S02"
    )
    expected.append("prepare SELECT unscripted")
    expected.append(
        "DATABASE_SERVER_ERROR: query "
        + body.location()
        + " at=prepare error=1064 sqlstate=42000"
    )
    expected.append("done")
    assert_equal(_join(body.seen), _join(expected))
    var prepares = List[String]()
    prepares.append("SELECT id, price FROM t")
    prepares.append("SELECT id, price FROM t")
    prepares.append("DO 1")
    prepares.append("SELECT * FROM gone")
    prepares.append("SELECT unscripted")
    assert_equal(_join(log.prepares(0)), _join(prepares))
    assert_equal(log.closes(0), 3)
    assert_equal(len(log.queries(0)), 0)
    assert_true(log.quit(0))


# =============================================================================
# 5. The full path, and an empty password
# =============================================================================
def test_the_full_path_and_an_empty_password_log_in() raises:
    var full = _Body(_CONNECT_ONLY)
    var log = run_fake_mysql(_script(auth=FAKE_MY_AUTH_FULL), full)
    assert_equal(full.error, "")
    assert_true(log.logged_in(0))
    assert_true(log.tls(0))

    var empty = _Body(_CONNECT_ONLY, password="")
    log = run_fake_mysql(_script(password=""), empty)
    assert_equal(empty.error, "")
    assert_true(log.logged_in(0))


# =============================================================================
# 6. An auth switch
# =============================================================================
def test_an_auth_switch_to_native_password_is_refused_by_the_client() raises:
    var body = _Body(_CONNECT_ONLY)
    var log = run_fake_mysql(_script(auth=FAKE_MY_AUTH_NATIVE), body)
    assert_equal(
        body.error,
        "DATABASE_AUTH_METHOD_UNSUPPORTED: connect "
        + body.location()
        + " at=auth method=mysql_native_password credential="
        + CRED,
    )
    assert_equal(log.user(0), "komira")
    assert_false(log.logged_in(0))


# =============================================================================
# 7. Refused logins
# =============================================================================
def _denied(body: _Body) -> String:
    return (
        "DATABASE_AUTH_FAILED: connect "
        + body.location()
        + " at=auth error=1045 sqlstate=28000 credential="
        + CRED
    )


def test_a_wrong_password_or_user_is_1045_on_both_paths() raises:
    for auth in [FAKE_MY_AUTH_FAST, FAKE_MY_AUTH_FULL]:
        var password = _Body(_CONNECT_ONLY, password="wrong")
        var log = run_fake_mysql(_script(auth=auth), password)
        assert_equal(password.error, _denied(password))
        assert_equal(log.user(0), "komira")
        assert_false(log.logged_in(0))

        var user = _Body(_CONNECT_ONLY, user="someone")
        log = run_fake_mysql(_script(auth=auth), user)
        assert_equal(user.error, _denied(user))
        assert_equal(log.user(0), "someone")
        assert_false(log.logged_in(0))


def test_another_database_is_1049() raises:
    var body = _Body(_CONNECT_ONLY, database="other")
    var log = run_fake_mysql(_script(), body)
    assert_equal(
        body.error,
        "DATABASE_SERVER_ERROR: connect "
        + body.location()
        + " at=auth error=1049 sqlstate=42000 credential="
        + CRED,
    )
    assert_equal(log.database(0), "other")
    assert_false(log.logged_in(0))


# =============================================================================
# 8. A greeting without TLS
# =============================================================================
def test_a_greeting_without_tls_is_tls_required() raises:
    var body = _Body(_CONNECT_ONLY)
    var log = run_fake_mysql(_script(tls=False), body)
    assert_equal(
        body.error,
        "DATABASE_TLS_REQUIRED: connect "
        + body.location()
        + " at=greeting tls=verify-full",
    )
    assert_equal(log.connections(), 1)
    assert_false(log.tls(0))
    assert_false(log.logged_in(0))
    assert_equal(log.user(0), "")


# =============================================================================
# 9. Answers that end a query badly
# =============================================================================
def test_more_results_and_a_cut_resultset() raises:
    var columns = List[FakeMyColumn]()
    columns.append(FakeMyColumn("v", FAKE_MY_TYPE_VAR_STRING))
    var rows = List[FakeMyRow]()
    var row = FakeMyRow()
    row.add_text("1")
    rows.append(row^)
    var more = _script()
    more.add_query(SELECT_MORE, FakeMyAnswer.more_results(columns.copy(), rows.copy()))
    var body = _Body(_MORE_RESULTS)
    _ = run_fake_mysql(more^, body)
    assert_equal(body.error, "")
    assert_equal(
        body.seen[len(body.seen) - 1],
        "DATABASE_QUERY_NOT_ONE_RESULT: query " + body.location() + " at=row",
    )

    var cut = _script()
    cut.add_query(SELECT_CUT, FakeMyAnswer.rows_then_close(columns^, rows^))
    var closed = _Body(_CUT_ROWS)
    _ = run_fake_mysql(cut^, closed)
    assert_equal(closed.error, "")
    assert_equal(
        closed.seen[len(closed.seen) - 1],
        "DATABASE_TRANSPORT: query " + closed.location() + " at=row",
    )


# =============================================================================
# 10. Connections
# =============================================================================
def test_connections_are_served_in_sequence_and_logged_apart() raises:
    var script = _script(connections=2)
    script.add_query(DO_SET, FakeMyAnswer.ok())
    var body = _Body(_TWICE)
    var log = run_fake_mysql(script^, body)
    assert_equal(body.error, "")
    assert_equal(log.connections(), 2)
    assert_true(log.quit(0))
    assert_false(log.quit(1))
    assert_equal(len(log.queries(0)), 0)
    assert_equal(len(log.queries(1)), 1)
    assert_true(log.logged_in(0))
    assert_true(log.logged_in(1))


def test_a_client_that_finishes_early_ends_the_run() raises:
    var body = _Body(_CONNECT_ONLY)
    var log = run_fake_mysql(_script(connections=3), body)
    assert_equal(body.error, "")
    assert_equal(log.connections(), 1)
    var none = _Body(_NOTHING)
    log = run_fake_mysql(_script(connections=3), none)
    assert_equal(log.connections(), 0)


# =============================================================================
# 11. Failures are named by side
# =============================================================================
def test_a_failing_client_body_is_rethrown_by_side() raises:
    var body = _Body(_RAISES)
    var raised = String("")
    try:
        _ = run_fake_mysql(_script(), body)
    except e:
        raised = String(e)
    assert_equal(raised, "client body failed: the body gave up")


def test_a_failing_server_is_rethrown_by_side() raises:
    var body = _Body(_RAW_BAD_PACKET)
    var raised = String("")
    try:
        _ = run_fake_mysql(_script(), body)
    except e:
        raised = String(e)
    assert_equal(
        raised,
        "fake mysql server failed: komira_test_fake_mysql: the packet after"
        " the greeting was not an SSLRequest",
    )


# =============================================================================
# 12. The log
# =============================================================================
def test_the_log_answers_for_a_connection_that_never_was() raises:
    var log = FakeMyLog()
    assert_equal(log.connections(), 0)
    assert_equal(log.user(3), "")
    assert_equal(log.database(3), "")
    assert_false(log.tls(3))
    assert_false(log.logged_in(3))
    assert_false(log.quit(3))
    assert_equal(len(log.queries(3)), 0)
    assert_equal(len(log.prepares(3)), 0)
    assert_equal(log.closes(3), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
