"""mysql_wire: COM_STMT_PREPARE and COM_QUIT against an in-process fake
server, with no database server.

The fake is the one of test_query.mojo (each welded test is built from its
own file): the accepted end of a loopback TCP connection on a kernel-chosen
port, running a script the test writes from the MySQL protocol pages, with
the TLS session verified against http_core's test root. Each test first logs
in (the server answers the login with OK), then prepares.

What each test holds:

  1. A statement with result columns: the exact COM_STMT_PREPARE packet and
     the COM_STMT_CLOSE packet sent after the last EOF (sequence id 0, the
     statement id), every field of the columns read, and the connection idle
     for a query after.
  2. A statement with parameters: their definitions and EOF are read and
     skipped, the result columns after them are kept.
  3. A statement with no columns (and one with neither parameters nor
     columns): the close follows the PREPARE_OK or the parameters' EOF, and
     `columns()` is empty.
  4. A server ERR answer is DATABASE_SERVER_ERROR with its number and SQLSTATE
     and not its text; the connection is idle and takes a query after it.
  5. A PREPARE_OK cut short or longer than its layout, not a PREPARE_OK, a
     parameter or column definition cut short, a definition's place taken by
     a row, an EOF of the wrong shape, an ERR cut short, a sequence id out of
     order, and an empty packet are STORAGE_MALFORMED and break the
     connection.
  6. The transport closing mid-answer, and a socket that refuses the
     statement, is DATABASE_TRANSPORT.
  7. Quit: the exact COM_QUIT packet is sent, poll returns MYSQL_DONE, and
     poll, start_query, start_prepare, start_quit and poll_connect are refused
     by their messages after it.
  8. Calls out of order: a prepare or a quit while a query or a prepare is in
     flight, and before the login.
"""

from std.ffi import external_call
from std.pathlib import Path
from std.sys.info import CompilationTarget
from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.socket_io import errno_is_would_block, try_recv, try_send
from async_rt.reactor.socket_setup import (
    close_fd,
    socket_unsent_bytes,
    wait_readable,
)
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.tcp_stream import TcpListener, TcpStream
from http_core.tls import (
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    TlsConfig,
    TlsConnection,
    tls_init,
)

from mysql_wire import (
    MYSQL_COLUMNS,
    MYSQL_CONNECTED,
    MYSQL_DONE,
    MYSQL_ROW,
    MYSQL_WANT_READ,
    MYSQL_WANT_WRITE,
    MysqlConnection,
    MysqlLocation,
    MysqlTextRow,
)

comptime BRT = BlockingRuntime[NoopSink]

comptime _SEND: UInt8 = 0
comptime _RECV: UInt8 = 1
comptime _TLS: UInt8 = 2
comptime _CLOSE: UInt8 = 3
comptime _NOTIFY: UInt8 = 4
comptime _RESET: UInt8 = 5

comptime CRED = "uri.0123456789abcdef"

# Server capabilities: every flag of a MySQL 8 server.
comptime ALL_CAPS: UInt32 = 0xDFFFFFFF


# -----------------------------------------------------------------------------
# Sockets and TLS fixtures
# -----------------------------------------------------------------------------
def _fixture(name: String) raises -> String:
    return Path("src/http_core/tests/fixtures/tls/" + name).read_text()


def _tcp_pair() raises -> Tuple[Int32, Int32]:
    """A connected loopback TCP pair on a kernel-chosen port, both ends
    non-blocking: (accepted end, connecting end)."""
    var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var listener = TcpListener.bind_loopback(port=UInt16(0), backlog=Int32(1))
    var client = TcpStream.connect_loopback[NoopSink](reactor, listener.local_port())
    var server = listener.accept[NoopSink](reactor)
    var pair = (server.release_fd(), client.release_fd())
    _ = rt^
    return pair


def _linger_option() -> Tuple[Int32, Int32]:
    """(SOL_SOCKET, SO_LINGER) for the target; any other OS fails to build."""
    comptime assert (
        CompilationTarget.is_linux() or CompilationTarget.is_macos()
    ), "SOL_SOCKET and SO_LINGER are known for Linux and macOS only"
    comptime if CompilationTarget.is_linux():
        return (Int32(1), Int32(13))
    return (Int32(0xFFFF), Int32(0x80))


def _reset_fd(fd: Int32) raises:
    """Close `fd` so the peer sees a reset: SO_LINGER {on, 0}, then close."""
    var linger = Array[Int32, 2](fill=Int32(0))
    linger[0] = Int32(1)
    var option = _linger_option()
    # SAFETY: `linger` is an 8-byte local (struct linger: two ints) that
    # outlives the call; the kernel copies it.
    var rc = external_call["setsockopt", Int32](
        fd, option[0], option[1], linger.unsafe_ptr(), UInt32(8)
    )
    assert_equal(rc, Int32(0), "setsockopt(SO_LINGER) failed")
    close_fd(fd)


def _shut_write(fd: Int32):
    """shutdown(fd, SHUT_WR): later writes on `fd` fail with EPIPE."""
    _ = external_call["shutdown", Int32](fd, Int32(1))


# -----------------------------------------------------------------------------
# The fake server
# -----------------------------------------------------------------------------
struct _Fake(Movable):
    """The server end: runs its steps in order, as far as the socket allows
    without blocking, and records every packet it reads."""

    var fd: Int32
    var config: TlsConfig
    var tls: Optional[TlsConnection]
    var kinds: List[UInt8]
    var datas: List[List[UInt8]]
    var at: Int
    var off: Int
    var rx: List[UInt8]
    var got: List[List[UInt8]]

    def __init__(out self, fd: Int32) raises:
        tls_init()
        var config = TlsConfig()
        config.load_cert(_fixture("leaf_cert.pem"), _fixture("leaf_key.pem"))
        self.fd = fd
        self.config = config^
        self.tls = None
        self.kinds = List[UInt8]()
        self.datas = List[List[UInt8]]()
        self.at = 0
        self.off = 0
        self.rx = List[UInt8]()
        self.got = List[List[UInt8]]()

    def add(mut self, kind: UInt8, var data: List[UInt8] = List[UInt8]()):
        self.kinds.append(kind)
        self.datas.append(data^)

    def send(mut self, var data: List[UInt8]):
        self.add(_SEND, data^)

    def recv(mut self, n: Int = 1):
        for _ in range(n):
            self.add(_RECV)

    def waits_read(self) -> Bool:
        return self.at < len(self.kinds) and (
            self.kinds[self.at] == _RECV or self.kinds[self.at] == _TLS
        )

    def _whole_packet(mut self) -> Bool:
        if len(self.rx) < 4:
            return False
        var n = Int(self.rx[0]) | (Int(self.rx[1]) << 8) | (Int(self.rx[2]) << 16)
        if len(self.rx) < 4 + n:
            return False
        var packet = List[UInt8]()
        packet.extend(Span(self.rx)[0 : 4 + n])
        var rest = List[UInt8]()
        rest.extend(Span(self.rx)[4 + n :])
        self.rx = rest^
        self.got.append(packet^)
        return True

    def _read_some(mut self) raises -> Bool:
        var buf = List[UInt8](length=65536, fill=UInt8(0))
        if self.tls:
            var r = self.tls.value().recv_into_span(Span(buf))
            if r[0] != TLS_OUTCOME_DONE:
                assert_true(r[0] != TLS_OUTCOME_ERROR, "fake: TLS read failed")
                return False
            assert_true(r[1] > 0, "fake: the client closed TLS")
            self.rx.extend(Span(buf)[0 : r[1]])
            return True
        # Before TLS, read no further than the packet being taken: the bytes
        # after it (the client's TLS ClientHello after its SSLRequest) stay in
        # the socket for the TLS step.
        var need = 4 - len(self.rx)
        if need <= 0:
            var size = Int(self.rx[0]) | (Int(self.rx[1]) << 8) | (Int(self.rx[2]) << 16)
            need = 4 + size - len(self.rx)
        var n = try_recv(self.fd, Span(buf)[0 : min(need, len(buf))])
        if n < Int64(0):
            assert_true(errno_is_would_block(Int32(-Int(n))), "fake: read failed")
            return False
        assert_true(n > Int64(0), "fake: the client closed")
        self.rx.extend(Span(buf)[0 : Int(n)])
        return True

    def step(mut self) raises -> Bool:
        """Run steps until one would block; True when any byte moved or a
        step finished."""
        var moved = False
        while self.at < len(self.kinds):
            var kind = self.kinds[self.at]
            if kind == _SEND:
                var total = len(self.datas[self.at])
                if self.off < total:
                    var chunk = List[UInt8]()
                    chunk.extend(Span(self.datas[self.at])[self.off : min(total, self.off + 65536)])
                    var sent: Int
                    if self.tls:
                        var r = self.tls.value().send(Span(chunk))
                        assert_true(r[0] != TLS_OUTCOME_ERROR, "fake: TLS send failed")
                        sent = r[1]
                    else:
                        var n = try_send(self.fd, Span(chunk))
                        if n < Int64(0):
                            assert_true(errno_is_would_block(Int32(-Int(n))), "fake: send failed")
                            n = 0
                        sent = Int(n)
                    if sent == 0:
                        return moved
                    self.off += sent
                    moved = True
                    continue
                self.off = 0
            elif kind == _RECV:
                if not self._whole_packet():
                    if not self._read_some():
                        return moved
                    moved = True
                    continue
            elif kind == _TLS:
                if not self.tls:
                    var conn = TlsConnection(self.config)
                    conn.bind_fd(self.fd)
                    self.tls = conn^
                var o = self.tls.value().handshake()
                if o == TLS_OUTCOME_ERROR:
                    # The client refused the session (a test of a failed
                    # handshake): the script stops here.
                    self.at = len(self.kinds)
                    return True
                if o != TLS_OUTCOME_DONE:
                    return moved
            elif kind == _CLOSE:
                self.tls = None
                close_fd(self.fd)
                self.fd = -1
            elif kind == _NOTIFY:
                _ = self.tls.value().shutdown()
            else:
                self.tls = None
                _reset_fd(self.fd)
                self.fd = -1
            self.at += 1
            moved = True
        return moved

    def close(mut self):
        self.tls = None
        if self.fd >= 0:
            close_fd(self.fd)
            self.fd = -1


def _turn(mut fake: _Fake, client_fd: Int32, want: UInt8) raises:
    """Let the fake move; when it cannot, wait until either end has
    something to read."""
    if fake.step():
        return
    var server_fd = fake.fd if fake.waits_read() else Int32(-1)
    var cfd = client_fd if want == MYSQL_WANT_READ else Int32(-1)
    if server_fd < 0 and cfd < 0:
        return
    if server_fd < 0 and fake.at == len(fake.kinds) and fake.fd >= 0:
        # The script has ended: only bytes already on their way can wake
        # the client, so a client still waiting once they have all arrived
        # is a script that is wrong. Loopback delivery is not instant: wait
        # until the client's end has every byte the fake sent.
        while socket_unsent_bytes(fake.fd) > 0:
            _ = wait_readable(Int32(-1), cfd, 0)
        assert_true(
            wait_readable(Int32(-1), cfd, 0),
            "the fake's script ended while the client waits to read",
        )
        return
    _ = wait_readable(server_fd, cfd, -1)


def _connect(mut conn: MysqlConnection, mut fake: _Fake, password: String) raises -> String:
    """Drive the connect to its end: the empty string when connected, else
    the message of what it raised."""
    for _ in range(100000):
        var r: UInt8
        try:
            r = conn.poll_connect(password.as_bytes())
        except e:
            return String(e)
        if r == MYSQL_CONNECTED:
            return String("")
        _turn(fake, conn.fd(), r)
    raise Error("the connect did not finish")


struct _Rig(Movable):
    var fake: _Fake
    var conn: MysqlConnection

    def __init__(
        out self,
        host: String = "localhost",
        database: String = "shop",
        user: String = "app",
        trust: Optional[String] = None,
        use_test_root: Bool = True,
    ) raises:
        var fds = _tcp_pair()
        self.fake = _Fake(fds[0])
        var roots: Optional[String] = None
        if trust:
            roots = trust.value().copy()
        elif use_test_root:
            roots = _fixture("root_ca.pem")
        self.conn = MysqlConnection(
            TcpStream(fds[1]),
            MysqlLocation(host.copy(), UInt16(3306), database.copy()),
            user.copy(),
            String(CRED),
            roots^,
        )


# -----------------------------------------------------------------------------
# Bytes from the protocol pages
# -----------------------------------------------------------------------------
def _le(mut out: List[UInt8], v: UInt64, n: Int):
    for i in range(n):
        out.append(UInt8((v >> UInt64(8 * i)) & 0xFF))


def _ascii(mut out: List[UInt8], s: String):
    out.extend(s.as_bytes())


def _z(mut out: List[UInt8], s: String):
    _ascii(out, s)
    out.append(0)


def _packet(seq: Int, payload: List[UInt8]) -> List[UInt8]:
    var out = List[UInt8]()
    _le(out, UInt64(len(payload)), 3)
    out.append(UInt8(seq & 0xFF))
    out.extend(Span(payload))
    return out^


def _nonce(first: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(20):
        out.append(UInt8(first + i))
    return out^


def _greeting_payload(caps: UInt32, protocol: UInt8 = 10) -> List[UInt8]:
    """Protocol::HandshakeV10 with the nonce 0x01..0x14."""
    var nonce = _nonce(1)
    var p = List[UInt8]()
    p.append(protocol)
    _z(p, "8.4.3")
    _le(p, 7, 4)  # connection id
    p.extend(Span(nonce)[0:8])
    p.append(0)  # filler
    _le(p, UInt64(caps & 0xFFFF), 2)
    p.append(255)  # character set
    _le(p, 2, 2)  # status: autocommit
    _le(p, UInt64(caps >> 16), 2)
    p.append(21)  # auth_plugin_data_len
    for _ in range(10):
        p.append(0)
    p.extend(Span(nonce)[8:20])
    p.append(0)
    _z(p, "caching_sha2_password")
    return p^


def _greeting(caps: UInt32 = ALL_CAPS) -> List[UInt8]:
    return _packet(0, _greeting_payload(caps))


def _head(data: List[UInt8], n: Int) -> List[UInt8]:
    """The first `n` bytes of `data`."""
    var out = List[UInt8]()
    out.extend(Span(data)[0:n])
    return out^


def _bytes(*values: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for v in values:
        out.append(UInt8(v))
    return out^


def _ok() -> List[UInt8]:
    """OK: no rows, no insert id, autocommit, no warnings."""
    return _bytes(0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00)


def _err(number: Int, sqlstate: String, text: String) -> List[UInt8]:
    var p = List[UInt8]()
    p.append(0xFF)
    _le(p, UInt64(number), 2)
    _ascii(p, "#" + sqlstate)
    _ascii(p, text)
    return p^


def _upto_tls(mut fake: _Fake):
    """The greeting, the SSLRequest read, the TLS handshake."""
    fake.send(_greeting())
    fake.recv()
    fake.add(_TLS)


# -----------------------------------------------------------------------------
# Logged in, then the query's answers
# -----------------------------------------------------------------------------
def _open() raises -> _Rig:
    """A rig whose connection is logged in (the server answers OK)."""
    var rig = _Rig()
    _upto_tls(rig.fake)
    rig.fake.recv()
    rig.fake.send(_packet(3, _ok()))
    assert_equal(_connect(rig.conn, rig.fake, "s3cret"), "")
    return rig^


def _poll(mut rig: _Rig) raises -> UInt8:
    """The next event that is not a wait."""
    for _ in range(1000000):
        var r = rig.conn.poll()
        if r != MYSQL_WANT_READ and r != MYSQL_WANT_WRITE:
            return r
        _turn(rig.fake, rig.conn.fd(), r)
    raise Error("the query did not finish")


def _poll_error(mut rig: _Rig) raises -> String:
    """Poll until the query raises, with no event before; its message."""
    for _ in range(1000000):
        var r: UInt8
        try:
            r = rig.conn.poll()
        except e:
            return String(e)
        if r != MYSQL_WANT_READ and r != MYSQL_WANT_WRITE:
            raise Error("the query returned an event instead of raising")
        _turn(rig.fake, rig.conn.fd(), r)
    raise Error("the query did not raise")


def _query(mut rig: _Rig, sql: String) raises:
    rig.conn.start_query(sql)


def _lenenc(mut out: List[UInt8], n: Int):
    if n < 251:
        out.append(UInt8(n))
    elif n < 0x10000:
        out.append(0xFC)
        _le(out, UInt64(n), 2)
    elif n < 0x1000000:
        out.append(0xFD)
        _le(out, UInt64(n), 3)
    else:
        out.append(0xFE)
        _le(out, UInt64(n), 8)


def _lstr(mut out: List[UInt8], s: String):
    _lenenc(out, s.byte_length())
    _ascii(out, s)


def _column(name: String, type_code: Int, flags: Int, charset: Int, length: Int, decimals: Int) -> List[UInt8]:
    """Protocol::ColumnDefinition41 of a column of table shop.items."""
    var p = List[UInt8]()
    _lstr(p, "def")
    _lstr(p, "shop")
    _lstr(p, "i")
    _lstr(p, "items")
    _lstr(p, name)
    _lstr(p, "c_" + name)
    p.append(0x0C)
    _le(p, UInt64(charset), 2)
    _le(p, UInt64(length), 4)
    p.append(UInt8(type_code))
    _le(p, UInt64(flags), 2)
    p.append(UInt8(decimals))
    p.append(0)
    p.append(0)
    return p^


def _eof(status: Int = 0x0002) -> List[UInt8]:
    var p = List[UInt8]()
    p.append(0xFE)
    _le(p, 0, 2)
    _le(p, UInt64(status), 2)
    return p^


def _com_query(sql: String) -> List[UInt8]:
    var p = List[UInt8]()
    p.append(0x03)
    _ascii(p, sql)
    return p^


def _one_column_head(mut fake: _Fake):
    """Read the query; one column, its EOF (sequence ids 1 to 3)."""
    fake.recv()
    fake.send(_packet(1, _bytes(0x01)))
    fake.send(_packet(2, _column("v", 253, 0, 255, 1024, 0)))
    fake.send(_packet(3, _eof()))


def _text_row(*values: String) -> List[UInt8]:
    var p = List[UInt8]()
    for v in values:
        _lstr(p, v)
    return p^



# -----------------------------------------------------------------------------
# Prepare
# -----------------------------------------------------------------------------
comptime PLOC = "query mysql://localhost:3306/shop"
comptime NEEDS_IDLE = " needs a connected connection with no query in flight"


def _com_stmt_prepare(sql: String) -> List[UInt8]:
    var p = List[UInt8]()
    p.append(0x16)
    _ascii(p, sql)
    return p^


def _com_stmt_close(statement_id: Int) -> List[UInt8]:
    var p = List[UInt8]()
    p.append(0x19)
    _le(p, UInt64(statement_id), 4)
    return p^


def _prepare_ok(statement_id: Int, columns: Int, params: Int) -> List[UInt8]:
    var p = List[UInt8]()
    p.append(0x00)
    _le(p, UInt64(statement_id), 4)
    _le(p, UInt64(columns), 2)
    _le(p, UInt64(params), 2)
    p.append(0x00)
    _le(p, 0, 2)
    return p^


def _drain(mut rig: _Rig, packets: Int) raises:
    """Let the fake read until it holds `packets` packets of the client."""
    for _ in range(100000):
        if len(rig.fake.got) >= packets:
            return
        if not rig.fake.step():
            _ = wait_readable(rig.fake.fd, Int32(-1), -1)
    raise Error("the fake did not read the client's packets")


def _prepare(mut rig: _Rig, sql: String) raises:
    rig.conn.start_prepare(sql)


def _prepare_raises(mut rig: _Rig) -> String:
    try:
        rig.conn.start_prepare(String("SELECT 1"))
    except e:
        return String(e)
    return String("")


def _query_raises(mut rig: _Rig) -> String:
    try:
        rig.conn.start_query(String("DO 1"))
    except e:
        return String(e)
    return String("")


def _quit_raises(mut rig: _Rig) -> String:
    try:
        rig.conn.start_quit()
    except e:
        return String(e)
    return String("")


def _poll_raises(mut rig: _Rig) -> String:
    try:
        _ = rig.conn.poll()
    except e:
        return String(e)
    return String("")


def test_prepare_reads_the_result_columns_and_closes_the_statement() raises:
    var rig = _open()
    var sql = String("SELECT id, name, price FROM items")
    _prepare(rig, sql)
    rig.fake.recv()
    rig.fake.send(_packet(1, _prepare_ok(7, 3, 0)))
    rig.fake.send(_packet(2, _column("id", 3, 0x4203, 63, 11, 0)))
    rig.fake.send(_packet(3, _column("name", 253, 0, 255, 400, 0)))
    rig.fake.send(_packet(4, _column("price", 246, 0x1001, 63, 10, 2)))
    rig.fake.send(_packet(5, _eof()))
    rig.fake.recv()
    assert_equal(_poll(rig), MYSQL_DONE)
    _drain(rig, 4)
    assert_true(rig.fake.got[2] == _packet(0, _com_stmt_prepare(sql)))
    assert_true(rig.fake.got[3] == _packet(0, _com_stmt_close(7)))
    var cols = rig.conn.columns()
    assert_equal(len(cols), 3)
    assert_equal(cols[0].schema, "shop")
    assert_equal(cols[0].org_table, "items")
    assert_equal(cols[0].name, "id")
    assert_equal(cols[0].charset, UInt16(63))
    assert_equal(cols[0].length, UInt32(11))
    assert_equal(cols[0].type_code, UInt8(3))
    assert_equal(cols[0].flags, UInt16(0x4203))
    assert_equal(cols[1].name, "name")
    assert_equal(cols[1].type_code, UInt8(253))
    assert_equal(cols[2].type_code, UInt8(246))
    assert_equal(cols[2].decimals, UInt8(2))

    # Idle again: a query starts at sequence id 0 and the columns are the
    # query's.
    _query(rig, String("DO 1"))
    rig.fake.recv()
    rig.fake.send(_packet(1, _ok()))
    assert_equal(_poll(rig), MYSQL_DONE)
    assert_equal(len(rig.conn.columns()), 0)
    assert_true(rig.fake.got[4] == _packet(0, _com_query("DO 1")))
    rig.fake.close()
    print("  ok: a prepare reads the columns and closes the statement")


def test_prepare_skips_the_parameters() raises:
    var rig = _open()
    _prepare(rig, String("SELECT v FROM t WHERE a = ? AND b = ?"))
    rig.fake.recv()
    rig.fake.send(_packet(1, _prepare_ok(2, 1, 2)))
    rig.fake.send(_packet(2, _column("?", 253, 0x80, 63, 0, 0)))
    rig.fake.send(_packet(3, _column("?", 253, 0x80, 63, 0, 0)))
    rig.fake.send(_packet(4, _eof()))
    rig.fake.send(_packet(5, _column("v", 253, 0, 255, 1024, 0)))
    rig.fake.send(_packet(6, _eof()))
    rig.fake.recv()
    assert_equal(_poll(rig), MYSQL_DONE)
    _drain(rig, 4)
    assert_true(rig.fake.got[3] == _packet(0, _com_stmt_close(2)))
    var cols = rig.conn.columns()
    assert_equal(len(cols), 1)
    assert_equal(cols[0].name, "v")
    # Parameters and no result columns: the close follows the parameters' EOF.
    _prepare(rig, String("DELETE FROM t WHERE a = ?"))
    rig.fake.recv()
    rig.fake.send(_packet(1, _prepare_ok(3, 0, 1)))
    rig.fake.send(_packet(2, _column("?", 253, 0x80, 63, 0, 0)))
    rig.fake.send(_packet(3, _eof()))
    rig.fake.recv()
    assert_equal(_poll(rig), MYSQL_DONE)
    _drain(rig, 6)
    assert_equal(len(rig.conn.columns()), 0)
    assert_true(rig.fake.got[5] == _packet(0, _com_stmt_close(3)))
    rig.fake.close()
    print("  ok: a prepare skips the parameters' definitions")


def test_prepare_with_no_columns() raises:
    var rig = _open()
    _prepare(rig, String("DO 1"))
    rig.fake.recv()
    rig.fake.send(_packet(1, _prepare_ok(1, 0, 0)))
    rig.fake.recv()
    assert_equal(_poll(rig), MYSQL_DONE)
    _drain(rig, 4)
    assert_equal(len(rig.conn.columns()), 0)
    assert_true(rig.fake.got[3] == _packet(0, _com_stmt_close(1)))
    rig.fake.close()
    print("  ok: a prepare of a statement with no columns")


def test_prepare_server_error_leaves_the_connection_idle() raises:
    var rig = _open()
    _prepare(rig, String("SELECT * FROM nope"))
    rig.fake.recv()
    rig.fake.send(_packet(1, _err(1146, "42S02", "Table 'shop.nope' doesn't exist")))
    assert_equal(
        _poll_error(rig),
        "DATABASE_SERVER_ERROR: " + PLOC + " at=prepare error=1146 sqlstate=42S02",
    )
    _query(rig, String("DO 1"))
    rig.fake.recv()
    rig.fake.send(_packet(1, _ok()))
    assert_equal(_poll(rig), MYSQL_DONE)
    # An ERR in place of a parameter's or a column's definition.
    _prepare(rig, String("SELECT ?"))
    rig.fake.recv()
    rig.fake.send(_packet(1, _prepare_ok(4, 1, 1)))
    rig.fake.send(_packet(2, _err(1054, "42S22", "Unknown column")))
    assert_equal(
        _poll_error(rig),
        "DATABASE_SERVER_ERROR: " + PLOC + " at=column error=1054 sqlstate=42S22",
    )
    _prepare(rig, String("SELECT v"))
    rig.fake.recv()
    rig.fake.send(_packet(1, _prepare_ok(5, 1, 0)))
    rig.fake.send(_packet(2, _err(1054, "42S22", "Unknown column")))
    assert_equal(
        _poll_error(rig),
        "DATABASE_SERVER_ERROR: " + PLOC + " at=column error=1054 sqlstate=42S22",
    )
    _prepare(rig, String("SELECT 2"))
    rig.fake.recv()
    rig.fake.send(_packet(1, _prepare_ok(6, 0, 0)))
    rig.fake.recv()
    assert_equal(_poll(rig), MYSQL_DONE)
    rig.fake.close()
    print("  ok: a prepare's server error leaves the connection idle")


def _prepare_refusal(var answers: List[List[UInt8]], first_seq: Int = 1) raises -> String:
    """The prepare's answers are `answers` (sequence ids from `first_seq`);
    the message of what poll raised, the connection broken after."""
    var rig = _open()
    _prepare(rig, String("SELECT 1"))
    rig.fake.recv()
    for i in range(len(answers)):
        rig.fake.send(_packet(first_seq + i, answers[i].copy()))
    var out = _poll_error(rig)
    assert_equal(
        _prepare_raises(rig), "mysql_wire: start_prepare" + String(NEEDS_IDLE)
    )
    assert_equal(_poll_raises(rig), "mysql_wire: poll needs a query in flight")
    rig.fake.close()
    return out^


def _answers(*parts: List[UInt8]) -> List[List[UInt8]]:
    var out = List[List[UInt8]]()
    for p in parts:
        out.append(p.copy())
    return out^


def test_prepare_malformed_answers() raises:
    var at_prepare = "STORAGE_MALFORMED: " + PLOC + " at=prepare"
    var at_column = "STORAGE_MALFORMED: " + PLOC + " at=column"
    var ok = _prepare_ok(1, 1, 1)
    assert_equal(_prepare_refusal(_answers(_head(ok, 11))), at_prepare)
    var longer = ok.copy()
    longer.append(0)
    assert_equal(_prepare_refusal(_answers(longer)), at_prepare)
    assert_equal(_prepare_refusal(_answers(_bytes(0x03, 0x01))), at_prepare)
    assert_equal(_prepare_refusal(_answers(_eof())), at_prepare)
    assert_equal(_prepare_refusal(_answers(_bytes(0xFF, 0x7A))), at_prepare)
    var column = _column("v", 253, 0, 255, 1024, 0)
    var cut = _head(column, len(column) - 1)
    # A parameter's definition cut short, then a result column's.
    assert_equal(_prepare_refusal(_answers(ok, cut)), at_column)
    assert_equal(
        _prepare_refusal(_answers(_prepare_ok(1, 1, 0), cut)), at_column
    )
    assert_equal(
        _prepare_refusal(_answers(_prepare_ok(1, 1, 0), _text_row("x"))),
        at_column,
    )
    # An EOF of the wrong shape, or a definition where the EOF belongs.
    assert_equal(
        _prepare_refusal(_answers(ok, column, _bytes(0xFE, 0x00))), at_column
    )
    assert_equal(
        _prepare_refusal(_answers(_prepare_ok(1, 1, 0), column, column)),
        at_column,
    )
    # An ERR among the definitions cut short.
    assert_equal(
        _prepare_refusal(_answers(ok, _bytes(0xFF, 0x7A))), at_column
    )
    # A sequence id out of order, and an empty packet.
    assert_equal(
        _prepare_refusal(_answers(_prepare_ok(1, 0, 0)), first_seq=2),
        at_prepare,
    )
    assert_equal(_prepare_refusal(_answers(List[UInt8]())), at_prepare)
    print("  ok: malformed prepare answers are STORAGE_MALFORMED")


def test_transport_during_a_prepare() raises:
    var notify = _open()
    _prepare(notify, String("SELECT 1"))
    notify.fake.recv()
    notify.fake.send(_packet(1, _prepare_ok(1, 1, 0)))
    notify.fake.add(_NOTIFY)
    assert_equal(_poll_error(notify), "DATABASE_TRANSPORT: " + PLOC + " at=column")
    assert_equal(_prepare_raises(notify), "mysql_wire: start_prepare" + String(NEEDS_IDLE))
    notify.fake.close()
    var shut = _open()
    _shut_write(shut.conn.fd())
    _prepare(shut, String("SELECT 1"))
    assert_equal(_poll_error(shut), "DATABASE_TRANSPORT: " + PLOC + " at=prepare")
    shut.fake.close()
    var reset = _open()
    _prepare(reset, String("SELECT 1"))
    reset.fake.recv()
    reset.fake.add(_RESET)
    assert_equal(_poll_error(reset), "DATABASE_TRANSPORT: " + PLOC + " at=prepare")
    reset.fake.close()
    print("  ok: the transport failing during a prepare")


def test_quit_sends_com_quit_and_closes_the_connection() raises:
    var rig = _open()
    rig.conn.start_quit()
    rig.fake.recv()
    assert_equal(_poll(rig), MYSQL_DONE)
    _drain(rig, 3)
    assert_equal(len(rig.fake.got), 3)
    assert_true(rig.fake.got[2] == _packet(0, _bytes(0x01)))
    assert_equal(_poll_raises(rig), "mysql_wire: poll needs a query in flight")
    assert_equal(_query_raises(rig), "mysql_wire: start_query" + String(NEEDS_IDLE))
    assert_equal(_prepare_raises(rig), "mysql_wire: start_prepare" + String(NEEDS_IDLE))
    assert_equal(_quit_raises(rig), "mysql_wire: start_quit" + String(NEEDS_IDLE))
    assert_equal(
        _connect(rig.conn, rig.fake, "s3cret"),
        "mysql_wire: poll_connect on a connection that is open or broken",
    )
    rig.fake.close()
    print("  ok: quit sends COM_QUIT and closes the connection")


def test_quit_on_a_dead_socket_is_a_transport_failure() raises:
    var rig = _open()
    _shut_write(rig.conn.fd())
    rig.conn.start_quit()
    assert_equal(_poll_error(rig), "DATABASE_TRANSPORT: " + PLOC + " at=quit")
    rig.fake.close()
    print("  ok: a quit the socket refuses is DATABASE_TRANSPORT")


def test_calls_out_of_order() raises:
    var prepare = "mysql_wire: start_prepare" + String(NEEDS_IDLE)
    var quit = "mysql_wire: start_quit" + String(NEEDS_IDLE)
    # Before the login.
    var fresh = _Rig()
    assert_equal(_prepare_raises(fresh), prepare)
    assert_equal(_quit_raises(fresh), quit)
    assert_equal(_poll_raises(fresh), "mysql_wire: poll needs a query in flight")
    fresh.fake.close()
    # Idle: there is nothing to poll.
    var idle = _open()
    assert_equal(_poll_raises(idle), "mysql_wire: poll needs a query in flight")
    # A query in flight.
    _query(idle, String("SELECT 1"))
    assert_equal(_prepare_raises(idle), prepare)
    assert_equal(_quit_raises(idle), quit)
    idle.fake.close()
    # A prepare in flight.
    var busy = _open()
    _prepare(busy, String("SELECT 1"))
    assert_equal(_prepare_raises(busy), prepare)
    assert_equal(_quit_raises(busy), quit)
    assert_equal(_query_raises(busy), "mysql_wire: start_query" + String(NEEDS_IDLE))
    busy.fake.close()
    print("  ok: calls out of order are refused by message")


def main() raises:
    print("== mysql_wire prepare ==")
    test_prepare_reads_the_result_columns_and_closes_the_statement()
    test_prepare_skips_the_parameters()
    test_prepare_with_no_columns()
    test_prepare_server_error_leaves_the_connection_idle()
    test_prepare_malformed_answers()
    test_transport_during_a_prepare()
    test_quit_sends_com_quit_and_closes_the_connection()
    test_quit_on_a_dead_socket_is_a_transport_failure()
    test_calls_out_of_order()
    print("== PASSED ==")
