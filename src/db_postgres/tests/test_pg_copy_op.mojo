"""db_postgres.wire: PgCopyOutOp, pg_describe_columns, the startup's
BackendKeyData and the CancelRequest, against a fake server.

A loopback TCP connection on a kernel-chosen port (port 0) carries a real
TLS 1.3 session: the server end is an in-process s2n connection holding
http_core's throwaway leaf certificate, the client end is the PgConnection
under test. The fake server writes its reply from bytes built here; the
client reads it through a BlockingRuntime reactor. The tests read what the
client sent back off the server end.

What each test holds:

  1. PgCopyOutOp sends the COPY as one simple Query and reads a whole binary
     COPY answer into batches: full batches first, the rest with
     PG_COPY_READY; the connection stays open and ready.
  2. A connection reset mid-COPY (the server closes its socket with the
     client's bytes unread, after a header and a row) ends the op with
     DATABASE_TRANSPORT and closes the connection; the op was pending before.
     An orderly TLS close (close_notify) before the trailer is the same
     failure; send_simple_query on the closed connection raises.
  3. A value the column's type cannot hold ends the op with the refusal and
     closes the connection, since the server is mid-stream.
  4. A cancelled COPY: the startup tail keeps the BackendKeyData, the op
     hands it out, pg_send_cancel sends exactly the 16-byte CancelRequest on
     a connection of its own, and the server's 57014 ErrorResponse ends the
     op with DATABASE_SERVER_ERROR, the connection still open.
  5. pg_describe_columns sends Parse, Describe and Sync for the SELECT and
     returns the RowDescription's columns with their type modifiers; an
     unmapped OID among them is refused by pg_copy_columns; NoData gives no
     columns; a server error raises DATABASE_SERVER_ERROR after
     ReadyForQuery; a truncated RowDescription closes the connection; 4096
     messages with no ReadyForQuery give up.
  6. The startup tail skips ParameterStatus and notices, ignores a
     BackendKeyData too short to hold a process id, raises an
     ErrorResponse, and gives up after 4096 messages; send_bytes on a closed
     connection raises.
"""

from std.pathlib import Path
from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.reactor.socket_setup import close_fd, wait_readable
from async_rt.runtime.tcp_stream import TcpListener, TcpStream
from http_core.tls import (
    TLS_OUTCOME_BLOCKED_ON_READ,
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    TlsConfig,
    TlsConnection,
    last_s2n_errno,
    s2n_strerror_message,
    tls_init,
)

from db_postgres.wire.connection import PgConnection
from db_postgres.wire.pg_binary import put_i64_be
from db_postgres.wire.pg_config import PgSite, PgTlsMode
from db_postgres.wire.pg_copy_frame import (
    PG_COPY_BATCH,
    PG_COPY_ERR,
    PG_COPY_PENDING,
    PG_COPY_READY,
)
from db_postgres.wire.pg_copy_op import (
    PgCopyOutOp,
    pg_describe_columns,
    pg_send_cancel,
)
from db_postgres.wire.pg_copy_types import PgCopyColumn, pg_copy_columns
from db_postgres.wire.pg_tls import PgReactorStream
from db_postgres.wire.pgwire import ColumnDesc, put_i16_be, put_i32_be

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


struct _StreamRig(Movable):
    """The server half of one TLS session, and the client's
    PgReactorStream, as `pg_cancel` opens one."""

    var server_config: TlsConfig
    var server: TlsConnection
    var server_fd: Int32
    var stream: PgReactorStream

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
        self.stream = PgReactorStream(client_config^, client^, TcpStream(fds[1]))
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


def _settled(
    mut op: PgCopyOutOp,
    mut reactor: Reactor[NoopSink],
    client_fd: Int32,
    first: UInt8,
) raises -> UInt8:
    """The op's status once what the server wrote or did has reached the
    client: `first`, the status of a step taken right after the server's
    write or close, when it is not PG_COPY_PENDING, else the status of the
    first poll that is not, each poll taken when `client_fd` has bytes, an
    end of stream or an error to read.

    A step of the op reads only what has arrived and never waits, and a
    loopback write or close is not in the peer's socket when it returns on
    every system (on macOS the segment can still be on its way), so a test
    that steps right after the server acts waits here for what it sent. The
    wait has no time limit, as a wait for an event does not: an op that
    stays pending with nothing more to come is a hang the test's hang limit
    names."""
    var st = first
    for _ in range(64):
        if st != PG_COPY_PENDING:
            return st
        _ = wait_readable(client_fd, Int32(-1), -1)
        st = op.poll[BRT](reactor)
    return st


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


def _copy_out(mut out: List[UInt8], ncols: Int):
    var b = List[UInt8]()
    b.append(1)
    put_i16_be(b, Int16(ncols))
    for _ in range(ncols):
        put_i16_be(b, 1)
    _msg(out, "H", b)


def _header() -> List[UInt8]:
    var b: List[UInt8] = [
        0x50, 0x47, 0x43, 0x4F, 0x50, 0x59, 0x0A, 0xFF, 0x0D, 0x0A, 0x00
    ]
    put_i32_be(b, 0)
    put_i32_be(b, 0)
    return b^


def _int_tuple(v: Int32) -> List[UInt8]:
    """A tuple of one integer field."""
    var b = List[UInt8]()
    put_i16_be(b, 1)
    put_i32_be(b, 4)
    put_i32_be(b, v)
    return b^


def _trailer() -> List[UInt8]:
    var b = List[UInt8]()
    put_i16_be(b, -1)
    return b^


def _copy_tail(mut out: List[UInt8]):
    _msg(out, "d", _trailer())
    _msg(out, "c", List[UInt8]())
    _msg(out, "C", _cstr("COPY 3"))
    _ready(out)


def _cols(oid: UInt32) raises -> List[PgCopyColumn]:
    var d = List[ColumnDesc]()
    d.append(ColumnDesc("v", oid, Int16(1)))
    return pg_copy_columns(d, _site())


comptime COPY_SQL = "COPY (SELECT v FROM t) TO STDOUT (FORMAT binary)"


def _query_text(sent: List[UInt8]) -> String:
    """The SQL of a simple Query message ('Q', length, the text, NUL)."""
    var b = List[UInt8]()
    for i in range(5, len(sent) - 1):
        b.append(sent[i])
    return String(StringSlice(unsafe_from_utf8=Span(b)))


# =============================================================================
# 1. A whole COPY over TLS
# =============================================================================
def test_op_reads_a_copy_in_batches() raises:
    var rig = _Rig()
    var r = List[UInt8]()
    _copy_out(r, 1)
    _msg(r, "d", _header())
    for v in [Int32(7), Int32(-8), Int32(9)]:
        _msg(r, "d", _int_tuple(v))
    _copy_tail(r)
    _send(rig.server, r)

    var rt = _new_rt()
    ref reactor = rt.reactor()
    var cfd = rig.conn.value().stream_fd()
    var op = PgCopyOutOp(rig.conn.take(), _cols(23), 2)
    var st = op.start[BRT](reactor, COPY_SQL)
    assert_equal(_settled(op, reactor, cfd, st), PG_COPY_BATCH)
    assert_true(op.op_id() > 0)
    var b1 = op.take_batch()
    assert_equal(b1.row_count(), 2)
    assert_equal(b1.get_int64(0, 0), 7)
    assert_equal(b1.get_int64(1, 0), -8)
    assert_equal(op.poll[BRT](reactor), PG_COPY_READY)
    var b2 = op.take_batch()
    assert_equal(b2.row_count(), 1)
    assert_equal(b2.get_int64(0, 0), 9)
    assert_equal(op.poll[BRT](reactor), PG_COPY_READY, "a done op stays done")
    assert_equal(op.err_text(), "")

    # 'Q', the length, the SQL and its NUL.
    var sent = _recv_at_least(
        rig.server, rig.server_fd, 6 + len(String(COPY_SQL).as_bytes())
    )
    assert_equal(sent[0], UInt8(ord("Q")))
    assert_equal(_query_text(sent), COPY_SQL)
    rig.conn = Optional[PgConnection](op.into_connection())
    assert_false(rig.conn.value().closed())
    _done(rig^)
    _ = rt^
    print("  ok: a COPY over TLS, in batches")


# =============================================================================
# 2. A reset mid-COPY
# =============================================================================
def test_reset_mid_copy_is_a_transport_failure() raises:
    var rig = _Rig()
    var r = List[UInt8]()
    _copy_out(r, 1)
    _msg(r, "d", _header())
    _msg(r, "d", _int_tuple(1))
    _send(rig.server, r)

    var rt = _new_rt()
    ref reactor = rt.reactor()
    var cfd = rig.conn.value().stream_fd()
    var op = PgCopyOutOp(rig.conn.take(), _cols(23), 100)
    assert_equal(op.start[BRT](reactor, COPY_SQL), PG_COPY_PENDING)
    # The server goes away with the client's Query unread: a reset, or an end
    # of stream where the system sends no reset; either ends the COPY.
    close_fd(rig.server_fd)
    var st = op.poll[BRT](reactor)
    assert_equal(_settled(op, reactor, cfd, st), PG_COPY_ERR)
    assert_equal(
        op.err_text(),
        "DATABASE_TRANSPORT: copy " + LOC + ": the connection ended mid-COPY",
    )
    rig.conn = Optional[PgConnection](op.into_connection())
    assert_true(rig.conn.value().closed())
    _ = rig^
    _ = rt^
    print("  ok: a reset mid-COPY is DATABASE_TRANSPORT and closes")


def test_close_notify_mid_copy_is_a_transport_failure() raises:
    var rig = _Rig()
    var r = List[UInt8]()
    _copy_out(r, 1)
    _msg(r, "d", _header())
    _send(rig.server, r)
    # An orderly TLS close (close_notify) before the COPY's trailer.
    _ = rig.server.shutdown()

    var rt = _new_rt()
    ref reactor = rt.reactor()
    var cfd = rig.conn.value().stream_fd()
    var op = PgCopyOutOp(rig.conn.take(), _cols(23), 100)
    var st = op.start[BRT](reactor, COPY_SQL)
    assert_equal(_settled(op, reactor, cfd, st), PG_COPY_ERR)
    assert_equal(
        op.err_text(),
        "DATABASE_TRANSPORT: copy " + LOC + ": the connection ended mid-COPY",
    )
    rig.conn = Optional[PgConnection](op.into_connection())
    assert_true(rig.conn.value().closed())
    var raised = String("")
    try:
        rig.conn.value().send_simple_query[BRT](reactor, String("SELECT 1"))
    except e:
        raised = String(e)
    assert_equal(raised, "PgConnection.send_simple_query: connection is closed")
    _done(rig^)
    _ = rt^
    print("  ok: a close_notify mid-COPY is DATABASE_TRANSPORT and closes")


# =============================================================================
# 3. A value refusal closes the connection
# =============================================================================
def test_value_refusal_closes_the_connection() raises:
    var rig = _Rig()
    var r = List[UInt8]()
    _copy_out(r, 1)
    _msg(r, "d", _header())
    _msg(r, "d", _int_tuple(Int32.MAX))  # a date column's infinity
    _copy_tail(r)
    _send(rig.server, r)

    var rt = _new_rt()
    ref reactor = rt.reactor()
    var cfd = rig.conn.value().stream_fd()
    var op = PgCopyOutOp(rig.conn.take(), _cols(1082), 100)
    var st = op.start[BRT](reactor, COPY_SQL)
    assert_equal(_settled(op, reactor, cfd, st), PG_COPY_ERR)
    assert_equal(
        op.err_text(),
        "DATABASE_VALUE_UNREPRESENTABLE: copy "
        + LOC
        + " column=v: infinity in a date column",
    )
    rig.conn = Optional[PgConnection](op.into_connection())
    assert_true(rig.conn.value().closed())
    _done(rig^)
    _ = rt^
    print("  ok: a value refusal ends the op and closes the connection")


# =============================================================================
# 4. Cancel
# =============================================================================
def test_cancel_sends_the_cancel_request() raises:
    var rig = _Rig()
    var rt = _new_rt()
    ref reactor = rt.reactor()

    # The startup's tail: a parameter, the BackendKeyData, ReadyForQuery.
    var tail = List[UInt8]()
    var param = _cstr("server_version")
    for b in _cstr("17.2"):
        param.append(b)
    _msg(tail, "S", param)
    var key = List[UInt8]()
    put_i32_be(key, 4242)
    var secret: List[UInt8] = [0xDE, 0xAD, 0xBE, 0xEF]
    for b in secret:
        key.append(b)
    _msg(tail, "K", key)
    _ready(tail)
    _send(rig.server, tail)
    rig.conn.value().read_startup_tail[BRT](reactor)

    var r = List[UInt8]()
    _copy_out(r, 1)
    _msg(r, "d", _header())
    _msg(r, "d", _int_tuple(5))
    _send(rig.server, r)
    var client_fd = rig.conn.value().stream_fd()
    var op = PgCopyOutOp(rig.conn.take(), _cols(23), 100)
    assert_equal(op.start[BRT](reactor, COPY_SQL), PG_COPY_PENDING)

    var got = op.cancel_key()
    assert_true(Bool(got))
    var k = got.take()
    assert_equal(k.pid, 4242)
    var cancel = _StreamRig()
    pg_send_cancel[BRT](cancel.stream, reactor, k)
    var sent = _recv_at_least(cancel.server, cancel.server_fd, 16)
    var want: List[UInt8] = [
        0, 0, 0, 16, 0x04, 0xD2, 0x16, 0x2E, 0, 0, 0x10, 0x92, 0xDE, 0xAD,
        0xBE, 0xEF,
    ]
    assert_equal(len(sent), len(want))
    for i in range(len(want)):
        assert_equal(sent[i], want[i], "CancelRequest byte " + String(i))
    var cfd = cancel.server_fd
    _ = cancel^
    close_fd(cfd)

    var answer = List[UInt8]()
    _error(answer, "57014")
    _ready(answer)
    _send(rig.server, answer)
    var st = op.poll[BRT](reactor)
    assert_equal(_settled(op, reactor, client_fd, st), PG_COPY_ERR)
    assert_equal(
        op.err_text(), "DATABASE_SERVER_ERROR: copy " + LOC + " sqlstate=57014"
    )
    rig.conn = Optional[PgConnection](op.into_connection())
    assert_false(rig.conn.value().closed())
    _done(rig^)
    _ = rt^
    print("  ok: a cancelled COPY sends CancelRequest and ends 57014")


# =============================================================================
# 5. pg_describe_columns
# =============================================================================
def _field_desc(mut b: List[UInt8], name: String, oid: UInt32, typmod: Int32):
    _ascii(b, name)
    b.append(0)
    put_i32_be(b, 0)  # table OID
    put_i16_be(b, 0)  # attnum
    put_i32_be(b, Int32(oid))
    put_i16_be(b, -1)  # type size
    put_i32_be(b, typmod)
    put_i16_be(b, 0)  # format code


def _raised_describe(mut rig: _Rig, mut rt: BRT) -> String:
    ref reactor = rt.reactor()
    try:
        _ = pg_describe_columns[BRT](rig.conn.value(), reactor, String("SELECT 1"))
    except e:
        return String(e)
    return String("")


def test_describe_returns_columns_with_type_modifiers() raises:
    var rig = _Rig()
    var r = List[UInt8]()
    _msg(r, "1", List[UInt8]())
    var pd = List[UInt8]()
    put_i16_be(pd, 0)
    _msg(r, "t", pd)
    var rd = List[UInt8]()
    put_i16_be(rd, 3)
    _field_desc(rd, "id", 20, -1)
    _field_desc(rd, "amount", 1700, Int32(((12 << 16) | 2) + 4))
    _field_desc(rd, "spot", 600, -1)
    _msg(r, "T", rd)
    _notice(r)
    _ready(r)
    _send(rig.server, r)

    var rt = _new_rt()
    ref reactor = rt.reactor()
    var sql = String("SELECT id, amount, spot FROM t")
    var cols = pg_describe_columns[BRT](rig.conn.value(), reactor, sql)
    assert_equal(len(cols), 3)
    assert_equal(cols[0].name, "id")
    assert_equal(cols[0].type_oid, 20)
    assert_equal(cols[0].type_modifier, -1)
    assert_equal(cols[1].type_modifier, Int32(((12 << 16) | 2) + 4))
    var raised = String("")
    try:
        _ = pg_copy_columns(cols, rig.conn.value().site())
    except e:
        raised = String(e)
    assert_equal(
        raised,
        "DATABASE_TYPE_UNSUPPORTED: copy "
        + LOC
        + " column=spot: Postgres type 'point', which komira does not read",
    )
    var sent = _recv_at_least(
        rig.server, rig.server_fd, 6 + len(sql.as_bytes())
    )
    assert_equal(sent[0], UInt8(ord("P")), "Parse first")
    # Parse: 'P', length, the unnamed statement (one NUL), then the SQL.
    var text = List[UInt8]()
    for i in range(6, 6 + len(sql.as_bytes())):
        text.append(sent[i])
    assert_equal(String(StringSlice(unsafe_from_utf8=Span(text))), sql)
    _done(rig^)
    _ = rt^
    print("  ok: describe returns columns and type modifiers")


def test_describe_no_data_error_and_truncation() raises:
    var rig = _Rig()
    var rt = _new_rt()
    ref reactor = rt.reactor()
    var nodata = List[UInt8]()
    _msg(nodata, "1", List[UInt8]())
    _msg(nodata, "n", List[UInt8]())
    _ready(nodata)
    _send(rig.server, nodata)
    var none = pg_describe_columns[BRT](rig.conn.value(), reactor, String("SET x = 1"))
    assert_equal(len(none), 0)

    var err = List[UInt8]()
    _error(err, "42P01")
    _ready(err)
    _send(rig.server, err)
    assert_equal(
        _raised_describe(rig, rt),
        "DATABASE_SERVER_ERROR: describe " + LOC + " sqlstate=42P01",
    )
    assert_false(rig.conn.value().closed(), "a server error leaves it ready")

    var many = List[UInt8]()
    for _ in range(4096):
        _notice(many)
    _send(rig.server, many)
    assert_equal(
        _raised_describe(rig, rt), "PgConnection: did not reach ReadyForQuery"
    )

    var rig2 = _Rig()
    var cut = List[UInt8]()
    var rd = List[UInt8]()
    put_i16_be(rd, 2)
    _field_desc(rd, "id", 20, -1)
    _msg(cut, "T", rd)
    _ready(cut)
    _send(rig2.server, cut)
    assert_equal(
        _raised_describe(rig2, rt),
        "pgwire: RowDescription truncated: field 1 of 2 has no NUL-terminated"
        + " name",
    )
    assert_true(rig2.conn.value().closed())
    _done(rig^)
    _done(rig2^)
    _ = rt^
    print("  ok: describe: NoData, a server error, the cap, truncation")


# =============================================================================
# 6. The startup tail and send_bytes
# =============================================================================
def _raised_tail(mut rig: _Rig, mut rt: BRT) -> String:
    ref reactor = rt.reactor()
    try:
        rig.conn.value().read_startup_tail[BRT](reactor)
    except e:
        return String(e)
    return String("")


def test_startup_tail_edges() raises:
    var rig = _Rig()
    var rt = _new_rt()
    assert_false(Bool(rig.conn.value().cancel_key()), "no key before startup")
    var short = List[UInt8]()
    var three: List[UInt8] = [0, 0, 1]
    _msg(short, "K", three)
    _notice(short)
    _ready(short)
    _send(rig.server, short)
    assert_equal(_raised_tail(rig, rt), "")
    assert_false(Bool(rig.conn.value().cancel_key()), "a short key is not kept")

    var err = List[UInt8]()
    _error(err, "28P01")
    _send(rig.server, err)
    assert_equal(
        _raised_tail(rig, rt),
        "PgError[ERROR 28P01]: a server message komira does not copy",
    )

    var many = List[UInt8]()
    for _ in range(4096):
        _notice(many)
    _send(rig.server, many)
    assert_equal(
        _raised_tail(rig, rt), "PgConnection: did not reach ReadyForQuery"
    )

    rig.conn.value().close()
    var raised = String("")
    try:
        var b: List[UInt8] = [1]
        rig.conn.value().send_bytes[BRT](rt.reactor(), Span[UInt8](b))
    except e:
        raised = String(e)
    assert_equal(raised, "PgConnection.send_bytes: connection is closed")
    _done(rig^)
    _ = rt^
    print("  ok: startup tail edges; send_bytes on a closed connection")


def main() raises:
    print("== db_postgres.wire PgCopyOutOp, describe, cancel ==")
    test_op_reads_a_copy_in_batches()
    test_reset_mid_copy_is_a_transport_failure()
    test_close_notify_mid_copy_is_a_transport_failure()
    test_value_refusal_closes_the_connection()
    test_cancel_sends_the_cancel_request()
    test_describe_returns_columns_with_type_modifiers()
    test_describe_no_data_error_and_truncation()
    test_startup_tail_edges()
    print("== PASSED ==")
