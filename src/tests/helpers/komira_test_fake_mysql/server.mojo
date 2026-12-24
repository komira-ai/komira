# =============================================================================
# komira_test_fake_mysql/server.mojo -- the server half of the fake
# =============================================================================
#
# A MySQL server over a loopback listener that speaks as much of the
# client/server protocol as mysql_wire's client uses:
#
#   * The v10 greeting (capabilities 0xDFFFFFFF, without CLIENT_SSL when the
#     script has no TLS; a 20-byte nonce; plugin caching_sha2_password).
#   * The SSLRequest (any other packet there fails the fake: the client body
#     is not speaking the protocol), then a TLS 1.3 server with http_core's throwaway
#     certificate, then HandshakeResponse41 (user and database are logged).
#   * The login the script names (`auth`): the caching_sha2 fast path, whose
#     scramble of the nonce is verified against the scripted password (0x01
#     0x03, then OK); the full path (0x01 0x04, then the password and a NUL
#     are compared, then OK); or an auth switch to mysql_native_password. A
#     wrong scramble, password or user is ERR 1045 #28000; a database other
#     than the scripted one is ERR 1049 #42000 in place of the OK.
#   * COM_QUERY and COM_STMT_PREPARE answered from the script (script.mojo),
#     COM_STMT_CLOSE counted (no answer), COM_QUIT ending the connection.
#     A statement the script does not hold is ERR 1064 #42000 and is logged
#     either way; a command the fake does not serve is ERR 1047 #08S01.
#
# THE ENDS OF A CONNECTION. A client that has gone (end of stream, a reset, a
# failed TLS record) ends the connection it was on, without a failure: the
# test says what the client should have seen. The fake fails on what is its
# own to check: a first packet that is no SSLRequest, a TLS certificate it
# cannot load, a socket that will not
# accept. Its listener and every connection are closed when it returns,
# whichever way it ends, so a client never waits on a dead server. `wake_fd`
# is the read end of a pair whose other end the runner closes when the client
# body is done: the accept wait ends on it.
# =============================================================================

from std.pathlib import Path

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.reactor.socket_setup import wait_readable
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.tcp_stream import TcpListener, TcpStream
from crypto.sha256 import sha256
from http_core.tls import (
    TLS_OUTCOME_BLOCKED_ON_READ,
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    TlsConfig,
    TlsConnection,
    tls_init,
)

from .script import (
    FAKE_MY_AUTH_FULL,
    FAKE_MY_AUTH_NATIVE,
    FakeMyColumn,
    FakeMyLog,
    FakeMyScript,
    _ANSWER_ERROR,
    _ANSWER_MORE_RESULTS,
    _ANSWER_OK,
    _ANSWER_ROWS_THEN_CLOSE,
    _LOG_CLOSE,
    _LOG_DATABASE,
    _LOG_LOGIN,
    _LOG_PREPARE,
    _LOG_QUERY,
    _LOG_QUIT,
    _LOG_TLS,
    _LOG_USER,
    _lenenc,
)

comptime BRT = BlockingRuntime[NoopSink]

# The throwaway certificate and key the TLS session uses, and the root that
# signed the certificate (what a client trusts). A test that logs in over TLS
# stages the files it reads (BUCK `test_data`).
comptime FAKE_MY_TLS_CERT_PATH = "src/http_core/tests/fixtures/tls/leaf_cert.pem"
comptime FAKE_MY_TLS_KEY_PATH = "src/http_core/tests/fixtures/tls/leaf_key.pem"
comptime FAKE_MY_TLS_ROOT_PATH = "src/http_core/tests/fixtures/tls/root_ca.pem"

# The greeting's capability flags: every flag of a MySQL 8 server, and the one
# a server without TLS leaves out.
comptime _CAPS_ALL: UInt32 = 0xDFFFFFFF
comptime _CLIENT_SSL: UInt32 = 0x800
comptime _CLIENT_CONNECT_WITH_DB: UInt32 = 0x8

# The status flags of an OK or EOF packet.
comptime _STATUS_AUTOCOMMIT: Int = 0x0002
comptime _STATUS_MORE_RESULTS: Int = 0x0008

comptime _COM_QUIT: UInt8 = 0x01
comptime _COM_QUERY: UInt8 = 0x03
comptime _COM_STMT_PREPARE: UInt8 = 0x16
comptime _COM_STMT_CLOSE: UInt8 = 0x19

comptime _NATIVE_PASSWORD = "mysql_native_password"
comptime _CACHING_SHA2 = "caching_sha2_password"


# -----------------------------------------------------------------------------
# Packet builders
# -----------------------------------------------------------------------------
def _put_le(mut b: List[UInt8], v: Int, n: Int):
    for i in range(n):
        b.append(UInt8((v >> (8 * i)) & 0xFF))


def _put_text(mut b: List[UInt8], s: String):
    b.extend(s.as_bytes())


def _put_lstr(mut b: List[UInt8], s: String):
    _lenenc(b, s.byte_length())
    _put_text(b, s)


def _packet(mut out: List[UInt8], seq: Int, payload: List[UInt8]):
    """Append `payload` as one packet: length, sequence id, bytes."""
    _put_le(out, len(payload), 3)
    out.append(UInt8(seq & 0xFF))
    out.extend(Span(payload))


def _nonce() -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(20):
        out.append(UInt8(1 + i))
    return out^


def _greeting(tls: Bool, connection: Int) -> List[UInt8]:
    """Protocol::HandshakeV10."""
    var caps = _CAPS_ALL if tls else _CAPS_ALL & ~_CLIENT_SSL
    var nonce = _nonce()
    var p = List[UInt8]()
    p.append(10)
    _put_text(p, "8.4.3")
    p.append(0)
    _put_le(p, connection + 1, 4)
    p.extend(Span(nonce)[0:8])
    p.append(0)
    _put_le(p, Int(caps & 0xFFFF), 2)
    p.append(255)  # character set
    _put_le(p, _STATUS_AUTOCOMMIT, 2)
    _put_le(p, Int(caps >> 16), 2)
    p.append(21)  # auth_plugin_data_len
    for _ in range(10):
        p.append(0)
    p.extend(Span(nonce)[8:20])
    p.append(0)
    _put_text(p, _CACHING_SHA2)
    p.append(0)
    return p^


def _ok_payload() -> List[UInt8]:
    """OK: no rows, no insert id, autocommit, no warnings."""
    var p = List[UInt8]()
    p.append(0x00)
    p.append(0x00)
    p.append(0x00)
    _put_le(p, _STATUS_AUTOCOMMIT, 2)
    _put_le(p, 0, 2)
    return p^


def _eof_payload(status: Int) -> List[UInt8]:
    var p = List[UInt8]()
    p.append(0xFE)
    _put_le(p, 0, 2)
    _put_le(p, status, 2)
    return p^


def _err_payload(number: Int, sqlstate: String, text: String) -> List[UInt8]:
    var p = List[UInt8]()
    p.append(0xFF)
    _put_le(p, number, 2)
    p.append(UInt8(ord("#")))
    _put_text(p, sqlstate)
    _put_text(p, text)
    return p^


def _column_payload(c: FakeMyColumn, schema: String) -> List[UInt8]:
    """Protocol::ColumnDefinition41."""
    var p = List[UInt8]()
    _put_lstr(p, "def")
    _put_lstr(p, schema)
    _put_lstr(p, "")  # table
    _put_lstr(p, "")  # original table
    _put_lstr(p, c.name)
    _put_lstr(p, c.name)  # original name
    p.append(0x0C)
    _put_le(p, Int(c.charset), 2)
    _put_le(p, Int(c.length), 4)
    p.append(c.type_code)
    _put_le(p, Int(c.flags), 2)
    p.append(c.decimals)
    p.append(0)
    p.append(0)
    return p^


def _text_of(b: List[UInt8], start: Int, end: Int) -> String:
    """The bytes `start` to `end` as an owned String."""
    var copy = List[UInt8](capacity=end - start)
    for i in range(start, end):
        copy.append(b[i])
    return String(StringSlice(unsafe_from_utf8=Span(copy)))


def _scramble(password: String) -> List[UInt8]:
    """The caching_sha2_password fast-path response to the greeting's nonce:
    SHA256(password) XOR SHA256(SHA256(SHA256(password)) + nonce); empty for
    an empty password."""
    var out = List[UInt8]()
    if password.byte_length() == 0:
        return out^
    var stage1 = sha256(password.as_bytes())
    var stage2 = sha256(Span[UInt8](stage1))
    var input = List[UInt8]()
    input.extend(Span[UInt8](stage2))
    input.extend(Span(_nonce()))
    var digest = sha256(Span[UInt8](input))
    for i in range(32):
        out.append(stage1[i] ^ digest[i])
    return out^


# -----------------------------------------------------------------------------
# One connection's byte channel: plain until TLS starts.
# -----------------------------------------------------------------------------
struct _Chan(Movable):
    var stream: TcpStream
    var tls: Optional[TlsConnection]

    def __init__(out self, var stream: TcpStream):
        self.stream = stream^
        self.tls = Optional[TlsConnection]()

    def start_tls(mut self) raises -> Bool:
        """Run the server side of the TLS handshake on the connection's
        socket. False when the client ends it (a refused certificate)."""
        var config = TlsConfig()
        config.load_cert(
            Path(FAKE_MY_TLS_CERT_PATH).read_text(),
            Path(FAKE_MY_TLS_KEY_PATH).read_text(),
        )
        var conn = TlsConnection(config)
        conn.bind_fd(self.stream.fd())
        while True:
            var outcome = conn.handshake()
            if outcome == TLS_OUTCOME_DONE:
                self.tls = Optional[TlsConnection](conn^)
                return True
            if outcome == TLS_OUTCOME_ERROR:
                return False
            if outcome == TLS_OUTCOME_BLOCKED_ON_READ:
                _ = wait_readable(self.stream.fd(), Int32(-1), -1)

    def read_exact(
        mut self, mut reactor: Reactor[NoopSink], n: Int, mut out: List[UInt8]
    ) raises -> Bool:
        """Append the next `n` bytes to `out`. False when the client's end of
        the stream (or a TLS failure) comes first."""
        var got = 0
        while got < n:
            var want = min(n - got, 4096)
            if self.tls:
                if not self.tls.value().has_buffered_readable():
                    _ = wait_readable(self.stream.fd(), Int32(-1), -1)
                var scratch = List[UInt8](capacity=want)
                var res = self.tls.value().recv(scratch, want)
                if res[0] == TLS_OUTCOME_DONE:
                    if res[1] <= 0:
                        return False
                    for c in scratch:
                        out.append(c)
                    got += res[1]
                elif res[0] != TLS_OUTCOME_BLOCKED_ON_READ:
                    return False
            else:
                var scratch = Array[UInt8, 4096](fill=0)
                var read = self.stream.read[NoopSink](
                    reactor, Span[UInt8](scratch)[0:want]
                )
                if read <= 0:
                    return False
                for i in range(Int(read)):
                    out.append(scratch[i])
                got += Int(read)
        return True

    def send(
        mut self, mut reactor: Reactor[NoopSink], data: List[UInt8]
    ) raises -> Bool:
        """Send all of `data`. False when the client is gone."""
        var off = 0
        while off < len(data):
            if self.tls:
                var res = self.tls.value().send(
                    Span[UInt8](data)[off : len(data)]
                )
                if res[1] < 0:
                    return False
                off += res[1]
            else:
                off += Int(
                    self.stream.write[NoopSink](
                        reactor, Span[UInt8](data)[off : len(data)]
                    )
                )
        return True

    def read_packet(
        mut self,
        mut reactor: Reactor[NoopSink],
        mut seq: Int,
        mut payload: List[UInt8],
    ) raises -> Bool:
        """The next packet: its sequence id and its payload. False when the
        client is gone."""
        var head = List[UInt8]()
        if not self.read_exact(reactor, 4, head):
            return False
        seq = Int(head[3])
        var n = Int(head[0]) | (Int(head[1]) << 8) | (Int(head[2]) << 16)
        return self.read_exact(reactor, n, payload)




# -----------------------------------------------------------------------------
# The server
# -----------------------------------------------------------------------------
struct _Login(Movable):
    """What a HandshakeResponse41 holds that the fake keeps: the user, the
    auth response and the database."""

    var user: String
    var auth: List[UInt8]
    var database: String

    def __init__(out self, var user: String, var auth: List[UInt8], var database: String):
        self.user = user^
        self.auth = auth^
        self.database = database^


def _nul_end(b: List[UInt8], start: Int) -> Int:
    """Where the NUL-terminated string at `start` ends (the length of `b`
    when it has no NUL)."""
    var end = start
    while end < len(b) and b[end] != 0:
        end += 1
    return end


def _parse_login(p: List[UInt8]) -> _Login:
    """The user, the auth response (behind a one-byte length) and, when
    CLIENT_CONNECT_WITH_DB is set, the database of a HandshakeResponse41. A
    payload cut short yields what precedes the cut."""
    var caps = UInt32(0)
    for i in range(min(4, len(p))):
        caps |= UInt32(p[i]) << UInt32(8 * i)
    var user_end = _nul_end(p, 32)
    var user = _text_of(p, min(32, len(p)), user_end)
    var at = user_end + 1
    var auth = List[UInt8]()
    if at < len(p):
        var n = Int(p[at])
        for i in range(at + 1, min(at + 1 + n, len(p))):
            auth.append(p[i])
        at += 1 + n
    var database = String("")
    if caps & _CLIENT_CONNECT_WITH_DB != 0 and at < len(p):
        database = _text_of(p, at, _nul_end(p, at))
    return _Login(user^, auth^, database^)


def _pick(sqls: List[String], mut served: List[Bool], sql: String) -> Int:
    """The scripted entry for `sql`: the first of its entries not yet used,
    else the last of them; -1 when there is none."""
    var found = -1
    for i in range(len(sqls)):
        if sqls[i] == sql:
            found = i
            if not served[i]:
                break
    if found >= 0:
        served[found] = True
    return found


struct FakeMyServer(Movable):
    """The server of one run: the script it follows, the listener it accepts
    on and the log it fills. `serve` runs it on the calling thread."""

    var script: FakeMyScript
    var listener: Optional[TcpListener]
    var wake_fd: Int32
    var log: FakeMyLog
    var _query_sqls: List[String]
    var _query_served: List[Bool]
    var _prepare_sqls: List[String]
    var _prepare_served: List[Bool]

    def __init__(
        out self,
        var script: FakeMyScript,
        var listener: TcpListener,
        wake_fd: Int32,
    ):
        var query_sqls = List[String]()
        var query_served = List[Bool]()
        for q in script.queries:
            query_sqls.append(q.sql)
            query_served.append(False)
        var prepare_sqls = List[String]()
        var prepare_served = List[Bool]()
        for p in script.prepares:
            prepare_sqls.append(p.sql)
            prepare_served.append(False)
        self._query_sqls = query_sqls^
        self._query_served = query_served^
        self._prepare_sqls = prepare_sqls^
        self._prepare_served = prepare_served^
        self.script = script^
        self.listener = Optional[TcpListener](listener^)
        self.wake_fd = wake_fd
        self.log = FakeMyLog()

    def serve(mut self) raises:
        """Serve `script.connections` connections in sequence. Ends early,
        without a failure, when the wake end of the runner's pair becomes
        readable (the client body is done) and no client is waiting to be
        accepted. The listener is closed when this returns."""
        var listener = self.listener.take()
        tls_init()
        var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        for _ in range(self.script.connections):
            _ = wait_readable(listener.fd(), self.wake_fd, -1)
            var accepted = listener.try_accept()
            if not accepted.is_ready():
                return
            var chan = _Chan(TcpStream(Int32(Int(accepted.value()))))
            var index = self.log.open_connection()
            self._connection(index, chan, reactor)

    def _send_packets(
        self,
        mut chan: _Chan,
        mut reactor: Reactor[NoopSink],
        packets: List[List[UInt8]],
        first_seq: Int,
    ) raises -> Bool:
        """Send each payload as a packet, sequence ids counting from
        `first_seq`."""
        var out = List[UInt8]()
        for i in range(len(packets)):
            _packet(out, first_seq + i, packets[i])
        return chan.send(reactor, out)

    def _connection(
        mut self,
        index: Int,
        mut chan: _Chan,
        mut reactor: Reactor[NoopSink],
    ) raises:
        var out = List[UInt8]()
        _packet(out, 0, _greeting(self.script.tls, index))
        if not chan.send(reactor, out):
            return
        var seq = 0
        var payload = List[UInt8]()
        # The SSLRequest (a client that will not log in over plaintext closes
        # instead), then the TLS session.
        if not chan.read_packet(reactor, seq, payload):
            return
        if len(payload) != 32 or seq != 1:
            raise Error(
                "komira_test_fake_mysql: the packet after the greeting was not"
                " an SSLRequest"
            )
        if not chan.start_tls():
            return
        self.log.record(index, _LOG_TLS)
        payload = List[UInt8]()
        if not chan.read_packet(reactor, seq, payload):
            return
        var login = _parse_login(payload)
        self.log.record(index, _LOG_USER, login.user)
        self.log.record(index, _LOG_DATABASE, login.database)
        var next_seq = seq + 1
        if not self._authenticate(chan, reactor, login, next_seq):
            return
        out = List[UInt8]()
        if login.database != self.script.database:
            _packet(
                out,
                next_seq,
                _err_payload(
                    1049, "42000", "Unknown database '" + login.database + "'"
                ),
            )
            _ = chan.send(reactor, out)
            return
        _packet(out, next_seq, _ok_payload())
        if not chan.send(reactor, out):
            return
        self.log.record(index, _LOG_LOGIN)
        self._commands(index, login.user, chan, reactor)

    def _denied(self, login: _Login) -> List[UInt8]:
        return _err_payload(
            1045,
            "28000",
            "Access denied for user '"
            + login.user
            + "' (using password: YES) password '"
            + self.script.password
            + "'",
        )

    def _authenticate(
        mut self,
        mut chan: _Chan,
        mut reactor: Reactor[NoopSink],
        login: _Login,
        mut seq: Int,
    ) raises -> Bool:
        """Run the login the script names. True when the client is
        authenticated and `seq` is the sequence id of the OK to send; False
        when the exchange ended (an ERR was sent, or the client is gone)."""
        var out = List[UInt8]()
        if self.script.auth == FAKE_MY_AUTH_NATIVE:
            var p = List[UInt8]()
            p.append(0xFE)
            _put_text(p, _NATIVE_PASSWORD)
            p.append(0)
            p.extend(Span(_nonce()))
            p.append(0)
            _packet(out, seq, p)
            _ = chan.send(reactor, out)
            return False
        if login.user != self.script.user:
            _packet(out, seq, self._denied(login))
            _ = chan.send(reactor, out)
            return False
        if self.script.auth == FAKE_MY_AUTH_FULL:
            var ask = List[UInt8]()
            ask.append(0x01)
            ask.append(0x04)
            _packet(out, seq, ask)
            if not chan.send(reactor, out):
                return False
            var got = List[UInt8]()
            if not chan.read_packet(reactor, seq, got):
                return False
            var want = List[UInt8]()
            _put_text(want, self.script.password)
            want.append(0)
            seq += 1
            if got != want:
                out = List[UInt8]()
                _packet(out, seq, self._denied(login))
                _ = chan.send(reactor, out)
                return False
            return True
        if login.auth != _scramble(self.script.password):
            _packet(out, seq, self._denied(login))
            _ = chan.send(reactor, out)
            return False
        var fast = List[UInt8]()
        fast.append(0x01)
        fast.append(0x03)
        _packet(out, seq, fast)
        if not chan.send(reactor, out):
            return False
        seq += 1
        return True

    def _commands(
        mut self,
        index: Int,
        user: String,
        mut chan: _Chan,
        mut reactor: Reactor[NoopSink],
    ) raises:
        var statement_id = 0
        while True:
            var seq = 0
            var payload = List[UInt8]()
            if not chan.read_packet(reactor, seq, payload) or len(payload) == 0:
                return
            var command = payload[0]
            var text = _text_of(payload, 1, len(payload))
            var packets = List[List[UInt8]]()
            if command == _COM_QUIT:
                self.log.record(index, _LOG_QUIT)
                return
            if command == _COM_STMT_CLOSE:
                self.log.record(index, _LOG_CLOSE)
                continue
            if command == _COM_QUERY:
                self.log.record(index, _LOG_QUERY, text)
                if not self._query(text, user, packets):
                    # The rows went out; the connection closes before the
                    # closing EOF.
                    _ = self._send_packets(chan, reactor, packets, 1)
                    return
            elif command == _COM_STMT_PREPARE:
                self.log.record(index, _LOG_PREPARE, text)
                statement_id += 1
                self._prepare(text, statement_id, user, packets)
            else:
                packets.append(
                    _err_payload(1047, "08S01", "Unknown command")
                )
            if not self._send_packets(chan, reactor, packets, 1):
                return

    def _error_text(self, user: String) -> String:
        return (
            "scripted error for user '"
            + user
            + "' password '"
            + self.script.password
            + "'"
        )

    def _query(
        mut self, sql: String, user: String, mut packets: List[List[UInt8]]
    ) -> Bool:
        """Append the packets answering a COM_QUERY of `sql`. False for an
        answer that ends with the connection closed."""
        var at = _pick(self._query_sqls, self._query_served, sql)
        if at < 0:
            packets.append(
                _err_payload(1064, "42000", "You have an error in your SQL syntax")
            )
            return True
        ref answer = self.script.queries[at].answer
        if answer.kind == _ANSWER_OK:
            packets.append(_ok_payload())
            return True
        if answer.kind == _ANSWER_ERROR:
            packets.append(
                _err_payload(
                    Int(answer.number), answer.sqlstate, self._error_text(user)
                )
            )
            return True
        var count = List[UInt8]()
        _lenenc(count, len(answer.column_list))
        packets.append(count^)
        for c in answer.column_list:
            packets.append(_column_payload(c, self.script.database))
        packets.append(_eof_payload(_STATUS_AUTOCOMMIT))
        for r in answer.row_list:
            packets.append(r.payload.copy())
        if answer.kind == _ANSWER_ROWS_THEN_CLOSE:
            return False
        var status = _STATUS_AUTOCOMMIT
        if answer.kind == _ANSWER_MORE_RESULTS:
            status = _STATUS_MORE_RESULTS
        packets.append(_eof_payload(status))
        return True

    def _prepare(
        mut self,
        sql: String,
        statement_id: Int,
        user: String,
        mut packets: List[List[UInt8]],
    ):
        """Append the packets answering a COM_STMT_PREPARE of `sql`."""
        var at = _pick(self._prepare_sqls, self._prepare_served, sql)
        if at < 0:
            packets.append(
                _err_payload(1064, "42000", "You have an error in your SQL syntax")
            )
            return
        ref prepare = self.script.prepares[at]
        if prepare.failed:
            packets.append(
                _err_payload(
                    Int(prepare.number), prepare.sqlstate, self._error_text(user)
                )
            )
            return
        var head = List[UInt8]()
        head.append(0x00)
        _put_le(head, statement_id, 4)
        _put_le(head, len(prepare.columns), 2)
        _put_le(head, 0, 2)  # no parameters
        head.append(0x00)
        _put_le(head, 0, 2)  # no warnings
        packets.append(head^)
        if len(prepare.columns) > 0:
            for c in prepare.columns:
                packets.append(_column_payload(c, self.script.database))
            packets.append(_eof_payload(_STATUS_AUTOCOMMIT))
