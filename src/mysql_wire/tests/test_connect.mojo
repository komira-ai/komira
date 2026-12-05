"""mysql_wire: the connect (greeting, TLS upgrade, caching_sha2_password)
against an in-process fake server, with no database server.

The fake is the accepted end of a loopback TCP connection on a kernel-chosen
port (port 0). It runs a script of steps the test writes from the MySQL
protocol documentation: send these bytes, read one packet, run the TLS
handshake (as a server holding http_core's throwaway leaf certificate for
`localhost`), close, reset. Client and fake take turns on this one thread.
Every packet the client sends is recorded whole (header and payload) and
compared byte for byte; every refusal is compared by its full message.

What each test holds:

  1. The fast path: the SSLRequest and the HandshakeResponse41 are the
     bytes the protocol pages give (capabilities, max packet size, charset,
     user, the scramble of the greeting's nonce, database, plugin name), the
     response travels inside a TLS session verified against the test root
     for `localhost`, and 0x01 0x03 then OK is MYSQL_CONNECTED. The scramble
     is a known answer computed outside the build.
  2. The full path: after 0x01 0x04 the client sends the password and a NUL
     as sequence id 4 inside TLS, with no database named (no
     CLIENT_CONNECT_WITH_DB, no database field).
  3. An auth switch to caching_sha2_password is answered with the scramble of
     the new nonce; an empty password sends an empty auth response and an OK
     straight away connects.
  4. A wrong password (ERR 1045) is DATABASE_AUTH_FAILED with the error
     number, SQLSTATE and credential name, and no server text, user or
     password in the message.
  5. A switch to mysql_native_password, mysql_clear_password or sha256_password
     is DATABASE_AUTH_METHOD_UNSUPPORTED naming the method, and the client
     answers nothing.
  6. A server without CLIENT_SSL is DATABASE_TLS_REQUIRED and receives
     nothing: no login is ever sent in plaintext.
  7. The greeting's refusals: protocol 9, each missing capability, an ERR
     greeting, a short greeting, bytes after the greeting, a sequence id out
     of order, an empty packet.
  8. TLS that does not verify: a host the certificate does not name, the
     system roots (which do not hold the test root), roots that are not PEM.
  9. The transport: the server closing or resetting before the greeting,
     closing or resetting instead of the TLS handshake, the client's socket
     refusing the SSLRequest, and the server ending the TLS session (with and
     without close_notify) instead of answering the login.
 10. A NUL in the user name, the password or the database is refused before
     a byte is read.
 11. Malformed authentication answers: a second switch, a switch with a short
     nonce, no NUL after the method or a method name that is empty, longer
     than 64 bytes or not letters, digits and `_` (64 bytes is a name), 0x01
     with another status or length, an unknown first byte, an ERR cut short or with a SQLSTATE that is not
     digits and capital letters.
 12. Calls out of order: poll_connect once open or broken, start_query and
     poll before the connect.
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
    DATABASE_AUTH_FAILED,
    MYSQL_CONNECTED,
    MYSQL_WANT_READ,
    MysqlConnection,
    MysqlLocation,
)

comptime BRT = BlockingRuntime[NoopSink]

comptime _SEND: UInt8 = 0
comptime _RECV: UInt8 = 1
comptime _TLS: UInt8 = 2
comptime _CLOSE: UInt8 = 3
comptime _NOTIFY: UInt8 = 4
comptime _RESET: UInt8 = 5

comptime CRED = "uri.0123456789abcdef"
comptime LOC = "mysql://localhost:3306/shop"

# Server capabilities: every flag of a MySQL 8 server.
comptime ALL_CAPS: UInt32 = 0xDFFFFFFF
comptime CLIENT_PROTOCOL_41: UInt32 = 0x200
comptime CLIENT_SSL: UInt32 = 0x800
comptime CLIENT_SECURE_CONNECTION: UInt32 = 0x8000
comptime CLIENT_PLUGIN_AUTH: UInt32 = 0x80000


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
    out.append(UInt8(seq))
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


def _fixed_32(caps: UInt32) -> List[UInt8]:
    """capabilities, max_packet_size 0x40000000, utf8mb4_0900_ai_ci (255) and
    23 zero bytes: the SSLRequest, and the head of HandshakeResponse41."""
    var p = List[UInt8]()
    _le(p, UInt64(caps), 4)
    _le(p, 0x40000000, 4)
    p.append(255)
    for _ in range(23):
        p.append(0)
    return p^


# CLIENT_LONG_PASSWORD | LONG_FLAG | CONNECT_WITH_DB | PROTOCOL_41 | SSL |
# TRANSACTIONS | SECURE_CONNECTION | PLUGIN_AUTH; without CONNECT_WITH_DB.
comptime WANT_CAPS: UInt32 = 0x0008AA0D
comptime WANT_CAPS_NO_DB: UInt32 = 0x0008AA05


def _scramble_nonce_1() -> List[UInt8]:
    """caching_sha2_password's answer for "s3cret" and the nonce 0x01..0x14,
    computed outside the build: XOR(SHA256(p), SHA256(SHA256(SHA256(p)) ||
    nonce))."""
    var b: List[UInt8] = [
        0x3F, 0x3A, 0x9A, 0x77, 0x86, 0xFD, 0x9B, 0xE9, 0xA0, 0x06, 0xEE,
        0xD6, 0x86, 0xB4, 0xE6, 0xB7, 0x64, 0x84, 0xFD, 0xC0, 0x6D, 0xC1,
        0x56, 0x85, 0xDF, 0x5F, 0x87, 0x93, 0x57, 0x4B, 0x84, 0xFC,
    ]
    return b^


def _scramble_nonce_21() -> List[UInt8]:
    """The same for the nonce 0x21..0x34."""
    var b: List[UInt8] = [
        0x07, 0x5C, 0xE5, 0x80, 0x1A, 0x53, 0x6A, 0x71, 0x74, 0xFF, 0x4F,
        0xDF, 0x2C, 0xA6, 0xD9, 0x68, 0x9A, 0x00, 0x14, 0xCE, 0xFF, 0xCC,
        0xFA, 0xB7, 0x30, 0x6F, 0xD6, 0x7C, 0xB9, 0x1F, 0x61, 0xD1,
    ]
    return b^


def _login(caps: UInt32, user: String, auth: List[UInt8], database: String) -> List[UInt8]:
    var p = _fixed_32(caps)
    _z(p, user)
    p.append(UInt8(len(auth)))
    p.extend(Span(auth))
    if database.byte_length() > 0:
        _z(p, database)
    _z(p, "caching_sha2_password")
    return p^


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


def _switch(plugin: String, data: List[UInt8]) -> List[UInt8]:
    var p = List[UInt8]()
    p.append(0xFE)
    _z(p, plugin)
    p.extend(Span(data))
    return p^


def _upto_tls(mut fake: _Fake):
    """The greeting, the SSLRequest read, the TLS handshake."""
    fake.send(_greeting())
    fake.recv()
    fake.add(_TLS)


def _ssl_request(caps: UInt32 = WANT_CAPS) -> List[UInt8]:
    return _packet(1, _fixed_32(caps))


# -----------------------------------------------------------------------------
# 1-3. Logging in
# -----------------------------------------------------------------------------
def test_fast_path_connects_inside_verified_tls() raises:
    var rig = _Rig()
    _upto_tls(rig.fake)
    rig.fake.recv()
    rig.fake.send(_packet(3, _bytes(0x01, 0x03)))
    rig.fake.send(_packet(4, _ok()))
    assert_equal(_connect(rig.conn, rig.fake, "s3cret"), "")
    assert_equal(len(rig.fake.got), 2)
    assert_true(rig.fake.got[0] == _ssl_request())
    assert_true(
        rig.fake.got[1] == _packet(2, _login(WANT_CAPS, "app", _scramble_nonce_1(), "shop"))
    )
    rig.fake.close()
    print("  ok: the fast path connects inside verified TLS")


def test_full_path_sends_the_password_inside_tls() raises:
    var rig = _Rig(database="")
    _upto_tls(rig.fake)
    rig.fake.recv()
    rig.fake.send(_packet(3, _bytes(0x01, 0x04)))
    rig.fake.recv()
    rig.fake.send(_packet(5, _ok()))
    assert_equal(_connect(rig.conn, rig.fake, "s3cret"), "")
    assert_equal(len(rig.fake.got), 3)
    assert_true(rig.fake.got[0] == _ssl_request(WANT_CAPS_NO_DB))
    assert_true(
        rig.fake.got[1] == _packet(2, _login(WANT_CAPS_NO_DB, "app", _scramble_nonce_1(), ""))
    )
    var secret = List[UInt8]()
    _z(secret, "s3cret")
    assert_true(rig.fake.got[2] == _packet(4, secret))
    rig.fake.close()
    print("  ok: the full path sends the password inside TLS")


def test_switch_to_caching_sha2_answers_the_new_nonce() raises:
    var rig = _Rig()
    _upto_tls(rig.fake)
    rig.fake.recv()
    var data = _nonce(0x21)
    data.append(0)
    rig.fake.send(_packet(3, _switch("caching_sha2_password", data)))
    rig.fake.recv()
    rig.fake.send(_packet(5, _bytes(0x01, 0x03)))
    rig.fake.send(_packet(6, _ok()))
    assert_equal(_connect(rig.conn, rig.fake, "s3cret"), "")
    assert_equal(len(rig.fake.got), 3)
    assert_true(rig.fake.got[2] == _packet(4, _scramble_nonce_21()))
    rig.fake.close()

    # An empty password: an empty auth response, and an OK at once.
    var empty = _Rig()
    _upto_tls(empty.fake)
    empty.fake.recv()
    empty.fake.send(_packet(3, _ok()))
    assert_equal(_connect(empty.conn, empty.fake, ""), "")
    assert_true(
        empty.fake.got[1] == _packet(2, _login(WANT_CAPS, "app", List[UInt8](), "shop"))
    )
    empty.fake.close()
    print("  ok: a switch to caching_sha2_password answers the new nonce")


# -----------------------------------------------------------------------------
# 4-6. Refused logins
# -----------------------------------------------------------------------------
def test_wrong_password_is_auth_failed() raises:
    var rig = _Rig()
    _upto_tls(rig.fake)
    rig.fake.recv()
    rig.fake.send(
        _packet(3, _err(1045, "28000", "Access denied for user 'app'@'192.0.2.9' (using password: YES)"))
    )
    var r: UInt8 = 0
    var code = String("")
    var number = UInt16(0)
    var sqlstate = String("")
    var message = String("")
    for _ in range(100000):
        try:
            r = rig.conn.poll_connect(String("wrong").as_bytes())
        except e:
            code = e.code.copy()
            number = e.server_error.value()
            sqlstate = e.sqlstate.copy()
            message = String(e)
            break
        _turn(rig.fake, rig.conn.fd(), r)
    assert_equal(code, String(DATABASE_AUTH_FAILED))
    assert_equal(number, UInt16(1045))
    assert_equal(sqlstate, "28000")
    assert_equal(
        message,
        "DATABASE_AUTH_FAILED: connect " + LOC + " at=auth error=1045 sqlstate=28000 credential=" + CRED,
    )
    rig.fake.close()
    print("  ok: a wrong password is DATABASE_AUTH_FAILED")


def test_other_methods_are_refused_by_name() raises:
    var methods: List[String] = ["mysql_native_password", "mysql_clear_password", "sha256_password"]
    for m in methods:
        var rig = _Rig()
        _upto_tls(rig.fake)
        rig.fake.recv()
        var data = _nonce(0x21)
        data.append(0)
        rig.fake.send(_packet(3, _switch(m, data)))
        assert_equal(
            _connect(rig.conn, rig.fake, "s3cret"),
            "DATABASE_AUTH_METHOD_UNSUPPORTED: connect " + LOC + " at=auth method=" + m + " credential=" + CRED,
        )
        # The SSLRequest and the login, and no answer to the switch.
        assert_equal(len(rig.fake.got), 2)
        rig.fake.close()
    print("  ok: other authentication methods are refused by name")


def test_server_without_tls_is_refused_before_any_login() raises:
    var rig = _Rig()
    rig.fake.send(_greeting(ALL_CAPS & ~CLIENT_SSL))
    assert_equal(
        _connect(rig.conn, rig.fake, "s3cret"),
        "DATABASE_TLS_REQUIRED: connect " + LOC + " at=greeting tls=verify-full",
    )
    # Nothing reached the server: no plaintext login.
    var buf = List[UInt8](length=64, fill=UInt8(0))
    var n = try_recv(rig.fake.fd, Span(buf))
    assert_true(n < Int64(0), "the client sent bytes to a server without TLS")
    rig.fake.close()
    print("  ok: a server without TLS is refused before any login")


# -----------------------------------------------------------------------------
# 7. The greeting's refusals
# -----------------------------------------------------------------------------
def _greeting_refusal(var greeting: List[UInt8]) raises -> String:
    var rig = _Rig()
    rig.fake.send(greeting^)
    var out = _connect(rig.conn, rig.fake, "s3cret")
    rig.fake.close()
    return out^


def test_greeting_refusals() raises:
    var head = "DATABASE_PROTOCOL_UNSUPPORTED: connect " + LOC + " at=greeting "
    assert_equal(
        _greeting_refusal(_packet(0, _greeting_payload(ALL_CAPS, protocol=9))),
        head + "protocol=9",
    )
    assert_equal(
        _greeting_refusal(_greeting(ALL_CAPS & ~CLIENT_PROTOCOL_41)),
        head + "capability=CLIENT_PROTOCOL_41",
    )
    assert_equal(
        _greeting_refusal(_greeting(ALL_CAPS & ~CLIENT_SECURE_CONNECTION)),
        head + "capability=CLIENT_SECURE_CONNECTION",
    )
    assert_equal(
        _greeting_refusal(_greeting(ALL_CAPS & ~CLIENT_PLUGIN_AUTH)),
        head + "capability=CLIENT_PLUGIN_AUTH",
    )
    # An ERR greeting (Too many connections): before 4.1 is agreed it has no
    # SQLSTATE.
    var too_many = List[UInt8]()
    too_many.append(0xFF)
    _le(too_many, 1040, 2)
    _ascii(too_many, "Too many connections")
    assert_equal(
        _greeting_refusal(_packet(0, too_many)),
        "DATABASE_SERVER_ERROR: connect " + LOC + " at=greeting error=1040",
    )
    var malformed = "STORAGE_MALFORMED: connect " + LOC + " at=greeting"
    # Cut after the capability flags' lower half.
    assert_equal(_greeting_refusal(_packet(0, _head(_greeting_payload(ALL_CAPS), 20))), malformed)
    # A byte after the greeting, before TLS.
    var extra = _greeting()
    var stray = _packet(1, _bytes(0x00))
    extra.extend(Span(stray))
    assert_equal(_greeting_refusal(extra^), malformed)
    # Sequence id 1 where 0 must be.
    assert_equal(_greeting_refusal(_packet(1, _greeting_payload(ALL_CAPS))), malformed)
    # An empty packet.
    assert_equal(_greeting_refusal(_packet(0, List[UInt8]())), malformed)
    print("  ok: the greeting's refusals")


# -----------------------------------------------------------------------------
# 8. TLS that does not verify
# -----------------------------------------------------------------------------
def test_tls_that_does_not_verify() raises:
    var cases = List[String]()
    # A host the leaf certificate does not name (it names localhost and
    # 127.0.0.1), with the test root trusted.
    var other = _Rig(host="db.example.com")
    _upto_tls(other.fake)
    cases.append(_connect(other.conn, other.fake, "s3cret"))
    other.fake.close()
    # The system's roots, which do not hold the test root.
    var system = _Rig(use_test_root=False)
    _upto_tls(system.fake)
    cases.append(_connect(system.conn, system.fake, "s3cret"))
    system.fake.close()
    # Roots that are not PEM: the session is never set up.
    var bad = _Rig(trust=String("not a certificate"))
    _upto_tls(bad.fake)
    cases.append(_connect(bad.conn, bad.fake, "s3cret"))
    bad.fake.close()
    assert_equal(
        cases[0],
        "DATABASE_TLS_VERIFY_FAILED: connect mysql://db.example.com:3306/shop at=tls tls=verify-full",
    )
    var want = "DATABASE_TLS_VERIFY_FAILED: connect " + LOC + " at=tls tls=verify-full"
    assert_equal(cases[1], want)
    assert_equal(cases[2], want)
    print("  ok: TLS that does not verify is refused")


# -----------------------------------------------------------------------------
# 9. The transport
# -----------------------------------------------------------------------------
def test_transport_failures() raises:
    var head = "DATABASE_TRANSPORT: connect " + LOC
    # Closed, then reset, before the greeting.
    var closed = _Rig()
    closed.fake.add(_CLOSE)
    assert_equal(_connect(closed.conn, closed.fake, "s3cret"), head + " at=greeting")
    var reset = _Rig()
    reset.fake.add(_RESET)
    assert_equal(_connect(reset.conn, reset.fake, "s3cret"), head + " at=greeting")
    # Closed, then reset, instead of the TLS handshake.
    var no_tls = _Rig()
    no_tls.fake.send(_greeting())
    no_tls.fake.recv()
    no_tls.fake.add(_CLOSE)
    assert_equal(_connect(no_tls.conn, no_tls.fake, "s3cret"), head + " at=tls")
    var reset_tls = _Rig()
    reset_tls.fake.send(_greeting())
    reset_tls.fake.recv()
    reset_tls.fake.add(_RESET)
    assert_equal(_connect(reset_tls.conn, reset_tls.fake, "s3cret"), head + " at=tls")
    # The client's socket refuses the SSLRequest.
    var shut = _Rig()
    shut.fake.send(_greeting())
    _ = shut.fake.step()
    _shut_write(shut.conn.fd())
    assert_equal(_connect(shut.conn, shut.fake, "s3cret"), head + " at=ssl_request")
    shut.fake.close()
    # The server ends the TLS session instead of answering the login: with
    # close_notify, and by closing the socket.
    var notify = _Rig()
    _upto_tls(notify.fake)
    notify.fake.recv()
    notify.fake.add(_NOTIFY)
    assert_equal(
        _connect(notify.conn, notify.fake, "s3cret"),
        head + " at=auth credential=" + CRED,
    )
    notify.fake.close()
    var gone = _Rig()
    _upto_tls(gone.fake)
    gone.fake.recv()
    gone.fake.add(_CLOSE)
    assert_equal(
        _connect(gone.conn, gone.fake, "s3cret"),
        head + " at=auth credential=" + CRED,
    )
    print("  ok: transport failures are DATABASE_TRANSPORT")


# -----------------------------------------------------------------------------
# 10. NUL bytes
# -----------------------------------------------------------------------------
def test_nul_in_a_name_is_refused_before_reading() raises:
    var user = _Rig(user=String("ap") + chr(0) + "p")
    assert_equal(
        _connect(user.conn, user.fake, "s3cret"),
        "CREDENTIALS_INVALID: connect " + LOC + " credential=" + CRED,
    )
    var password = _Rig()
    assert_equal(
        _connect(password.conn, password.fake, String("s3") + chr(0) + "cret"),
        "CREDENTIALS_INVALID: connect " + LOC + " credential=" + CRED,
    )
    var database = _Rig(database=String("sh") + chr(0) + "op")
    assert_equal(
        _connect(database.conn, database.fake, "s3cret"),
        "DATABASE_LOCATION_REFUSED: connect mysql://localhost:3306/sh" + chr(0) + "op",
    )
    print("  ok: a NUL in the user, password or database is refused")


# -----------------------------------------------------------------------------
# 11. Malformed authentication answers
# -----------------------------------------------------------------------------
def _auth_refusal(var first: List[UInt8], var second: List[UInt8] = List[UInt8]()) raises -> String:
    """Log in; the server answers `first` (sequence id 3), and `second`
    (sequence id 5) after reading one more packet when `second` is given."""
    var rig = _Rig()
    _upto_tls(rig.fake)
    rig.fake.recv()
    rig.fake.send(_packet(3, first))
    if len(second) > 0:
        rig.fake.recv()
        rig.fake.send(_packet(5, second))
    var out = _connect(rig.conn, rig.fake, "s3cret")
    rig.fake.close()
    return out^


def test_malformed_authentication_answers() raises:
    var want = "STORAGE_MALFORMED: connect " + LOC + " at=auth credential=" + CRED
    var data = _nonce(0x21)
    data.append(0)
    var sw = _switch("caching_sha2_password", data)
    # A second switch.
    assert_equal(_auth_refusal(sw.copy(), sw.copy()), want)
    # A switch whose nonce is 19 bytes.
    assert_equal(_auth_refusal(_switch("caching_sha2_password", _head(_nonce(0x21), 19))), want)
    # A switch with no NUL after the method.
    var no_nul = List[UInt8]()
    no_nul.append(0xFE)
    _ascii(no_nul, "caching_sha2_password")
    assert_equal(_auth_refusal(no_nul^), want)
    # A method name that is not 1 to 64 ASCII letters, digits and `_`: a
    # message never carries the server's other bytes.
    var name_64 = String("")
    for _ in range(64):
        name_64 += "m"
    assert_equal(_auth_refusal(_switch("", data.copy())), want)
    assert_equal(_auth_refusal(_switch("native\npassword", data.copy())), want)
    assert_equal(_auth_refusal(_switch(name_64 + "m", data.copy())), want)
    assert_equal(
        _auth_refusal(_switch(name_64, data.copy())),
        "DATABASE_AUTH_METHOD_UNSUPPORTED: connect " + LOC + " at=auth method="
        + name_64 + " credential=" + CRED,
    )
    # 0x01 with another status, and with three bytes.
    assert_equal(_auth_refusal(_bytes(0x01, 0x05)), want)
    assert_equal(_auth_refusal(_bytes(0x01, 0x03, 0x00)), want)
    # A first byte that is no answer.
    assert_equal(_auth_refusal(_bytes(0x02)), want)
    # An ERR cut after its number's first byte, and one cut in its SQLSTATE.
    assert_equal(_auth_refusal(_bytes(0xFF, 0x15)), want)
    var cut = List[UInt8]()
    cut.append(0xFF)
    _le(cut, 1045, 2)
    _ascii(cut, "#280")
    assert_equal(_auth_refusal(cut^), want)
    # An ERR whose SQLSTATE is not five digits and capital letters.
    assert_equal(_auth_refusal(_err(1045, "28o00", "Access denied")), want)
    print("  ok: malformed authentication answers")


# -----------------------------------------------------------------------------
# 12. Calls out of order
# -----------------------------------------------------------------------------
def _raised_by_start_query(mut conn: MysqlConnection) -> String:
    try:
        conn.start_query(String("SELECT 1"))
    except e:
        return String(e)
    return String("")


def _raised_by_poll(mut conn: MysqlConnection) -> String:
    try:
        _ = conn.poll()
    except e:
        return String(e)
    return String("")


def _raised_by_poll_connect(mut conn: MysqlConnection) -> String:
    try:
        _ = conn.poll_connect(String("s3cret").as_bytes())
    except e:
        return String(e)
    return String("")


def test_calls_out_of_order() raises:
    var rig = _Rig()
    var not_open = "mysql_wire: start_query needs a connected connection with no query in flight"
    var no_query = "mysql_wire: poll needs a query in flight"
    var open = "mysql_wire: poll_connect on a connection that is open or broken"
    assert_equal(_raised_by_start_query(rig.conn), not_open)
    assert_equal(_raised_by_poll(rig.conn), no_query)
    _upto_tls(rig.fake)
    rig.fake.recv()
    rig.fake.send(_packet(3, _ok()))
    assert_equal(_connect(rig.conn, rig.fake, "s3cret"), "")
    assert_equal(_raised_by_poll_connect(rig.conn), open)
    assert_equal(_raised_by_poll(rig.conn), no_query)
    rig.fake.close()
    # A connection whose connect failed is broken.
    var broken = _Rig()
    broken.fake.add(_CLOSE)
    assert_false(_connect(broken.conn, broken.fake, "s3cret") == "")
    assert_equal(_raised_by_poll_connect(broken.conn), open)
    assert_equal(_raised_by_start_query(broken.conn), not_open)
    print("  ok: calls out of order are refused")


def main() raises:
    print("== mysql_wire connect ==")
    test_fast_path_connects_inside_verified_tls()
    test_full_path_sends_the_password_inside_tls()
    test_switch_to_caching_sha2_answers_the_new_nonce()
    test_wrong_password_is_auth_failed()
    test_other_methods_are_refused_by_name()
    test_server_without_tls_is_refused_before_any_login()
    test_greeting_refusals()
    test_tls_that_does_not_verify()
    test_transport_failures()
    test_nul_in_a_name_is_refused_before_reading()
    test_malformed_authentication_answers()
    test_calls_out_of_order()
    print("== PASSED ==")
