"""komira_test_fake_postgres: the COPY FROM STDIN side of the fake, driven by the
real client (`PgConnection.connect` over TLS, and the `pg_copy_in_*` functions
of the wire) on a loopback port, the client body and the fake on two threads.

What each test holds:

  1. A scripted COPY in takes the header and the tuples the client sends (in two
     CopyData messages), answers CopyDone with the row count, logs every tuple
     exactly as `FakePgRow.tuple_bytes` spells it, and records the COPY
     statement between BEGIN and COMMIT.
  2. `fail_at` answers the ErrorResponse once the scripted tuple is read, with
     the constraint and column fields the client sees; the tuples before it are
     logged and it is not; the frames the client still sends are dropped and
     the transaction ends with ROLLBACK.
  3. `fail_at` without a constraint or a column carries neither field.
  4. `refuse` answers an ErrorResponse instead of CopyInResponse.
  5. A CopyFail is ErrorResponse 57014, ReadyForQuery, and is counted.
  6. A header that is not the binary header, a tuple after the trailer, a
     CopyDone before the trailer and a tuple of the wrong field count are each
     an ErrorResponse (22P03, 22P03, 22P03, 22P04) and ReadyForQuery, and the
     rest of that COPY is dropped.
  7. The data stream may be cut anywhere: one byte to a CopyData is the same
     COPY.
  8. `commit_hang_up` logs a COMMIT and closes the connection; the client sees
     the end of the stream.
  9. The log answers for a connection that sent no COPY.
"""

from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime

from db_postgres.wire.connection import PgConfig, PgConnection
from db_postgres.wire.pg_config import PgTlsMode
from db_postgres.wire.pg_copy_in import (
    PgCopyRows,
    pg_copy_in_abort,
    pg_copy_in_finish,
    pg_copy_in_send,
    pg_copy_in_start,
    pg_refusal_text,
)
from db_postgres.wire.pgwire import MSG_ERROR, encode_query

from komira_test_fake_postgres import (
    FakePgClient,
    FakePgCopyIn,
    FakePgLog,
    FakePgRow,
    FakePgScript,
    FakePgValue,
    run_fake_postgres,
)

comptime BRT = BlockingRuntime[NoopSink]
comptime _RX = Reactor[NoopSink]

comptime COPY_T = 'COPY "public"."t" ("id", "note") FROM STDIN (FORMAT binary)'

# What a body does after it connects.
comptime _ACCEPT = 0
comptime _FAIL_AT = 1
comptime _FAIL_AT_PLAIN = 2
comptime _REFUSE = 3
comptime _COPY_FAIL = 4
comptime _BAD_HEADER = 5
comptime _TUPLE_AFTER_TRAILER = 6
comptime _DONE_BEFORE_TRAILER = 7
comptime _WRONG_FIELD_COUNT = 8
comptime _BYTE_BY_BYTE = 9
comptime _COMMIT_HANG_UP = 10


def _hex(b: List[UInt8]) -> String:
    var out = String("")
    for c in b:
        out += String(Int(c)) + "."
    return out^


def _script(var copy_in: FakePgCopyIn, hang_up: Bool = False) -> FakePgScript:
    var script = FakePgScript(
        "komira", "s3cret", "crm", commit_hang_up=hang_up
    )
    script.add_copy_in(copy_in^)
    return script^


def _tuple(id: Int, note: Optional[String]) -> List[UInt8]:
    """The tuple of (id, note) as the fake logs it."""
    var row = FakePgRow()
    row.add(FakePgValue.int8(Int64(id)))
    if note:
        row.add(FakePgValue.text(note.value()))
    else:
        row.add(FakePgValue.null())
    return row.tuple_bytes()


def _add(mut rows: PgCopyRows, id: Int, note: Optional[String]):
    rows.begin_row(2)
    rows.int8(Int64(id))
    if note:
        rows.text(note.value())
    else:
        rows.null()


def _copy_data(body: List[UInt8]) -> List[UInt8]:
    var out = List[UInt8]()
    out.append(UInt8(ord("d")))
    var n = len(body) + 4
    out.append(UInt8((n >> 24) & 0xFF))
    out.append(UInt8((n >> 16) & 0xFF))
    out.append(UInt8((n >> 8) & 0xFF))
    out.append(UInt8(n & 0xFF))
    for c in body:
        out.append(c)
    return out^


def _copy_done() -> List[UInt8]:
    return [UInt8(ord("c")), 0, 0, 0, 4]


def _header(first: UInt8 = UInt8(ord("P"))) -> List[UInt8]:
    var h = List[UInt8]()
    h.append(first)
    for c in String("GCOPY\n").as_bytes():
        h.append(c)
    h.append(0xFF)
    h.append(UInt8(ord("\r")))
    h.append(UInt8(ord("\n")))
    h.append(0)
    for _ in range(8):
        h.append(0)
    return h^


def _trailer() -> List[UInt8]:
    return [UInt8(0xFF), UInt8(0xFF)]


def _joined(
    a: List[UInt8], b: List[UInt8], c: List[UInt8] = List[UInt8]()
) -> List[UInt8]:
    var out = List[UInt8]()
    for x in a:
        out.append(x)
    for x in b:
        out.append(x)
    for x in c:
        out.append(x)
    return out^


struct _Body(FakePgClient):
    """The client side of a test: connects the way the writer does, then does
    what `scenario` says, keeping what it saw for the test to assert."""

    var scenario: Int
    var error: String
    var seen: List[String]

    def __init__(out self, scenario: Int):
        self.scenario = scenario
        self.error = String("")
        self.seen = List[String]()

    def run(mut self, port: UInt16) raises:
        var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        var cfg = PgConfig(
            String("127.0.0.1"),
            port,
            String("komira"),
            String("s3cret"),
            String("crm"),
        )
        cfg.tls = PgTlsMode.require()
        try:
            var conn = PgConnection.connect[BRT](reactor, cfg^)
            _ = conn.execute[BRT](reactor, String("BEGIN"))
            if self.scenario == _ACCEPT:
                self._accept(conn, reactor)
            elif self.scenario == _FAIL_AT or self.scenario == _FAIL_AT_PLAIN:
                self._fail_at(conn, reactor)
            elif self.scenario == _REFUSE:
                self._refuse(conn, reactor)
            elif self.scenario == _COPY_FAIL:
                self._copy_fail(conn, reactor)
            elif self.scenario == _COMMIT_HANG_UP:
                self._commit_hang_up(conn, reactor)
            else:
                self._raw(conn, reactor)
        except e:
            self.error = String(e)

    def _accept(mut self, mut conn: PgConnection, mut reactor: _RX) raises:
        pg_copy_in_start[BRT](conn, reactor, String(COPY_T))
        var rows = PgCopyRows()
        _add(rows, 1, String("a"))
        _add(rows, 2, None)
        pg_copy_in_send[BRT](conn, reactor, rows)
        _add(rows, 3, String("ccc"))
        pg_copy_in_send[BRT](conn, reactor, rows)
        self.seen.append(String(pg_copy_in_finish[BRT](conn, reactor)))
        _ = conn.execute[BRT](reactor, String("COMMIT"))

    def _fail_at(mut self, mut conn: PgConnection, mut reactor: _RX) raises:
        pg_copy_in_start[BRT](conn, reactor, String(COPY_T))
        var rows = PgCopyRows()
        _add(rows, 1, String("a"))
        _add(rows, 2, None)
        _add(rows, 3, String("ccc"))
        pg_copy_in_send[BRT](conn, reactor, rows)
        try:
            _ = pg_copy_in_finish[BRT](conn, reactor)
            self.seen.append("finished")
        except e:
            self.seen.append(String(e))
        # The failed transaction ends with ROLLBACK, and the session goes on.
        _ = conn.execute[BRT](reactor, String("ROLLBACK"))

    def _refuse(mut self, mut conn: PgConnection, mut reactor: _RX) raises:
        try:
            pg_copy_in_start[BRT](conn, reactor, String(COPY_T))
            self.seen.append("started")
        except e:
            self.seen.append(String(e))
        _ = conn.execute[BRT](reactor, String("ROLLBACK"))

    def _copy_fail(mut self, mut conn: PgConnection, mut reactor: _RX) raises:
        pg_copy_in_start[BRT](conn, reactor, String(COPY_T))
        var rows = PgCopyRows()
        _add(rows, 1, String("a"))
        pg_copy_in_send[BRT](conn, reactor, rows)
        pg_copy_in_abort[BRT](conn, reactor, String("the writer stopped"))
        _ = conn.execute[BRT](reactor, String("ROLLBACK"))

    def _commit_hang_up(
        mut self, mut conn: PgConnection, mut reactor: _RX
    ) raises:
        try:
            _ = conn.execute[BRT](reactor, String("COMMIT"))
            self.seen.append("committed")
        except:
            self.seen.append("lost")

    def _send(mut self, mut conn: PgConnection, mut reactor: _RX, b: List[UInt8]) raises:
        conn.send_bytes[BRT](reactor, Span[UInt8](b))

    def _answers(mut self, mut conn: PgConnection, mut reactor: _RX) raises:
        """Record every answer up to ReadyForQuery: an ErrorResponse as its
        refusal text, any other message as its type letter."""
        while True:
            var m = conn.read_message[BRT](reactor)
            if m.msg_type == MSG_ERROR:
                self.seen.append(pg_refusal_text(m))
            else:
                self.seen.append(chr(Int(m.msg_type)))
            if m.msg_type == UInt8(ord("Z")):
                return

    def _raw(mut self, mut conn: PgConnection, mut reactor: _RX) raises:
        """Start the COPY by hand and send the data stream as the scenario
        spells it."""
        self._send(conn, reactor, encode_query(String(COPY_T)))
        var started = conn.read_message[BRT](reactor)
        self.seen.append(chr(Int(started.msg_type)))
        var two = _joined(_tuple(1, String("a")), _tuple(2, None))
        if self.scenario == _BAD_HEADER:
            self._send(conn, reactor, _copy_data(_header(UInt8(ord("X")))))
            self._answers(conn, reactor)
            # What the client still sends for that COPY is dropped.
            self._send(conn, reactor, _copy_data(two))
            self._send(conn, reactor, _copy_done())
        elif self.scenario == _TUPLE_AFTER_TRAILER:
            self._send(
                conn, reactor, _copy_data(_joined(_header(), _trailer()))
            )
            self._send(conn, reactor, _copy_data(_tuple(1, String("a"))))
            self._answers(conn, reactor)
        elif self.scenario == _DONE_BEFORE_TRAILER:
            self._send(conn, reactor, _copy_data(_header()))
            self._send(conn, reactor, _copy_done())
            self._answers(conn, reactor)
        elif self.scenario == _WRONG_FIELD_COUNT:
            var one = FakePgRow()
            one.add(FakePgValue.int8(Int64(1)))
            self._send(
                conn,
                reactor,
                _copy_data(_joined(_header(), one.tuple_bytes())),
            )
            self._answers(conn, reactor)
        else:
            var stream = _joined(_header(), two, _trailer())
            for c in stream:
                var one_byte = List[UInt8]()
                one_byte.append(c)
                self._send(conn, reactor, _copy_data(one_byte))
            self._send(conn, reactor, _copy_done())
            self._answers(conn, reactor)
            return
        _ = conn.execute[BRT](reactor, String("ROLLBACK"))


def _statements(log: FakePgLog) -> String:
    var out = String("")
    for s in log.statements(0):
        out += s + "|"
    return out^


# =============================================================================
# 1. A COPY in is accepted and its tuples are logged
# =============================================================================
def test_copy_in_logs_the_tuples_and_answers_the_row_count() raises:
    var body = _Body(_ACCEPT)
    var log = run_fake_postgres(
        _script(FakePgCopyIn(String(COPY_T), 2)), body
    )
    assert_equal(body.error, "")
    assert_equal(len(body.seen), 1)
    assert_equal(body.seen[0], "3")
    var rows = log.copied_rows(0)
    assert_equal(len(rows), 3)
    assert_equal(_hex(rows[0]), _hex(_tuple(1, String("a"))))
    assert_equal(_hex(rows[1]), _hex(_tuple(2, None)))
    assert_equal(_hex(rows[2]), _hex(_tuple(3, String("ccc"))))
    assert_equal(log.copy_fails(0), 0)
    assert_equal(_statements(log), "BEGIN|" + COPY_T + "|COMMIT|")
    print("  ok: a COPY in logs each tuple and answers COPY <rows>")


# =============================================================================
# 2 and 3. fail_at
# =============================================================================
def test_fail_at_answers_the_error_with_constraint_and_column() raises:
    var body = _Body(_FAIL_AT)
    var log = run_fake_postgres(
        _script(
            FakePgCopyIn.fail_at(
                String(COPY_T),
                2,
                2,
                String("23502"),
                String("t_pkey"),
                String("note"),
            )
        ),
        body,
    )
    assert_equal(body.error, "")
    assert_equal(len(body.seen), 1)
    assert_equal(
        body.seen[0], "PgError[ERROR 23502] constraint=t_pkey column=note"
    )
    var rows = log.copied_rows(0)
    assert_equal(len(rows), 1)
    assert_equal(_hex(rows[0]), _hex(_tuple(1, String("a"))))
    assert_equal(_statements(log), "BEGIN|" + COPY_T + "|ROLLBACK|")
    print("  ok: fail_at carries the SQLSTATE, constraint and column, and drops the rest")


def test_fail_at_without_constraint_or_column_carries_neither() raises:
    var body = _Body(_FAIL_AT_PLAIN)
    var log = run_fake_postgres(
        _script(FakePgCopyIn.fail_at(String(COPY_T), 2, 1, String("22P02"))),
        body,
    )
    assert_equal(body.error, "")
    assert_equal(len(body.seen), 1)
    assert_equal(body.seen[0], "PgError[ERROR 22P02]")
    assert_equal(len(log.copied_rows(0)), 0)
    print("  ok: fail_at at the first tuple logs no tuple")


# =============================================================================
# 4. refuse
# =============================================================================
def test_refuse_answers_an_error_instead_of_copy_in_response() raises:
    var body = _Body(_REFUSE)
    var log = run_fake_postgres(
        _script(FakePgCopyIn.refuse(String(COPY_T), String("42501"))), body
    )
    assert_equal(body.error, "")
    assert_equal(len(body.seen), 1)
    assert_equal(body.seen[0], "PgError[ERROR 42501]")
    assert_equal(len(log.copied_rows(0)), 0)
    assert_equal(_statements(log), "BEGIN|" + COPY_T + "|ROLLBACK|")
    print("  ok: refuse is an ErrorResponse and the COPY is recorded")


# =============================================================================
# 5. CopyFail
# =============================================================================
def test_copy_fail_is_counted_and_ends_the_copy() raises:
    var body = _Body(_COPY_FAIL)
    var log = run_fake_postgres(
        _script(FakePgCopyIn(String(COPY_T), 2)), body
    )
    assert_equal(body.error, "")
    assert_equal(log.copy_fails(0), 1)
    assert_equal(len(log.copied_rows(0)), 1)
    assert_equal(_statements(log), "BEGIN|" + COPY_T + "|ROLLBACK|")
    print("  ok: CopyFail is counted and the tuples before it are kept")


# =============================================================================
# 6 and 7. Malformed data streams, and one that is cut anywhere
# =============================================================================
def test_a_bad_header_is_22p03_and_the_rest_is_dropped() raises:
    var body = _Body(_BAD_HEADER)
    var log = run_fake_postgres(
        _script(FakePgCopyIn(String(COPY_T), 2)), body
    )
    assert_equal(body.error, "")
    assert_equal(len(body.seen), 3)
    assert_equal(body.seen[0], "G")
    assert_equal(body.seen[1], "PgError[ERROR 22P03]")
    assert_equal(body.seen[2], "Z")
    assert_equal(len(log.copied_rows(0)), 0)
    print("  ok: a header that is not the binary header is 22P03")


def test_a_tuple_after_the_trailer_is_22p03() raises:
    var body = _Body(_TUPLE_AFTER_TRAILER)
    var log = run_fake_postgres(
        _script(FakePgCopyIn(String(COPY_T), 2)), body
    )
    assert_equal(body.error, "")
    assert_equal(len(body.seen), 3)
    assert_equal(body.seen[1], "PgError[ERROR 22P03]")
    assert_equal(body.seen[2], "Z")
    assert_equal(len(log.copied_rows(0)), 0)
    print("  ok: a tuple after the trailer is 22P03")


def test_copy_done_before_the_trailer_is_22p03() raises:
    var body = _Body(_DONE_BEFORE_TRAILER)
    var log = run_fake_postgres(
        _script(FakePgCopyIn(String(COPY_T), 2)), body
    )
    assert_equal(body.error, "")
    assert_equal(len(body.seen), 3)
    assert_equal(body.seen[1], "PgError[ERROR 22P03]")
    assert_equal(body.seen[2], "Z")
    assert_equal(len(log.copied_rows(0)), 0)
    print("  ok: CopyDone before the trailer is 22P03")


def test_a_tuple_of_the_wrong_field_count_is_22p04() raises:
    var body = _Body(_WRONG_FIELD_COUNT)
    var log = run_fake_postgres(
        _script(FakePgCopyIn(String(COPY_T), 2)), body
    )
    assert_equal(body.error, "")
    assert_equal(len(body.seen), 3)
    assert_equal(body.seen[1], "PgError[ERROR 22P04]")
    assert_equal(len(log.copied_rows(0)), 0)
    print("  ok: a tuple whose field count is not the COPY's is 22P04")


def test_the_data_stream_may_be_cut_anywhere() raises:
    var body = _Body(_BYTE_BY_BYTE)
    var log = run_fake_postgres(
        _script(FakePgCopyIn(String(COPY_T), 2)), body
    )
    assert_equal(body.error, "")
    assert_equal(len(body.seen), 3)
    assert_equal(body.seen[0], "G")
    assert_equal(body.seen[1], "C")
    assert_equal(body.seen[2], "Z")
    var rows = log.copied_rows(0)
    assert_equal(len(rows), 2)
    assert_equal(_hex(rows[0]), _hex(_tuple(1, String("a"))))
    assert_equal(_hex(rows[1]), _hex(_tuple(2, None)))
    print("  ok: one byte to a CopyData is the same COPY")


# =============================================================================
# 8. commit_hang_up
# =============================================================================
def test_commit_hang_up_logs_the_commit_and_closes_the_connection() raises:
    var body = _Body(_COMMIT_HANG_UP)
    var log = run_fake_postgres(
        _script(FakePgCopyIn(String(COPY_T), 2), hang_up=True), body
    )
    assert_equal(body.error, "")
    assert_equal(len(body.seen), 1)
    assert_equal(body.seen[0], "lost")
    assert_equal(_statements(log), "BEGIN|COMMIT|")
    assert_equal(log.connections(), 1)
    print("  ok: commit_hang_up records COMMIT and the client sees the stream end")


# =============================================================================
# 9. The log for a connection that sent no COPY
# =============================================================================
def test_the_log_holds_no_rows_for_a_connection_that_never_was() raises:
    var log = FakePgLog()
    assert_equal(len(log.copied_rows(5)), 0)
    assert_equal(log.copy_fails(5), 0)
    assert_true(log.connections() == 0)
    print("  ok: copied_rows and copy_fails are empty for an unknown connection")


def main() raises:
    print("== komira_test_fake_postgres copy in ==")
    test_copy_in_logs_the_tuples_and_answers_the_row_count()
    test_fail_at_answers_the_error_with_constraint_and_column()
    test_fail_at_without_constraint_or_column_carries_neither()
    test_refuse_answers_an_error_instead_of_copy_in_response()
    test_copy_fail_is_counted_and_ends_the_copy()
    test_a_bad_header_is_22p03_and_the_rest_is_dropped()
    test_a_tuple_after_the_trailer_is_22p03()
    test_copy_done_before_the_trailer_is_22p03()
    test_a_tuple_of_the_wrong_field_count_is_22p04()
    test_the_data_stream_may_be_cut_anywhere()
    test_commit_hang_up_logs_the_commit_and_closes_the_connection()
    test_the_log_holds_no_rows_for_a_connection_that_never_was()
    print("== PASSED ==")
