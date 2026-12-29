"""mysql_wire: COM_QUERY and its text resultset against an in-process fake
server, with no database server.

The fake is the one of test_connect.mojo (each welded test is built from its
own file): the accepted end of a loopback TCP connection on a kernel-chosen
port, running a script the test writes from the MySQL protocol pages, with
the TLS session verified against http_core's test root. Each test first logs
in (the server answers the login with OK), then queries.

What each test holds:

  1. A resultset: the COM_QUERY bytes, every field of a column definition,
     rows with a value, a NULL and an empty string (told apart), the closing
     EOF, and a second query on the same connection starting again at
     sequence id 0 and answered with OK and its affected-rows count.
  2. Length-encoded values of 250, 251 and 65536 bytes (one-byte, 0xFC and
     0xFD lengths).
  3. Payloads longer than one packet: a COM_QUERY of exactly 0xFFFFFF bytes
     goes as a full packet and an empty one, and a row of more than 2^24
     bytes (an 0xFE length) is read across two packets.
  4. A server ERR answer, to the query, in place of a column definition or
     among the rows, is DATABASE_SERVER_ERROR with its number and SQLSTATE
     and not its text, and the connection takes the next query.
  5. An OK or a closing EOF saying more results follow is
     DATABASE_QUERY_NOT_ONE_RESULT, and the connection is broken after.
  6. Malformed answers: a column count that is a NULL or has a byte after
     it, an OK cut short, an ERR cut short (which breaks the connection), an
     ERR whose SQLSTATE is not five digits and capital letters, a column
     definition cut short or with another fixed-field length, a row where
     the columns' EOF must be, an EOF of one or three bytes, a row cut short or with a byte after its last
     value, an ERR among the rows cut short, a sequence id out of order, an
     empty packet.
  7. The transport: the server's close_notify among the rows, the server
     resetting the connection instead of answering, and a socket that
     refuses the query; the connection is broken after.
  8. Sequence ids wrap from 255 to 0 in a resultset of 300 rows.
  9. A socket whose send buffer is full (one end of a Unix-domain pair, so
     it stays full) makes the connect return
     MYSQL_WANT_WRITE instead of blocking.
 10. A location writes an IPv6 host in brackets.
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
# 1-3. Resultsets
# -----------------------------------------------------------------------------
def test_resultset_columns_rows_and_a_second_query() raises:
    var rig = _open()
    var sql = String("SELECT id, name, price FROM items")
    _query(rig, sql)
    rig.fake.recv()
    rig.fake.send(_packet(1, _bytes(0x03)))
    rig.fake.send(_packet(2, _column("id", 3, 0x4203, 63, 11, 0)))
    rig.fake.send(_packet(3, _column("name", 253, 0, 255, 400, 0)))
    rig.fake.send(_packet(4, _column("price", 246, 0x1001, 63, 10, 2)))
    rig.fake.send(_packet(5, _eof()))
    rig.fake.send(_packet(6, _text_row("1", "widget", "9.50")))
    var nulls = _text_row("2")
    nulls.append(0xFB)
    _lstr(nulls, "")
    rig.fake.send(_packet(7, nulls))
    rig.fake.send(_packet(8, _eof()))
    assert_equal(_poll(rig), MYSQL_COLUMNS)
    assert_true(rig.fake.got[2] == _packet(0, _com_query(sql)))
    var cols = rig.conn.columns()
    assert_equal(len(cols), 3)
    assert_equal(cols[0].schema, "shop")
    assert_equal(cols[0].table, "i")
    assert_equal(cols[0].org_table, "items")
    assert_equal(cols[0].name, "id")
    assert_equal(cols[0].org_name, "c_id")
    assert_equal(cols[0].charset, UInt16(63))
    assert_equal(cols[0].length, UInt32(11))
    assert_equal(cols[0].type_code, UInt8(3))
    assert_equal(cols[0].flags, UInt16(0x4203))
    assert_equal(cols[0].decimals, UInt8(0))
    assert_equal(cols[1].name, "name")
    assert_equal(cols[1].type_code, UInt8(253))
    assert_equal(cols[2].type_code, UInt8(246))
    assert_equal(cols[2].decimals, UInt8(2))
    assert_equal(_poll(rig), MYSQL_ROW)
    var first = rig.conn.take_row()
    assert_equal(first.column_count(), 3)
    assert_equal(first.text(0), "1")
    assert_equal(first.text(1), "widget")
    assert_equal(first.text(2), "9.50")
    assert_false(first.is_null(2))
    assert_equal(_poll(rig), MYSQL_ROW)
    var second = rig.conn.take_row()
    assert_false(second.is_null(0))
    assert_true(second.is_null(1))
    assert_equal(len(second.value(1)), 0)
    assert_false(second.is_null(2))
    assert_equal(second.text(2), "")
    assert_equal(rig.conn.take_row().column_count(), 0)
    assert_equal(_poll(rig), MYSQL_DONE)
    assert_equal(rig.conn.affected_rows(), UInt64(0))

    # The next query starts at sequence id 0; an OK answers it.
    var update = String("UPDATE items SET price = 1")
    _query(rig, update)
    rig.fake.recv()
    rig.fake.send(_packet(1, _bytes(0x00, 0x02, 0x00, 0x02, 0x00, 0x00, 0x00)))
    assert_equal(_poll(rig), MYSQL_DONE)
    assert_equal(rig.conn.affected_rows(), UInt64(2))
    assert_true(rig.fake.got[3] == _packet(0, _com_query(update)))
    rig.fake.close()
    print("  ok: a resultset, then a second query")


def _filled(n: Int, first: Int) -> String:
    var b = List[UInt8](capacity=n)
    for i in range(n):
        b.append(UInt8(0x61 + (first + i) % 26))
    return String(unsafe_from_utf8=Span(b))


def test_length_encoded_values() raises:
    var rig = _open()
    _query(rig, String("SELECT v FROM t"))
    rig.fake.recv()
    rig.fake.send(_packet(1, _bytes(0x03)))
    for i in range(3):
        rig.fake.send(_packet(2 + i, _column("v", 252, 0, 63, 65535, 0)))
    rig.fake.send(_packet(5, _eof()))
    var a = _filled(250, 0)
    var b = _filled(251, 1)
    var c = _filled(65536, 2)
    var row = _text_row(a, b, c)
    # Lengths as the protocol writes them: 0xFA, 0xFC 0xFB 0x00, 0xFD 0 0 1.
    assert_equal(Int(row[0]), 250)
    assert_equal(Int(row[251]), 0xFC)
    assert_equal(Int(row[254 + 251]), 0xFD)
    rig.fake.send(_packet(6, row))
    rig.fake.send(_packet(7, _eof()))
    assert_equal(_poll(rig), MYSQL_COLUMNS)
    assert_equal(_poll(rig), MYSQL_ROW)
    var got = rig.conn.take_row()
    assert_equal(got.text(0), a)
    assert_equal(got.text(1), b)
    assert_equal(got.text(2), c)
    assert_equal(_poll(rig), MYSQL_DONE)
    rig.fake.close()
    print("  ok: one-byte, 0xFC and 0xFD lengths")


def test_payloads_longer_than_one_packet() raises:
    var rig = _open()
    # COM_QUERY's payload is the 0x03 byte and the text: 0xFFFFFF bytes.
    var sql = String("SELECT '") + _filled(0xFFFFFF - 15, 0) + "' AS v"
    _query(rig, sql)
    rig.fake.recv(2)
    rig.fake.send(_packet(2, _bytes(0x01)))
    rig.fake.send(_packet(3, _column("v", 251, 0, 63, 0x7FFFFFFF, 0)))
    rig.fake.send(_packet(4, _eof()))
    var big = _filled(0xFFFFFF + 16, 3)
    var row = _text_row(big)
    assert_equal(Int(row[0]), 0xFE)
    rig.fake.send(_packet(5, _head(row, 0xFFFFFF)))
    var rest = List[UInt8]()
    rest.extend(Span(row)[0xFFFFFF:])
    rig.fake.send(_packet(6, rest))
    rig.fake.send(_packet(7, _eof()))
    assert_equal(_poll(rig), MYSQL_COLUMNS)
    var whole = _com_query(sql)
    assert_equal(len(whole), 0xFFFFFF)
    assert_true(rig.fake.got[2] == _packet(0, whole))
    assert_true(rig.fake.got[3] == _packet(1, List[UInt8]()))
    assert_equal(_poll(rig), MYSQL_ROW)
    var got = rig.conn.take_row()
    assert_equal(len(got.value(0)), 0xFFFFFF + 16)
    assert_equal(got.text(0), big)
    assert_equal(_poll(rig), MYSQL_DONE)
    rig.fake.close()
    print("  ok: payloads longer than one packet")


# -----------------------------------------------------------------------------
# 4-5. The server's errors, and more than one result
# -----------------------------------------------------------------------------
comptime QLOC = "query mysql://localhost:3306/shop"


def test_server_error_leaves_the_connection_idle() raises:
    var rig = _open()
    _query(rig, String("SELECT * FROM nope"))
    rig.fake.recv()
    rig.fake.send(_packet(1, _err(1146, "42S02", "Table 'shop.nope' doesn't exist")))
    assert_equal(
        _poll_error(rig),
        "DATABASE_SERVER_ERROR: " + QLOC + " at=query error=1146 sqlstate=42S02",
    )
    # Among the rows: the query was interrupted.
    _query(rig, String("SELECT v FROM t"))
    _one_column_head(rig.fake)
    rig.fake.send(_packet(4, _text_row("x")))
    rig.fake.send(_packet(5, _err(1317, "70100", "Query execution was interrupted")))
    assert_equal(_poll(rig), MYSQL_COLUMNS)
    assert_equal(_poll(rig), MYSQL_ROW)
    assert_equal(
        _poll_error(rig),
        "DATABASE_SERVER_ERROR: " + QLOC + " at=row error=1317 sqlstate=70100",
    )
    # In place of a column definition.
    _query(rig, String("SELECT nope FROM t"))
    rig.fake.recv()
    rig.fake.send(_packet(1, _bytes(0x01)))
    rig.fake.send(_packet(2, _err(1054, "42S22", "Unknown column 'nope'")))
    assert_equal(
        _poll_error(rig),
        "DATABASE_SERVER_ERROR: " + QLOC + " at=column error=1054 sqlstate=42S22",
    )
    # The connection takes the next query.
    _query(rig, String("DO 1"))
    rig.fake.recv()
    rig.fake.send(_packet(1, _ok()))
    assert_equal(_poll(rig), MYSQL_DONE)
    rig.fake.close()
    print("  ok: a server error leaves the connection idle")


def _start_raises(mut rig: _Rig) -> String:
    try:
        rig.conn.start_query(String("DO 1"))
    except e:
        return String(e)
    return String("")


comptime BROKEN = "mysql_wire: start_query needs a connected connection with no query in flight"


def test_more_than_one_result_is_refused() raises:
    var broken = String(BROKEN)
    var ok = _open()
    _query(ok, String("CALL p()"))
    ok.fake.recv()
    ok.fake.send(_packet(1, _bytes(0x00, 0x00, 0x00, 0x0A, 0x00, 0x00, 0x00)))
    assert_equal(_poll_error(ok), "DATABASE_QUERY_NOT_ONE_RESULT: " + QLOC + " at=query")
    assert_equal(_start_raises(ok), broken)
    ok.fake.close()
    var rows = _open()
    _query(rows, String("CALL q()"))
    _one_column_head(rows.fake)
    rows.fake.send(_packet(4, _eof(0x000A)))
    assert_equal(_poll(rows), MYSQL_COLUMNS)
    assert_equal(_poll_error(rows), "DATABASE_QUERY_NOT_ONE_RESULT: " + QLOC + " at=row")
    assert_equal(_start_raises(rows), broken)
    rows.fake.close()
    print("  ok: more than one result is refused")


# -----------------------------------------------------------------------------
# 6. Malformed answers
# -----------------------------------------------------------------------------
def _head_refusal(var answer: List[UInt8]) raises -> String:
    """The query's first answer is `answer` (sequence id 1)."""
    var rig = _open()
    _query(rig, String("SELECT v FROM t"))
    rig.fake.recv()
    rig.fake.send(_packet(1, answer))
    var out = _poll_error(rig)
    rig.fake.close()
    return out^


def _after_columns(var packet: List[UInt8], seq: Int = 4) raises -> String:
    """One column and its EOF, then `packet` with sequence id `seq`."""
    var rig = _open()
    _query(rig, String("SELECT v FROM t"))
    _one_column_head(rig.fake)
    rig.fake.send(_packet(seq, packet))
    assert_equal(_poll(rig), MYSQL_COLUMNS)
    var out = _poll_error(rig)
    rig.fake.close()
    return out^


def test_malformed_answers() raises:
    var at_query = "STORAGE_MALFORMED: " + QLOC + " at=query"
    assert_equal(_head_refusal(_bytes(0xFB)), at_query)
    assert_equal(_head_refusal(_bytes(0x01, 0x00)), at_query)
    assert_equal(_head_refusal(_bytes(0x00)), at_query)
    assert_equal(_head_refusal(_bytes(0xFF)), at_query)
    assert_equal(_head_refusal(_err(1146, "42s02", "lower case")), at_query)
    assert_equal(_head_refusal(_err(1146, "42S0\n", "a newline")), at_query)
    # An ERR cut short is not the server's answer: the connection is broken.
    var cut = _open()
    _query(cut, String("SELECT v FROM t"))
    cut.fake.recv()
    cut.fake.send(_packet(1, _bytes(0xFF, 0x7A)))
    assert_equal(_poll_error(cut), at_query)
    assert_equal(_start_raises(cut), String(BROKEN))
    cut.fake.close()

    var at_column = "STORAGE_MALFORMED: " + QLOC + " at=column"
    var column = _column("v", 253, 0, 255, 1024, 0)
    var columns = List[List[UInt8]]()
    columns.append(_head(column, len(column) - 1))
    var other_fixed = column.copy()
    other_fixed[len(column) - 13] = 0x0B
    columns.append(other_fixed^)
    columns.append(_text_row("x"))
    columns.append(_bytes(0xFE))
    for i in range(len(columns)):
        var rig = _open()
        _query(rig, String("SELECT v FROM t"))
        rig.fake.recv()
        rig.fake.send(_packet(1, _bytes(0x01)))
        if i < 2:
            rig.fake.send(_packet(2, columns[i].copy()))
        else:
            rig.fake.send(_packet(2, column.copy()))
            rig.fake.send(_packet(3, columns[i].copy()))
        assert_equal(_poll_error(rig), at_column)
        rig.fake.close()

    var at_row = "STORAGE_MALFORMED: " + QLOC + " at=row"
    assert_equal(_after_columns(_bytes(0x05, 0x61)), at_row)
    var extra = _text_row("x")
    extra.append(0x00)
    assert_equal(_after_columns(extra^), at_row)
    assert_equal(_after_columns(_bytes(0xFF)), at_row)
    assert_equal(_after_columns(_bytes(0xFE, 0x00, 0x00)), at_row)
    assert_equal(_after_columns(_text_row("x"), seq=5), at_row)
    assert_equal(_after_columns(List[UInt8]()), at_row)
    print("  ok: malformed answers are STORAGE_MALFORMED")


# -----------------------------------------------------------------------------
# 7-8. The transport, and a full socket
# -----------------------------------------------------------------------------
def test_transport_during_a_query() raises:
    var notify = _open()
    _query(notify, String("SELECT v FROM t"))
    _one_column_head(notify.fake)
    notify.fake.send(_packet(4, _text_row("x")))
    notify.fake.add(_NOTIFY)
    assert_equal(_poll(notify), MYSQL_COLUMNS)
    assert_equal(_poll(notify), MYSQL_ROW)
    assert_equal(_poll_error(notify), "DATABASE_TRANSPORT: " + QLOC + " at=row")
    notify.fake.close()
    var shut = _open()
    _shut_write(shut.conn.fd())
    _query(shut, String("SELECT v FROM t"))
    assert_equal(_poll_error(shut), "DATABASE_TRANSPORT: " + QLOC + " at=query")
    shut.fake.close()
    var reset = _open()
    _query(reset, String("SELECT v FROM t"))
    reset.fake.recv()
    reset.fake.add(_RESET)
    assert_equal(_poll_error(reset), "DATABASE_TRANSPORT: " + QLOC + " at=query")
    assert_equal(_start_raises(reset), String(BROKEN))
    reset.fake.close()
    print("  ok: the transport failing during a query")


def test_sequence_ids_wrap_past_255() raises:
    var rig = _open()
    _query(rig, String("SELECT v FROM t"))
    _one_column_head(rig.fake)
    for i in range(300):
        rig.fake.send(_packet(4 + i, _text_row(String(i))))
    rig.fake.send(_packet(4 + 300, _eof()))
    assert_equal(_poll(rig), MYSQL_COLUMNS)
    for i in range(300):
        assert_equal(_poll(rig), MYSQL_ROW)
        assert_equal(rig.conn.take_row().text(0), String(i))
    assert_equal(_poll(rig), MYSQL_DONE)
    rig.fake.close()
    print("  ok: sequence ids wrap from 255 to 0")


def _unix_pair() raises -> Array[Int32, 2]:
    """A connected Unix-domain stream pair, both ends non-blocking as every
    socket the connection is given in use is. A write on one end is in the
    other's queue when it returns, so a socket found full stays full while
    its peer reads nothing (over loopback TCP, bytes still on their way could
    free room later).

    Non-blocking ends, not only the send's MSG_DONTWAIT: on macOS a send
    with that flag on a blocking Unix-domain socket that is full does not
    return, so filling a blocking pair never ends there."""
    var pair = Array[Int32, 2](fill=Int32(-1))
    # SAFETY: `pair` is a local of two int32 that outlives the call; the
    # kernel writes the two fds into it and keeps no pointer.
    var rc = external_call["socketpair", Int32](
        Int32(1), Int32(1), Int32(0), pair.unsafe_ptr()
    )
    assert_equal(rc, Int32(0), "socketpair failed")
    for i in range(2):
        # FFI-BOUNDARY: `komira_fcntl_set_nonblock` is the C shim of libc
        # (native/komira_libc_posix.c), which async_rt links; it takes a
        # descriptor and returns 0 or -1. No pointer crosses.
        assert_equal(
            external_call["komira_fcntl_set_nonblock", Int32](pair[i]),
            Int32(0),
            "fcntl O_NONBLOCK failed",
        )
    return pair^


def test_a_full_socket_waits_for_write() raises:
    var pair = _unix_pair()
    var conn = MysqlConnection(
        TcpStream(pair[1]),
        MysqlLocation(String("localhost"), UInt16(3306), String("shop")),
        String("app"),
        String(CRED),
    )
    var greeting = _greeting()
    assert_equal(try_send(pair[0], Span(greeting)), Int64(len(greeting)))
    # Fill the client's end: large writes, then single bytes, until a write
    # of any size would block. The server's end reads nothing.
    var junk = List[UInt8](length=65536, fill=UInt8(0))
    var rounds = 0
    while try_send(pair[1], Span(junk)) > Int64(0):
        rounds += 1
        assert_true(rounds < 4096, "the socket did not fill")
    while try_send(pair[1], Span(junk)[0:1]) > Int64(0):
        rounds += 1
        assert_true(rounds < 1 << 20, "the socket did not fill")
    assert_equal(conn.poll_connect(String("s3cret").as_bytes()), MYSQL_WANT_WRITE)
    close_fd(pair[0])
    print("  ok: a full socket waits for write")


def test_location_writes_ipv6_in_brackets() raises:
    assert_equal(
        String(MysqlLocation(String("::1"), UInt16(3307), String("crm"))),
        "mysql://[::1]:3307/crm",
    )
    assert_equal(
        String(MysqlLocation(String("db.example.com"), UInt16(3306), String("crm"))),
        "mysql://db.example.com:3306/crm",
    )
    print("  ok: a location writes an IPv6 host in brackets")


def main() raises:
    print("== mysql_wire query ==")
    test_resultset_columns_rows_and_a_second_query()
    test_length_encoded_values()
    test_payloads_longer_than_one_packet()
    test_server_error_leaves_the_connection_idle()
    test_more_than_one_result_is_refused()
    test_malformed_answers()
    test_transport_during_a_query()
    test_sequence_ids_wrap_past_255()
    test_a_full_socket_waits_for_write()
    test_location_writes_ipv6_in_brackets()
    print("== PASSED ==")
