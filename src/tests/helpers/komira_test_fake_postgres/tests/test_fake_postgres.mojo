"""komira_test_fake_postgres: the fake Postgres server, driven by the real
client path (`PgConnection.connect`, `pg_describe_columns`, simple queries and
`PgCopyOutOp`) over TLS on a loopback port, the client body and the fake on two
threads.

What each test holds:

  1. A login with the scripted password reaches ReadyForQuery over TLS (the
     client in `require` mode, host 127.0.0.1), the fake keeps the startup
     user and database, hands out its BackendKeyData, and a scripted describe
     answers the scripted columns; the log holds the statements in order.
  2. A wrong password and a wrong user are refused with FATAL 28P01 and the
     client sees that failure; no ReadyForQuery is sent.
  3. SSLRequest answered `N` reaches the client as DATABASE_TLS_REQUIRED, and
     a client that does not trust the fixture certificate (verify-full) fails
     its handshake without failing the fake.
  4. An MD5 and a cleartext password request reach the client as
     DATABASE_AUTH_METHOD_UNSUPPORTED naming the method.
  5. A scripted binary COPY through PgCopyOutOp returns the scripted typed
     rows (every encoder, and NULLs), in batches, between BEGIN and COMMIT.
  6. A scripted COPY error (25006) ends the op with DATABASE_SERVER_ERROR; the
     transaction is failed until ROLLBACK or COMMIT, which both end it.
  7. Describe answers: an error sqlstate at Parse, NoData, and an unscripted
     statement (42601, recorded, the failed transaction state reported).
  8. A message type the fake does not serve is answered ErrorResponse 0A000
     and skipped up to Sync; Terminate ends the connection.
  9. A database other than the scripted one is FATAL 3D000 after the login.
 10. Several connections are served in sequence and logged apart; a client
     that finishes before the scripted number of connections ends the run.
 11. A failure of either side is rethrown, named by side.
 12. The value encoders write the binary send layouts; a numeric from text
     writes its digits, weight, sign and scale, and refuses a text that is not
     a decimal; the log answers for a connection that never was.
"""

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.tcp_stream import TcpStream

from db_postgres.wire.connection import PgConfig, PgConnection
from db_postgres.wire.pg_config import PgTlsMode
from db_postgres.wire.pg_copy_frame import (
    PG_COPY_BATCH,
    PG_COPY_ERR,
    PG_COPY_PENDING,
    PG_COPY_READY,
    PgCopyBatch,
)
from db_postgres.wire.pg_copy_op import PgCopyOutOp, pg_describe_columns
from db_postgres.wire.pg_copy_types import pg_copy_columns
from db_postgres.wire.pgwire import (
    encode_bind,
    encode_describe_statement,
    encode_sync,
    encode_terminate,
)

from komira_test_fake_postgres import (
    FAKE_PG_AUTH_CLEARTEXT,
    FAKE_PG_AUTH_MD5,
    FakePgClient,
    FakePgColumn,
    FakePgCopy,
    FakePgLog,
    FakePgParse,
    FakePgRow,
    FakePgScript,
    FakePgValue,
    run_fake_postgres,
)

comptime BRT = BlockingRuntime[NoopSink]

# What a body does after it connects.
comptime _CONNECT_ONLY = 0
comptime _DESCRIBE = 1
comptime _COPY = 2
comptime _COPY_ERROR = 3
comptime _DESCRIBE_ANSWERS = 4
comptime _UNSERVED = 5
comptime _TWICE = 6
comptime _RAISES = 7
comptime _RAW_BAD_STARTUP = 8
comptime _ROLLBACK = 9

comptime SELECT_T = 'SELECT * FROM "public"."t"'
comptime COPY_T = 'COPY (SELECT "id" FROM "public"."t") TO STDOUT (FORMAT binary)'
comptime COPY_WIDE = 'COPY (SELECT * FROM "public"."wide") TO STDOUT (FORMAT binary)'
comptime SELECT_WIDE = 'SELECT * FROM "public"."wide"'
comptime BEGIN_RO = "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY"


comptime _RX = Reactor[NoopSink]


struct _Body(FakePgClient):
    """The client side of a test: connects the way a reader does, then does
    what `scenario` says, keeping what it saw for the test to assert."""

    var scenario: Int
    var user: String
    var password: String
    var database: String
    var verify: Bool
    var port: UInt16
    var error: String
    var seen: List[String]
    var pid: Int

    def __init__(
        out self,
        scenario: Int,
        password: String = "s3cret",
        database: String = "crm",
        verify: Bool = False,
        user: String = "komira",
    ):
        self.scenario = scenario
        self.user = user
        self.password = password
        self.database = database
        self.verify = verify
        self.port = UInt16(0)
        self.error = String("")
        self.seen = List[String]()
        self.pid = 0

    def location(self) -> String:
        return (
            "postgres://127.0.0.1:"
            + String(Int(self.port))
            + "/"
            + self.database
        )

    def message(self, code: String, operation: String, fields: String = "") -> String:
        """A refusal's text as the client builds it: the code, the operation
        and location, the fields, then `tls=require` in that mode."""
        var text = code + ": " + operation + " " + self.location()
        if len(fields.as_bytes()) > 0:
            text += " " + fields
        if not self.verify:
            text += " tls=require"
        return text^

    def _config(self) -> PgConfig:
        var cfg = PgConfig(
            String("127.0.0.1"),
            self.port,
            self.user,
            self.password,
            self.database,
        )
        if not self.verify:
            cfg.tls = PgTlsMode.require()
        return cfg^

    def run(mut self, port: UInt16) raises:
        self.port = port
        var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        if self.scenario == _RAISES:
            raise Error("the body gave up")
        if self.scenario == _RAW_BAD_STARTUP:
            # Eight bytes that are no startup packet: length 8, a code the
            # fake does not know. The fake closes, the read ends.
            var stream = TcpStream.connect_loopback[NoopSink](reactor, port)
            var packet: List[UInt8] = [0, 0, 0, 8, 0x12, 0x34, 0x56, 0x78]
            _ = stream.write[NoopSink](reactor, Span[UInt8](packet))
            var buf = Array[UInt8, 1](fill=0)
            _ = stream.read[NoopSink](reactor, Span[UInt8](buf)[0:1])
            return
        try:
            var conn = PgConnection.connect[BRT](reactor, self._config())
            var key = conn.cancel_key()
            if key:
                self.pid = Int(key.value().pid)
            if self.scenario == _DESCRIBE:
                self._describe(conn, reactor, SELECT_T)
            elif self.scenario == _COPY:
                self._copy(conn^, reactor)
            elif self.scenario == _COPY_ERROR:
                self._copy_error(conn^, reactor)
            elif self.scenario == _DESCRIBE_ANSWERS:
                self._describe_answers(conn, reactor)
            elif self.scenario == _UNSERVED:
                self._unserved(conn, reactor)
            elif self.scenario == _ROLLBACK:
                _ = conn.execute[BRT](reactor, String("BEGIN"))
                _ = conn.execute[BRT](reactor, String("ROLLBACK"))
            elif self.scenario == _TWICE:
                conn.close()
                var second = PgConnection.connect[BRT](reactor, self._config())
                self._describe(second, reactor, SELECT_T)
        except e:
            self.error = String(e)

    def _describe(
        mut self, mut conn: PgConnection, mut reactor: _RX, sql: String
    ) raises:
        var cols = pg_describe_columns[BRT](conn, reactor, sql)
        for c in cols:
            self.seen.append(
                c.name
                + ":"
                + String(Int(c.type_oid))
                + ":"
                + String(Int(c.type_modifier))
            )

    def _describe_answers(
        mut self, mut conn: PgConnection, mut reactor: _RX
    ) raises:
        _ = conn.execute[BRT](reactor, String("BEGIN"))
        var statements = List[String]()
        statements.append("SELECT * FROM missing")
        statements.append("SET x = 1")
        statements.append("SELECT nothing")
        for sql in statements:
            try:
                var cols = pg_describe_columns[BRT](conn, reactor, sql)
                self.seen.append(sql + " -> " + String(len(cols)))
            except e:
                self.seen.append(sql + " -> " + String(e))
        try:
            _ = conn.execute[BRT](reactor, String("SELECT 1"))
        except e:
            self.seen.append("SELECT 1 -> " + String(e))
        # The failed transaction ends with ROLLBACK.
        _ = conn.execute[BRT](reactor, String("ROLLBACK"))

    def _unserved(mut self, mut conn: PgConnection, mut reactor: _RX) raises:
        # A Describe with no Parse before it, and a Bind, are not served: each
        # is answered ErrorResponse then, after Sync, ReadyForQuery.
        var frames = encode_describe_statement(String(""))
        for b in encode_sync():
            frames.append(b)
        conn.send_bytes[BRT](reactor, Span[UInt8](frames))
        for _ in range(2):
            var m = conn.read_message[BRT](reactor)
            self.seen.append(String(m.msg_type))
        var bind = encode_bind(
            String(""),
            String(""),
            List[Int16](),
            List[UInt8](),
            List[Int](),
            List[Bool](),
            True,
        )
        for b in encode_sync():
            bind.append(b)
        conn.send_bytes[BRT](reactor, Span[UInt8](bind))
        for _ in range(2):
            var m = conn.read_message[BRT](reactor)
            self.seen.append(String(m.msg_type))
        conn.send_bytes[BRT](reactor, Span[UInt8](encode_terminate()))

    def _drive(
        mut self,
        mut op: PgCopyOutOp,
        mut reactor: _RX,
        first: UInt8,
        kinds: List[Int],
    ) raises -> UInt8:
        """Drive the op the way a reader does (poll_completions while it is
        pending), summarizing each batch into `seen`."""
        var st = first
        while True:
            if st == PG_COPY_PENDING:
                _ = reactor.poll_completions(timeout_us=Int32(-1))
                st = op.poll[BRT](reactor)
            elif st == PG_COPY_BATCH:
                self._summarize(op.take_batch(), kinds)
                st = op.poll[BRT](reactor)
            elif st == PG_COPY_READY:
                self._summarize(op.take_batch(), kinds)
                return st
            else:
                return st

    def _summarize(mut self, batch: PgCopyBatch, kinds: List[Int]) raises:
        for r in range(batch.row_count()):
            var line = String("")
            for c in range(len(kinds)):
                if c > 0:
                    line += "|"
                if batch.is_null(r, c):
                    line += "NULL"
                elif kinds[c] == 0:
                    line += String(batch.get_int64(r, c))
                elif kinds[c] == 1:
                    line += String(batch.get_float64(r, c))
                elif kinds[c] == 2:
                    line += batch.get_text(r, c)
                elif kinds[c] == 3:
                    var b = batch.get_bytes(r, c)
                    line += String(len(b)) + ":"
                    for i in range(len(b)):
                        if i > 0:
                            line += "."
                        line += String(Int(b[i]))
                else:
                    line += String(Int(batch.get_decimal(r, c)))
            self.seen.append(line)

    def _copy_error(mut self, var conn: PgConnection, mut reactor: _RX) raises:
        _ = conn.execute[BRT](reactor, String(BEGIN_RO))
        var cols = pg_describe_columns[BRT](conn, reactor, String(SELECT_T))
        var site = conn.site()
        var op = PgCopyOutOp(conn^, pg_copy_columns(cols, site), 10)
        var kinds = List[Int]()
        kinds.append(0)
        var st = op.start[BRT](reactor, String(COPY_T))
        st = self._drive(op, reactor, st, kinds)
        assert_equal(st, PG_COPY_ERR)
        self.seen.append(op.err_text())
        var again = op.into_connection()
        # COMMIT of a failed transaction rolls it back, and the session goes on.
        _ = again.execute[BRT](reactor, String("COMMIT"))
        self.seen.append(String(again.closed()))

    def _copy(mut self, var conn: PgConnection, mut reactor: _RX) raises:
        _ = conn.execute[BRT](reactor, String(BEGIN_RO))
        var cols = pg_describe_columns[BRT](conn, reactor, String(SELECT_WIDE))
        var site = conn.site()
        var op = PgCopyOutOp(conn^, pg_copy_columns(cols, site), 2)
        var kinds: List[Int] = [0, 0, 0, 1, 1, 0, 2, 2, 3, 0, 0, 0, 0, 4]
        var st = op.start[BRT](reactor, String(COPY_WIDE))
        st = self._drive(op, reactor, st, kinds)
        assert_equal(st, PG_COPY_READY)
        var done = op.into_connection()
        _ = done.execute[BRT](reactor, String("COMMIT"))
        done.close()


def _wide_script() raises -> FakePgScript:
    var script = FakePgScript("komira", "s3cret", "crm")
    var cols = List[FakePgColumn]()
    cols.append(FakePgColumn("c_int2", 21))
    cols.append(FakePgColumn("c_int4", 23))
    cols.append(FakePgColumn("c_int8", 20))
    cols.append(FakePgColumn("c_float4", 700))
    cols.append(FakePgColumn("c_float8", 701))
    cols.append(FakePgColumn("c_bool", 16))
    cols.append(FakePgColumn("c_text", 25))
    cols.append(FakePgColumn("c_varchar", 1043, Int32(54)))
    cols.append(FakePgColumn("c_bytea", 17))
    cols.append(FakePgColumn("c_date", 1082))
    cols.append(FakePgColumn("c_time", 1083))
    cols.append(FakePgColumn("c_timestamp", 1114))
    cols.append(FakePgColumn("c_timestamptz", 1184))
    cols.append(FakePgColumn("c_numeric", 1700, Int32(((12 << 16) | 2) + 4)))
    script.add_parse(FakePgParse.with_columns(String(SELECT_WIDE), cols^))
    var copy = FakePgCopy(String(COPY_WIDE), 14)
    var row = FakePgRow()
    row.add(FakePgValue.int2(7))
    row.add(FakePgValue.int4(-8))
    row.add(FakePgValue.int8(9000000000))
    row.add(FakePgValue.float4(1.5))
    row.add(FakePgValue.float8(-2.25))
    row.add(FakePgValue.boolean(True))
    row.add(FakePgValue.text("h\u00e9llo"))
    row.add(FakePgValue.text("v"))
    var blob: List[UInt8] = [1, 2, 255]
    row.add(FakePgValue.bytea(blob))
    row.add(FakePgValue.date(1))
    row.add(FakePgValue.time(3600000000))
    row.add(FakePgValue.timestamp(1000000))
    row.add(FakePgValue.timestamptz(0))
    row.add(FakePgValue.numeric("12345.67"))
    copy.add_row(row)
    var edge = FakePgRow()
    edge.add(FakePgValue.int2(-32768))
    edge.add(FakePgValue.int4(2147483647))
    edge.add(FakePgValue.int8(-1))
    edge.add(FakePgValue.float4(0.0))
    edge.add(FakePgValue.float8(0.0))
    edge.add(FakePgValue.boolean(False))
    edge.add(FakePgValue.text(""))
    edge.add(FakePgValue.text("x"))
    edge.add(FakePgValue.bytea(List[UInt8]()))
    edge.add(FakePgValue.date(-1))
    edge.add(FakePgValue.time(0))
    edge.add(FakePgValue.timestamp(-1))
    edge.add(FakePgValue.timestamptz(1))
    edge.add(FakePgValue.numeric("-0.05"))
    copy.add_row(edge)
    var nulls = FakePgRow()
    for _ in range(14):
        nulls.add(FakePgValue.null())
    copy.add_row(nulls)
    script.add_copy(copy^)
    return script^


def _t_script(auth: UInt8 = 0, tls: Bool = True, connections: Int = 1) -> FakePgScript:
    var script = FakePgScript(
        "komira", "s3cret", "crm", auth=auth, tls_accept=tls, connections=connections
    )
    var cols = List[FakePgColumn]()
    cols.append(FakePgColumn("id", 20))
    cols.append(FakePgColumn("note", 25))
    script.add_parse(FakePgParse.with_columns(String(SELECT_T), cols^))
    return script^


# =============================================================================
# 1. A login and a describe
# =============================================================================
def test_login_reaches_ready_and_describe_answers_the_script() raises:
    var body = _Body(_DESCRIBE)
    var log = run_fake_postgres(_t_script(), body)
    assert_equal(body.error, "")
    assert_equal(len(body.seen), 2)
    assert_equal(body.seen[0], "id:20:-1")
    assert_equal(body.seen[1], "note:25:-1")
    assert_equal(body.pid, 4242)
    assert_equal(log.connections(), 1)
    assert_equal(log.user(0), "komira")
    assert_equal(log.database(0), "crm")
    assert_true(log.tls(0))
    assert_true(log.ready(0))
    var sql = log.statements(0)
    assert_equal(len(sql), 1)
    assert_equal(sql[0], SELECT_T)
    print("  ok: a login reaches ReadyForQuery and describe answers the script")


# =============================================================================
# 2. A refused login
# =============================================================================
def test_wrong_password_and_wrong_user_are_refused() raises:
    var wrong_password = _Body(_CONNECT_ONLY, password="not-it")
    var log = run_fake_postgres(_t_script(), wrong_password)
    assert_equal(
        wrong_password.error,
        "PgError[FATAL 28P01]: password authentication failed",
    )
    assert_true(log.tls(0))
    assert_equal(log.user(0), "komira")
    assert_false(log.ready(0))
    var wrong_user = _Body(_CONNECT_ONLY, user="intruder")
    var log2 = run_fake_postgres(_t_script(), wrong_user)
    assert_equal(
        wrong_user.error, "PgError[FATAL 28P01]: password authentication failed"
    )
    assert_equal(log2.user(0), "intruder")
    assert_false(log2.ready(0))
    print("  ok: a wrong password and a wrong user are 28P01")


# =============================================================================
# 3. TLS answers
# =============================================================================
def test_n_to_sslrequest_is_tls_required() raises:
    var body = _Body(_CONNECT_ONLY)
    var log = run_fake_postgres(_t_script(tls=False), body)
    assert_equal(body.error, body.message("DATABASE_TLS_REQUIRED", "connect"))
    assert_false(log.tls(0))
    assert_equal(log.user(0), "")
    assert_false(log.ready(0))
    print("  ok: N to SSLRequest is DATABASE_TLS_REQUIRED")


def test_verify_full_refuses_the_fixture_certificate() raises:
    var body = _Body(_CONNECT_ONLY, verify=True)
    var log = run_fake_postgres(_t_script(), body)
    assert_equal(
        body.error, body.message("DATABASE_TLS_VERIFY_FAILED", "connect")
    )
    assert_false(log.tls(0))
    print("  ok: verify-full refuses the fixture certificate; the fake goes on")


# =============================================================================
# 4. MD5 and cleartext requests
# =============================================================================
def test_md5_and_cleartext_requests_are_refused_by_name() raises:
    var md5 = _Body(_CONNECT_ONLY)
    var log = run_fake_postgres(_t_script(auth=FAKE_PG_AUTH_MD5), md5)
    assert_equal(
        md5.error,
        md5.message("DATABASE_AUTH_METHOD_UNSUPPORTED", "connect", "method=md5"),
    )
    assert_equal(log.user(0), "komira")
    assert_false(log.ready(0))
    var clear = _Body(_CONNECT_ONLY)
    _ = run_fake_postgres(_t_script(auth=FAKE_PG_AUTH_CLEARTEXT), clear)
    assert_equal(
        clear.error,
        clear.message(
            "DATABASE_AUTH_METHOD_UNSUPPORTED", "connect", "method=cleartext"
        ),
    )
    print("  ok: MD5 and cleartext requests are refused by name")


# =============================================================================
# 5. A binary COPY
# =============================================================================
def test_copy_returns_the_scripted_typed_rows() raises:
    var body = _Body(_COPY)
    var log = run_fake_postgres(_wide_script(), body)
    assert_equal(body.error, "")
    assert_equal(len(body.seen), 3)
    assert_equal(
        body.seen[0],
        "7|-8|9000000000|1.5|-2.25|1|h\u00e9llo|v|3:1.2.255|10958|3600000000"
        "|946684801000000|946684800000000|1234567",
    )
    assert_equal(
        body.seen[1],
        "-32768|2147483647|-1|0.0|0.0|0||x|0:|10956|0|946684799999999"
        "|946684800000001|-5",
    )
    assert_equal(
        body.seen[2], "NULL|NULL|NULL|NULL|NULL|NULL|NULL|NULL|NULL|NULL|NULL|NULL|NULL|NULL"
    )
    var sql = log.statements(0)
    assert_equal(len(sql), 4)
    assert_equal(sql[0], BEGIN_RO)
    assert_equal(sql[1], SELECT_WIDE)
    assert_equal(sql[2], COPY_WIDE)
    assert_equal(sql[3], "COMMIT")
    print("  ok: a scripted COPY returns the typed rows in batches")


# =============================================================================
# 6. A COPY error
# =============================================================================
def test_copy_error_in_a_read_only_transaction() raises:
    var script = _t_script()
    script.add_copy(FakePgCopy.error(String(COPY_T), String("25006")))
    var body = _Body(_COPY_ERROR)
    var log = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    assert_equal(len(body.seen), 2)
    assert_equal(
        body.seen[0],
        body.message("DATABASE_SERVER_ERROR", "copy", "sqlstate=25006"),
    )
    assert_equal(body.seen[1], "False")
    var sql = log.statements(0)
    assert_equal(len(sql), 4)
    assert_equal(sql[2], COPY_T)
    assert_equal(sql[3], "COMMIT")
    print("  ok: a scripted COPY error is 25006 and COMMIT ends the failed transaction")


def test_rollback_ends_a_transaction() raises:
    var body = _Body(_ROLLBACK)
    var log = run_fake_postgres(_t_script(), body)
    assert_equal(body.error, "")
    var sql = log.statements(0)
    assert_equal(len(sql), 2)
    assert_equal(sql[0], "BEGIN")
    assert_equal(sql[1], "ROLLBACK")
    print("  ok: BEGIN and ROLLBACK are answered and recorded")


# =============================================================================
# 7. Describe answers
# =============================================================================
def test_describe_answers_and_unscripted_statements() raises:
    var script = _t_script()
    script.add_parse(
        FakePgParse.error(String("SELECT * FROM missing"), String("42P01"))
    )
    script.add_parse(FakePgParse.no_data(String("SET x = 1")))
    var body = _Body(_DESCRIBE_ANSWERS)
    var log = run_fake_postgres(script^, body)
    assert_equal(body.error, "")
    var missing = body.message(
        "DATABASE_SERVER_ERROR", "describe", "sqlstate=42P01"
    )
    var syntax = body.message(
        "DATABASE_SERVER_ERROR", "describe", "sqlstate=42601"
    )
    assert_equal(len(body.seen), 4)
    assert_equal(
        body.seen[0],
        "SELECT * FROM missing -> " + missing,
    )
    assert_equal(body.seen[1], "SET x = 1 -> 0")
    assert_equal(
        body.seen[2],
        "SELECT nothing -> " + syntax,
    )
    assert_equal(
        body.seen[3],
        "SELECT 1 -> PgError[ERROR 42601]: a statement the fake does not hold",
    )
    var sql = log.statements(0)
    assert_equal(len(sql), 6)
    assert_equal(sql[0], "BEGIN")
    assert_equal(sql[1], "SELECT * FROM missing")
    assert_equal(sql[2], "SET x = 1")
    assert_equal(sql[3], "SELECT nothing")
    assert_equal(sql[4], "SELECT 1")
    assert_equal(sql[5], "ROLLBACK")
    print("  ok: describe answers an error, NoData and an unscripted statement")


# =============================================================================
# 8. Messages the fake does not serve, and Terminate
# =============================================================================
def test_an_unserved_message_is_an_error_up_to_sync() raises:
    var body = _Body(_UNSERVED)
    _ = run_fake_postgres(_t_script(), body)
    assert_equal(body.error, "")
    assert_equal(len(body.seen), 4)
    assert_equal(body.seen[0], "69")  # 'E'
    assert_equal(body.seen[1], "90")  # 'Z'
    assert_equal(body.seen[2], "69")
    assert_equal(body.seen[3], "90")
    print("  ok: an unserved message is ErrorResponse then ReadyForQuery at Sync")


# =============================================================================
# 9. Another database
# =============================================================================
def test_another_database_is_refused_after_the_login() raises:
    var body = _Body(_CONNECT_ONLY, database="other")
    var log = run_fake_postgres(_t_script(), body)
    assert_equal(body.error, "PgError[FATAL 3D000]: no such database")
    assert_equal(log.database(0), "other")
    assert_false(log.ready(0))
    print("  ok: another database is FATAL 3D000")


# =============================================================================
# 10. Several connections
# =============================================================================
def test_connections_are_served_in_sequence_and_logged_apart() raises:
    var body = _Body(_TWICE)
    var log = run_fake_postgres(_t_script(connections=2), body)
    assert_equal(body.error, "")
    assert_equal(log.connections(), 2)
    assert_equal(len(log.statements(0)), 0)
    assert_equal(len(log.statements(1)), 1)
    assert_true(log.ready(0))
    assert_true(log.ready(1))
    print("  ok: two connections are served in sequence and logged apart")


def test_a_client_that_finishes_early_ends_the_run() raises:
    var body = _Body(_CONNECT_ONLY)
    var log = run_fake_postgres(_t_script(connections=3), body)
    assert_equal(body.error, "")
    assert_equal(log.connections(), 1)
    # A body that fails before it connects leaves the server waiting to
    # accept: the end of the body wakes it.
    var unused = _Body(_RAISES)
    var raised = String("")
    try:
        _ = run_fake_postgres(_t_script(connections=3), unused)
    except e:
        raised = String(e)
    assert_equal(raised, "client body failed: the body gave up")
    print("  ok: a client that finishes before the scripted connections ends the run")


# =============================================================================
# 11. Failures are named by side
# =============================================================================
def test_a_failing_client_body_is_rethrown_by_side() raises:
    var body = _Body(_RAISES)
    var raised = String("")
    try:
        _ = run_fake_postgres(_t_script(), body)
    except e:
        raised = String(e)
    assert_equal(raised, "client body failed: the body gave up")
    print("  ok: a failing client body is rethrown as the client's")


def test_a_failing_server_is_rethrown_by_side() raises:
    var body = _Body(_RAW_BAD_STARTUP)
    var raised = String("")
    try:
        _ = run_fake_postgres(_t_script(), body)
    except e:
        raised = String(e)
    assert_equal(
        raised,
        "fake postgres server failed: komira_test_fake_postgres: "
        "unsupported startup code 305419896",
    )
    print("  ok: a failing server is rethrown as the server's")


# =============================================================================
# 12. Encoders and the log
# =============================================================================
def _hex(b: List[UInt8]) -> String:
    var out = String("")
    for c in b:
        for nibble in [Int(c >> 4), Int(c & 15)]:
            out += chr(48 + nibble if nibble < 10 else 87 + nibble)
    return out^


def test_encoders_write_the_binary_send_layouts() raises:
    assert_equal(_hex(FakePgValue.int2(-2).bytes), "fffe")
    assert_equal(_hex(FakePgValue.int4(258).bytes), "00000102")
    assert_equal(_hex(FakePgValue.int8(-1).bytes), "ffffffffffffffff")
    assert_equal(_hex(FakePgValue.float4(1.5).bytes), "3fc00000")
    assert_equal(_hex(FakePgValue.float8(1.5).bytes), "3ff8000000000000")
    assert_equal(_hex(FakePgValue.boolean(True).bytes), "01")
    assert_equal(_hex(FakePgValue.boolean(False).bytes), "00")
    assert_equal(_hex(FakePgValue.text("ab").bytes), "6162")
    assert_equal(_hex(FakePgValue.date(-1).bytes), "ffffffff")
    assert_equal(_hex(FakePgValue.time(1).bytes), "0000000000000001")
    assert_equal(_hex(FakePgValue.timestamp(2).bytes), "0000000000000002")
    assert_equal(_hex(FakePgValue.timestamptz(3).bytes), "0000000000000003")
    assert_true(FakePgValue.null().is_null)
    assert_false(FakePgValue.int2(0).is_null)
    var row = FakePgRow()
    row.add(FakePgValue.int2(1))
    row.add(FakePgValue.null())
    assert_equal(_hex(row.tuple_bytes()), "0002" + "00000002" + "0001" + "ffffffff")
    print("  ok: the encoders write the binary send layouts")


def test_numeric_from_text_writes_digits_weight_sign_and_scale() raises:
    # ndigits, weight, sign, dscale, digits
    assert_equal(
        _hex(FakePgValue.numeric("12345.67").bytes),
        "0003" + "0001" + "0000" + "0002" + "0001" + "0929" + "1a2c",
    )
    assert_equal(
        _hex(FakePgValue.numeric("-0.05").bytes),
        "0001" + "ffff" + "4000" + "0002" + "01f4",
    )
    assert_equal(_hex(FakePgValue.numeric("0").bytes), "0000" "0000" "0000" "0000")
    assert_equal(_hex(FakePgValue.numeric("0.00").bytes), "0000" "0000" "0000" "0002")
    assert_equal(
        _hex(FakePgValue.numeric("10000").bytes), "0001" "0001" "0000" "0000" "0001"
    )
    assert_equal(_hex(FakePgValue.numeric("NaN").bytes), "0000" "0000" "c000" "0000")
    for bad in ["1x", "1.2.3"]:
        var raised = String("")
        try:
            _ = FakePgValue.numeric(String(bad))
        except e:
            raised = String(e)
        assert_equal(
            raised,
            "komira_test_fake_postgres: '" + String(bad) + "' is not a decimal",
        )
    print("  ok: numeric from text writes its digits, weight, sign and scale")


def test_the_log_answers_for_a_connection_that_never_was() raises:
    var log = FakePgLog()
    assert_equal(log.connections(), 0)
    assert_equal(log.user(3), "")
    assert_equal(log.database(3), "")
    assert_false(log.tls(3))
    assert_false(log.ready(3))
    assert_equal(len(log.statements(3)), 0)
    print("  ok: the log answers for a connection that never was")


def main() raises:
    print("== komira_test_fake_postgres ==")
    test_login_reaches_ready_and_describe_answers_the_script()
    test_wrong_password_and_wrong_user_are_refused()
    test_n_to_sslrequest_is_tls_required()
    test_verify_full_refuses_the_fixture_certificate()
    test_md5_and_cleartext_requests_are_refused_by_name()
    test_copy_returns_the_scripted_typed_rows()
    test_copy_error_in_a_read_only_transaction()
    test_rollback_ends_a_transaction()
    test_describe_answers_and_unscripted_statements()
    test_an_unserved_message_is_an_error_up_to_sync()
    test_another_database_is_refused_after_the_login()
    test_connections_are_served_in_sequence_and_logged_apart()
    test_a_client_that_finishes_early_ends_the_run()
    test_a_failing_client_body_is_rethrown_by_side()
    test_a_failing_server_is_rethrown_by_side()
    test_encoders_write_the_binary_send_layouts()
    test_numeric_from_text_writes_digits_weight_sign_and_scale()
    test_the_log_answers_for_a_connection_that_never_was()
    print("== PASSED ==")
