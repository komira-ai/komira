"""db_postgres.wire: pg_copy_in_start, pg_copy_in_send, pg_copy_in_finish and
pg_copy_in_abort, against a fake server.

A loopback TCP connection on a kernel-chosen port (port 0) carries a real
TLS 1.3 session: the server end is an in-process s2n connection holding
http_core's throwaway leaf certificate, the client end is the PgConnection
under test. The server's whole answer is written from bytes built here
before the client acts; the tests then read off the server end what the
client sent, and compare it byte for byte.

What each test holds:

  1. A whole COPY: the client sends the Query, the 19-byte header as one
     CopyData, the tuples as CopyData (nothing for an empty PgCopyRows), the
     trailer as a CopyData and CopyDone; notices and parameter statuses are
     skipped, and the CommandComplete `COPY <n>` is the count returned.
  2. A CopyInResponse in text format (and one with no body) is
     STORAGE_MALFORMED after a CopyFail and ReadyForQuery, the connection
     still open.
  3. An ErrorResponse instead of a CopyInResponse is raised as the
     sqlstate (and the constraint and column when sent), never the
     server's message, after ReadyForQuery.
  4. A result instead of a COPY is STORAGE_MALFORMED after ReadyForQuery;
     messages with no ReadyForQuery give up.
  5. An ErrorResponse after the data is raised by finish after
     ReadyForQuery, the first of two; no CommandComplete count is returned.
  6. abort sends CopyFail with the reason and drops the server's answer.
  7. A connection that is closed refuses send.
"""

from std.pathlib import Path
from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.reactor.socket_setup import close_fd, wait_readable
from async_rt.runtime.tcp_stream import TcpListener, TcpStream
from http_core.tls import (
    TLS_OUTCOME_BLOCKED_ON_READ,
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    TlsConfig,
    TlsConnection,
    tls_init,
)

from db_postgres.wire.connection import PgConnection
from db_postgres.wire.pg_config import PgSite, PgTlsMode
from db_postgres.wire.pg_copy_in import (
    PgCopyRows,
    pg_copy_in_abort,
    pg_copy_in_finish,
    pg_copy_in_send,
    pg_copy_in_start,
)
from db_postgres.wire.pg_tls import PgReactorStream
from db_postgres.wire.pgwire import put_i16_be, put_i32_be

comptime BRT = BlockingRuntime[NoopSink]
comptime LOC = "postgres://localhost:5432/crm"


# -----------------------------------------------------------------------------
# The in-process TLS session
# -----------------------------------------------------------------------------
def _tcp_pair() raises -> Tuple[Int32, Int32]:
    """A connected loopback TCP pair on a kernel-chosen port (port 0):
    (accepted end, connecting end). The caller owns both fds."""
    var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var listener = TcpListener.bind_loopback(port=UInt16(0), backlog=Int32(1))
    var client = TcpStream.connect_loopback[NoopSink](
        reactor, listener.local_port()
    )
    var server = listener.accept[NoopSink](reactor)
    var pair = (server.release_fd(), client.release_fd())
    _ = rt^
    return pair


def _handshake(mut server: TlsConnection, mut client: TlsConnection) raises:
    var sv_done = False
    var cl_done = False
    for _ in range(256):
        var sv_wait = Int32(-1)
        var cl_wait = Int32(-1)
        if not sv_done:
            var o = server.handshake()
            assert_true(o != TLS_OUTCOME_ERROR, "server handshake")
            sv_done = o == TLS_OUTCOME_DONE
            if o == TLS_OUTCOME_BLOCKED_ON_READ:
                sv_wait = server.fd()
        if not cl_done:
            var o = client.handshake()
            assert_true(o != TLS_OUTCOME_ERROR, "client handshake")
            cl_done = o == TLS_OUTCOME_DONE
            if o == TLS_OUTCOME_BLOCKED_ON_READ:
                cl_wait = client.fd()
        if sv_done and cl_done:
            return
        if (sv_done or sv_wait >= 0) and (cl_done or cl_wait >= 0):
            _ = wait_readable(sv_wait, cl_wait, -1)
    assert_true(False, "handshake did not finish in 256 rounds")


def _server_config() raises -> TlsConfig:
    var c = TlsConfig()
    c.load_cert(
        Path("src/http_core/tests/fixtures/tls/leaf_cert.pem").read_text(),
        Path("src/http_core/tests/fixtures/tls/leaf_key.pem").read_text(),
    )
    return c^


def _client_config() raises -> TlsConfig:
    var c = TlsConfig()
    c.wipe_trust()
    c.disable_verify()
    return c^


def _site() -> PgSite:
    return PgSite.of(
        String("localhost"), UInt16(5432), String("crm"), PgTlsMode.verify_full()
    )


struct _Rig(Movable):
    """The server half of one TLS session, and a PgConnection owning the
    client half."""

    var server_config: TlsConfig
    var server: TlsConnection
    var server_fd: Int32
    var conn: Optional[PgConnection]

    def __init__(out self) raises:
        tls_init()
        var fds = _tcp_pair()
        var server_config = _server_config()
        var server = TlsConnection(server_config)
        server.bind_fd(fds[0])
        var client_config = _client_config()
        var client = TlsConnection.new_client(client_config)
        client.bind_fd(fds[1])
        client.set_server_name(String("localhost"))
        _handshake(server, client)
        self.conn = Optional[PgConnection](
            PgConnection(
                PgReactorStream(client_config^, client^, TcpStream(fds[1])),
                _site(),
            )
        )
        self.server_config = server_config^
        self.server = server^
        self.server_fd = fds[0]


def _done(var rig: _Rig):
    var fd = rig.server_fd
    if rig.conn:
        rig.conn.value().close()
    _ = rig^
    close_fd(fd)


def _send(mut server: TlsConnection, data: List[UInt8]) raises:
    var off = 0
    for _ in range(256):
        if off == len(data):
            return
        var res = server.send(Span[UInt8](data)[off : len(data)])
        assert_true(res[0] != TLS_OUTCOME_ERROR, "server send")
        if res[1] > 0:
            off += res[1]
    assert_equal(off, len(data), "server send did not finish")


def _recv_all(mut server: TlsConnection) raises -> List[UInt8]:
    var out = List[UInt8]()
    for _ in range(4096):
        var buf = List[UInt8](capacity=65536)
        var res = server.recv(buf, 65536)
        if res[0] != TLS_OUTCOME_DONE or res[1] <= 0:
            return out^
        for i in range(res[1]):
            out.append(buf[i])
    return out^


def _recv_at_least(
    mut server: TlsConnection, server_fd: Int32, want: Int
) raises -> List[UInt8]:
    """What the client sent, read off the server end once at least `want`
    bytes of it are there: a read takes only what has arrived, and a client's
    loopback write is not in the server's socket when it returns on every
    system, so each read that comes short waits for `server_fd` to have more
    to read. The wait has no time limit, as a wait for an event does not:
    bytes that never come are a hang the test's hang limit names."""
    var out = _recv_all(server)
    for _ in range(64):
        if len(out) >= want:
            return out^
        _ = wait_readable(server_fd, Int32(-1), -1)
        for b in _recv_all(server):
            out.append(b)
    return out^


def _new_rt() raises -> BRT:
    return BRT.new(NoopSink(_placeholder=UInt8(0)))


# -----------------------------------------------------------------------------
# Backend messages and the COPY stream
# -----------------------------------------------------------------------------
def _ascii(mut out: List[UInt8], s: String):
    for c in s.as_bytes():
        out.append(c)


def _msg(mut out: List[UInt8], t: String, body: List[UInt8]):
    out.append(t.as_bytes()[0])
    put_i32_be(out, Int32(len(body) + 4))
    for b in body:
        out.append(b)


def _cstr(s: String) -> List[UInt8]:
    var b = List[UInt8]()
    _ascii(b, s)
    b.append(0)
    return b^


def _ready(mut out: List[UInt8]):
    var z: List[UInt8] = [UInt8(ord("I"))]
    _msg(out, "Z", z)


def _error(mut out: List[UInt8], sqlstate: String):
    var b = List[UInt8]()
    b.append(UInt8(ord("S")))
    _ascii(b, "ERROR")
    b.append(0)
    b.append(UInt8(ord("C")))
    _ascii(b, sqlstate)
    b.append(0)
    b.append(UInt8(ord("M")))
    _ascii(b, "a server message komira does not copy")
    b.append(0)
    b.append(0)
    _msg(out, "E", b)


def _notice(mut out: List[UInt8]):
    _msg(out, "N", _cstr("SNOTICE"))



def _param_status(mut out: List[UInt8]):
    var b = _cstr("server_version")
    for c in _cstr("17.2"):
        b.append(c)
    _msg(out, "S", b)


def _error_fields(
    mut out: List[UInt8], sqlstate: String, constraint: String, column: String
):
    """An ErrorResponse with the `n` and `c` fields set when they are not
    empty, and a message text no refusal may carry."""
    var b = List[UInt8]()
    b.append(UInt8(ord("S")))
    _ascii(b, "ERROR")
    b.append(0)
    b.append(UInt8(ord("C")))
    _ascii(b, sqlstate)
    b.append(0)
    b.append(UInt8(ord("M")))
    _ascii(b, "a server message komira does not copy")
    b.append(0)
    b.append(UInt8(ord("D")))
    _ascii(b, "Failing row contains (a row value)")
    b.append(0)
    if len(constraint.as_bytes()) > 0:
        b.append(UInt8(ord("n")))
        _ascii(b, constraint)
        b.append(0)
    if len(column.as_bytes()) > 0:
        b.append(UInt8(ord("c")))
        _ascii(b, column)
        b.append(0)
    b.append(0)
    _msg(out, "E", b)


def _copy_in_response(mut out: List[UInt8], format: UInt8, ncols: Int):
    var b = List[UInt8]()
    b.append(format)
    put_i16_be(b, Int16(ncols))
    for _ in range(ncols):
        put_i16_be(b, Int16(Int(format)))
    _msg(out, "G", b)


def _complete(mut out: List[UInt8], tag: String):
    _msg(out, "C", _cstr(tag))


def _binary_header() -> List[UInt8]:
    var b: List[UInt8] = [
        0x50, 0x47, 0x43, 0x4F, 0x50, 0x59, 0x0A, 0xFF, 0x0D, 0x0A, 0x00
    ]
    put_i32_be(b, 0)
    put_i32_be(b, 0)
    return b^


def _sent_query(sql: String) -> List[UInt8]:
    """A simple Query message: 'Q', the length, the SQL and its NUL."""
    var out = List[UInt8]()
    out.append(UInt8(ord("Q")))
    put_i32_be(out, Int32(len(sql.as_bytes()) + 5))
    _ascii(out, sql)
    out.append(0)
    return out^


def _sent(t: String, body: List[UInt8]) -> List[UInt8]:
    """A frontend message of type `t` holding `body`."""
    var out = List[UInt8]()
    _msg(out, t, body)
    return out^


def _append(mut out: List[UInt8], more: List[UInt8]):
    for b in more:
        out.append(b)


def _trailer_and_done() -> List[UInt8]:
    var t = List[UInt8]()
    put_i16_be(t, -1)
    var out = _sent("d", t)
    _append(out, _sent("c", List[UInt8]()))
    return out^


def _assert_sent(
    mut rig: _Rig, want: List[UInt8], label: String
) raises:
    """What the client sent is exactly `want`."""
    var got = _recv_at_least(rig.server, rig.server_fd, len(want))
    assert_equal(len(got), len(want), label + ": length")
    for i in range(len(want)):
        assert_equal(got[i], want[i], label + ": byte " + String(i))


def _two_rows() -> PgCopyRows:
    var rows = PgCopyRows()
    rows.begin_row(2)
    rows.int4(Int32(7))
    rows.text(String("a"))
    rows.begin_row(2)
    rows.null()
    rows.text(String("b"))
    return rows^


def _two_rows_bytes() -> List[UInt8]:
    var b = List[UInt8]()
    put_i16_be(b, 2)
    put_i32_be(b, 4)
    put_i32_be(b, 7)
    put_i32_be(b, 1)
    b.append(UInt8(ord("a")))
    put_i16_be(b, 2)
    put_i32_be(b, -1)
    put_i32_be(b, 1)
    b.append(UInt8(ord("b")))
    return b^


comptime COPY_SQL = 'COPY "t" ("a", "b") FROM STDIN (FORMAT binary)'
comptime NO_READY = "PgConnection: did not reach ReadyForQuery"
comptime MALFORMED = "STORAGE_MALFORMED: write postgres://localhost:5432/crm"


def _raised_start(mut rig: _Rig, mut rt: BRT) -> String:
    ref reactor = rt.reactor()
    try:
        pg_copy_in_start[BRT](rig.conn.value(), reactor, String(COPY_SQL))
    except e:
        return String(e)
    return String("")


# =============================================================================
# 1. A whole COPY
# =============================================================================
def test_copy_in_sends_header_tuples_and_trailer() raises:
    var rig = _Rig()
    var r = List[UInt8]()
    _notice(r)
    _param_status(r)
    _copy_in_response(r, 1, 2)
    _notice(r)
    _param_status(r)
    _complete(r, "COPY 2")
    _ready(r)
    _send(rig.server, r)

    var rt = _new_rt()
    ref reactor = rt.reactor()
    pg_copy_in_start[BRT](rig.conn.value(), reactor, String(COPY_SQL))
    var empty = PgCopyRows()
    pg_copy_in_send[BRT](rig.conn.value(), reactor, empty)
    var rows = _two_rows()
    pg_copy_in_send[BRT](rig.conn.value(), reactor, rows)
    assert_equal(rows.byte_length(), 0, "send takes the tuples")
    assert_equal(rows.rows(), 2)
    var count = pg_copy_in_finish[BRT](rig.conn.value(), reactor)
    assert_equal(count, 2)
    assert_false(rig.conn.value().closed())

    var want = _sent_query(COPY_SQL)
    _append(want, _sent("d", _binary_header()))
    _append(want, _sent("d", _two_rows_bytes()))
    _append(want, _trailer_and_done())
    _assert_sent(rig, want, "a whole COPY")
    _done(rig^)
    _ = rt^
    print("  ok: header, tuples, trailer and CopyDone, count returned")


# =============================================================================
# 2. A CopyInResponse the client cannot use
# =============================================================================
def test_start_refuses_a_text_format_copy() raises:
    var rig = _Rig()
    var r = List[UInt8]()
    _copy_in_response(r, 0, 2)
    _error_fields(r, "57014", "", "")
    _ready(r)
    _send(rig.server, r)
    var rt = _new_rt()
    assert_equal(
        _raised_start(rig, rt),
        MALFORMED + ": the server answered the COPY in text format",
    )
    assert_false(rig.conn.value().closed(), "the connection is ready again")
    var want = _sent_query(COPY_SQL)
    var reason = _cstr("komira writes binary COPY only")
    _append(want, _sent("f", reason))
    _assert_sent(rig, want, "a CopyFail")
    _done(rig^)
    _ = rt^
    print("  ok: a text-format CopyInResponse is refused after a CopyFail")


def test_start_refuses_a_copy_response_with_no_body() raises:
    var rig = _Rig()
    var r = List[UInt8]()
    _msg(r, "G", List[UInt8]())
    _error_fields(r, "57014", "", "")
    _ready(r)
    _send(rig.server, r)
    var rt = _new_rt()
    assert_equal(
        _raised_start(rig, rt),
        MALFORMED + ": the server answered the COPY in text format",
    )
    _done(rig^)
    _ = rt^
    print("  ok: a CopyInResponse with no body is refused")


# =============================================================================
# 3. An ErrorResponse instead of a CopyInResponse
# =============================================================================
def test_start_raises_the_servers_refusal() raises:
    var rig = _Rig()
    var r = List[UInt8]()
    _error_fields(r, "42501", "", "")
    _ready(r)
    _send(rig.server, r)
    var rt = _new_rt()
    assert_equal(_raised_start(rig, rt), "PgError[ERROR 42501]")
    assert_false(rig.conn.value().closed())

    var more = List[UInt8]()
    _error_fields(more, "23505", "t_a_key", "a")
    _error_fields(more, "42501", "", "")
    _ready(more)
    _send(rig.server, more)
    assert_equal(
        _raised_start(rig, rt), "PgError[ERROR 23505] constraint=t_a_key column=a"
    )
    _done(rig^)
    _ = rt^
    print("  ok: a refused COPY is raised as sqlstate, constraint and column")


# =============================================================================
# 4. Not a COPY at all
# =============================================================================
def test_start_refuses_a_result_that_is_not_a_copy() raises:
    var rig = _Rig()
    var r = List[UInt8]()
    _complete(r, "SELECT 1")
    _ready(r)
    _send(rig.server, r)
    var rt = _new_rt()
    assert_equal(
        _raised_start(rig, rt), MALFORMED + ": the server did not start a COPY"
    )
    assert_false(rig.conn.value().closed())
    _done(rig^)
    _ = rt^
    print("  ok: a result instead of a COPY is STORAGE_MALFORMED")


def test_start_gives_up_without_ready() raises:
    var rig = _Rig()
    var many = List[UInt8]()
    for _ in range(4096):
        _notice(many)
    _send(rig.server, many)
    var rt = _new_rt()
    assert_equal(_raised_start(rig, rt), NO_READY)

    var rig2 = _Rig()
    var tail = List[UInt8]()
    _complete(tail, "SELECT 1")
    for _ in range(4096):
        _notice(tail)
    _send(rig2.server, tail)
    assert_equal(_raised_start(rig2, rt), NO_READY)
    _done(rig^)
    _done(rig2^)
    _ = rt^
    print("  ok: start gives up on messages with no ReadyForQuery")


# =============================================================================
# 5. An ErrorResponse after the data
# =============================================================================
def test_finish_raises_the_refusal_after_ready() raises:
    var rig = _Rig()
    var r = List[UInt8]()
    _copy_in_response(r, 1, 2)
    _error_fields(r, "23502", "t_a_key", "a")
    _error_fields(r, "40001", "", "")
    _ready(r)
    _send(rig.server, r)
    var rt = _new_rt()
    ref reactor = rt.reactor()
    pg_copy_in_start[BRT](rig.conn.value(), reactor, String(COPY_SQL))
    var rows = _two_rows()
    pg_copy_in_send[BRT](rig.conn.value(), reactor, rows)
    var raised = String("")
    try:
        _ = pg_copy_in_finish[BRT](rig.conn.value(), reactor)
    except e:
        raised = String(e)
    assert_equal(raised, "PgError[ERROR 23502] constraint=t_a_key column=a")
    assert_false(rig.conn.value().closed(), "the connection is ready again")
    _done(rig^)
    _ = rt^
    print("  ok: finish raises the first refusal after ReadyForQuery")


def test_finish_gives_up_without_ready() raises:
    var rig = _Rig()
    var r = List[UInt8]()
    _copy_in_response(r, 1, 2)
    for _ in range(4096):
        _notice(r)
    _send(rig.server, r)
    var rt = _new_rt()
    ref reactor = rt.reactor()
    pg_copy_in_start[BRT](rig.conn.value(), reactor, String(COPY_SQL))
    var raised = String("")
    try:
        _ = pg_copy_in_finish[BRT](rig.conn.value(), reactor)
    except e:
        raised = String(e)
    assert_equal(raised, NO_READY)
    _done(rig^)
    _ = rt^
    print("  ok: finish gives up on messages with no ReadyForQuery")


# =============================================================================
# 6. abort
# =============================================================================
def test_abort_sends_copy_fail_and_drops_the_answer() raises:
    var rig = _Rig()
    var r = List[UInt8]()
    _copy_in_response(r, 1, 2)
    _error_fields(r, "57014", "", "")
    _ready(r)
    _send(rig.server, r)
    var rt = _new_rt()
    ref reactor = rt.reactor()
    pg_copy_in_start[BRT](rig.conn.value(), reactor, String(COPY_SQL))
    var rows = _two_rows()
    pg_copy_in_send[BRT](rig.conn.value(), reactor, rows)
    pg_copy_in_abort[BRT](rig.conn.value(), reactor, String("the write stopped"))
    assert_false(rig.conn.value().closed(), "the connection is ready again")

    var want = _sent_query(COPY_SQL)
    _append(want, _sent("d", _binary_header()))
    _append(want, _sent("d", _two_rows_bytes()))
    _append(want, _sent("f", _cstr("the write stopped")))
    _assert_sent(rig, want, "an aborted COPY")
    _done(rig^)
    _ = rt^
    print("  ok: abort sends CopyFail and drops the server's error")


# =============================================================================
# 7. A closed connection
# =============================================================================
def test_send_on_a_closed_connection_raises() raises:
    var rig = _Rig()
    var rt = _new_rt()
    ref reactor = rt.reactor()
    rig.conn.value().close()
    var rows = _two_rows()
    var raised = String("")
    try:
        pg_copy_in_send[BRT](rig.conn.value(), reactor, rows)
    except e:
        raised = String(e)
    assert_equal(raised, "PgConnection.send_bytes: connection is closed")
    _done(rig^)
    _ = rt^
    print("  ok: send on a closed connection raises")


def main() raises:
    print("== db_postgres.wire pg_copy_in session ==")
    test_copy_in_sends_header_tuples_and_trailer()
    test_start_refuses_a_text_format_copy()
    test_start_refuses_a_copy_response_with_no_body()
    test_start_raises_the_servers_refusal()
    test_start_refuses_a_result_that_is_not_a_copy()
    test_start_gives_up_without_ready()
    test_finish_raises_the_refusal_after_ready()
    test_finish_gives_up_without_ready()
    test_abort_sends_copy_fail_and_drops_the_answer()
    test_send_on_a_closed_connection_raises()
    print("== PASSED ==")
