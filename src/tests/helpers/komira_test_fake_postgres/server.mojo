# =============================================================================
# komira_test_fake_postgres/server.mojo -- the server half of the fake
# =============================================================================
#
# A Postgres server over a loopback listener that speaks as much of
# pgwire v3 as the client's read path uses:
#
#   * SSLRequest: `S` and a TLS 1.3 server with http_core's throwaway
#     certificate, or `N`.
#   * StartupMessage (user, database, recorded in the log), then the login the
#     script names: SCRAM-SHA-256 verified against the scripted password
#     (the client proof is checked, the server signature is sent), or an
#     MD5 or cleartext password request.
#   * A failed login is a FATAL ErrorResponse 28P01 and the connection ends;
#     a database other than the scripted one is FATAL 3D000 after the login.
#   * ParameterStatus, BackendKeyData and ReadyForQuery after the login.
#   * Parse, Describe and Sync of the extended protocol, and the simple Query,
#     answered from the script (script.mojo). Anything the script does not
#     hold is ErrorResponse 42601 (a statement) or 0A000 (a message type),
#     and a statement is recorded in the log either way. After an error the
#     server reads on to Sync, as Postgres does.
#   * A simple Query that is a scripted `FakePgCopyIn` (COPY FROM STDIN): the
#     CopyInResponse, then the client's CopyData, CopyDone and CopyFail go to
#     `CopyInRun` (copy_in.mojo); each tuple is logged. A scripted
#     `commit_hang_up` logs a COMMIT and closes the connection unanswered.
#   * Terminate ends the connection.
#
# CONNECTIONS AT THE SAME TIME. `serve` starts one thread per scripted
# connection (`fork_join`); each waits on the listener and the wake fd,
# accepts one connection and serves it on its own reactor. Accepting and
# numbering a connection happen under one lock, so connections are numbered
# from 0 in the order accepted, and every write to the log is under that lock,
# so the log is in the order the fake received what it holds. A thread that is
# woken with nothing to accept goes back to waiting, unless the wake fd is
# readable, when it ends.
#
# THE ENDS OF A CONNECTION. A client that has gone (end of stream, a reset, a
# failed TLS record) ends the connection it was on, without a failure: the
# test says what the client should have seen. The fake fails on what is its
# own to check: a startup it cannot read, a TLS certificate it cannot load, a
# socket that will not accept. Its listener and every connection are closed
# when it returns, whichever way it ends, so a client never waits on a dead
# server. `wake_fd` is the read end of a pair whose other end the runner
# closes when the client body is done: the accept wait ends on it.
# =============================================================================

from std.memory import Pointer
from std.pathlib import Path

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.reactor.socket_setup import wait_readable
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.tcp_stream import TcpListener, TcpStream
from crypto.hmac import constant_time_eq_32, hmac_sha256
from crypto.pbkdf2 import pbkdf2_hmac_sha256_32
from crypto.sha256 import sha256
from encoding import base64_decode, base64_encode
from fork_join import ForkJoinBody, fork_join
from http_core.tls import (
    TLS_OUTCOME_BLOCKED_ON_READ,
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    TlsConfig,
    TlsConnection,
    tls_init,
)
from sync import SpinMutex

from .copy_in import (
    COPY_IN_CANCELLED,
    COPY_IN_DONE,
    COPY_IN_FAILED,
    COPY_IN_MORE,
    CopyInRun,
    copy_in_response,
)
from .script import (
    FAKE_PG_AUTH_MD5,
    FAKE_PG_AUTH_SCRAM,
    FAKE_PG_PARSE_COLUMNS,
    FAKE_PG_PARSE_ERROR,
    FAKE_PG_PARSE_HANG_UP,
    FakePgCopy,
    FakePgLog,
    FakePgQuery,
    FakePgScript,
    FAKE_PG_QUERY_COMMAND,
    FAKE_PG_QUERY_ERROR,
)

comptime BRT = BlockingRuntime[NoopSink]

# The throwaway certificate and key the TLS answer uses. A test that has the
# server answer `S` stages both files (BUCK `test_data`).
comptime FAKE_PG_TLS_CERT_PATH = "src/http_core/tests/fixtures/tls/leaf_cert.pem"
comptime FAKE_PG_TLS_KEY_PATH = "src/http_core/tests/fixtures/tls/leaf_key.pem"

# The salt and iteration count of every SCRAM exchange.
comptime FAKE_PG_SCRAM_ITERATIONS: Int = 4096

comptime _SSL_REQUEST: Int = 80877103
comptime _PROTOCOL_3_0: Int = 196608
comptime _SERVER_NONCE = "komirafakeserver"

comptime _AUTH_OK: Int = 0
comptime _AUTH_CLEARTEXT: Int = 3
comptime _AUTH_MD5: Int = 5
comptime _AUTH_SASL: Int = 10
comptime _AUTH_SASL_CONTINUE: Int = 11
comptime _AUTH_SASL_FINAL: Int = 12

# What the SCRAM exchange ended as.
comptime _LOGIN_GONE: UInt8 = 0  # the client went away
comptime _LOGIN_OK: UInt8 = 1
comptime _LOGIN_REFUSED: UInt8 = 2  # an ErrorResponse was sent


# -----------------------------------------------------------------------------
# Message builders
# -----------------------------------------------------------------------------
def _put_i16(mut b: List[UInt8], v: Int):
    var u = UInt16(v & 0xFFFF)
    b.append(UInt8(u >> 8))
    b.append(UInt8(u & 0xFF))


def _put_i32(mut b: List[UInt8], v: Int):
    var u = UInt32(v & 0xFFFFFFFF)
    b.append(UInt8((u >> 24) & 0xFF))
    b.append(UInt8((u >> 16) & 0xFF))
    b.append(UInt8((u >> 8) & 0xFF))
    b.append(UInt8(u & 0xFF))


def _put_text(mut b: List[UInt8], s: String):
    for c in s.as_bytes():
        b.append(c)


def _put_cstr(mut b: List[UInt8], s: String):
    _put_text(b, s)
    b.append(0)


def _i32(b: List[UInt8], off: Int) -> Int:
    var u = (
        (UInt32(b[off]) << 24)
        | (UInt32(b[off + 1]) << 16)
        | (UInt32(b[off + 2]) << 8)
        | UInt32(b[off + 3])
    )
    return Int(Int32(u))


def _text_of(b: List[UInt8], start: Int, end: Int) -> String:
    """The bytes `start` to `end` as an owned String."""
    var copy = List[UInt8](capacity=end - start)
    for i in range(start, end):
        copy.append(b[i])
    return String(StringSlice(unsafe_from_utf8=Span(copy)))


def _message(mut out: List[UInt8], kind: String, body: List[UInt8]):
    out.append(kind.as_bytes()[0])
    _put_i32(out, len(body) + 4)
    for c in body:
        out.append(c)


def _auth(mut out: List[UInt8], code: Int, payload: String = ""):
    var body = List[UInt8]()
    _put_i32(body, code)
    _put_text(body, payload)
    _message(out, "R", body)


def _error(mut out: List[UInt8], severity: String, sqlstate: String, text: String):
    var body = List[UInt8]()
    body.append(UInt8(ord("S")))
    _put_cstr(body, severity)
    body.append(UInt8(ord("V")))
    _put_cstr(body, severity)
    body.append(UInt8(ord("C")))
    _put_cstr(body, sqlstate)
    body.append(UInt8(ord("M")))
    _put_cstr(body, text)
    body.append(0)
    _message(out, "E", body)


def _ready(mut out: List[UInt8], status: UInt8):
    var body = List[UInt8]()
    body.append(status)
    _message(out, "Z", body)


def _parameter(mut out: List[UInt8], name: String, value: String):
    var body = List[UInt8]()
    _put_cstr(body, name)
    _put_cstr(body, value)
    _message(out, "S", body)


def _complete(mut out: List[UInt8], tag: String):
    var body = List[UInt8]()
    _put_cstr(body, tag)
    _message(out, "C", body)


# -----------------------------------------------------------------------------
# SCRAM, server side
# -----------------------------------------------------------------------------
def _scram_salt() -> List[UInt8]:
    var salt = List[UInt8]()
    for i in range(16):
        salt.append(UInt8(0x30 + i * 7))
    return salt^


def _field(text: String, key: String) -> String:
    """The value of the comma-separated field starting with `key`, "" when
    there is none."""
    var b = List[UInt8]()
    _put_text(b, text)
    var k = key.as_bytes()
    var start = 0
    for i in range(len(b) + 1):
        if i == len(b) or b[i] == UInt8(ord(",")):
            var hit = i - start >= len(k)
            if hit:
                for j in range(len(k)):
                    if b[start + j] != k[j]:
                        hit = False
            if hit:
                return _text_of(b, start + len(k), i)
            start = i + 1
    return String("")


def _before_last_comma(text: String) -> String:
    var b = List[UInt8]()
    _put_text(b, text)
    var cut = len(b)
    for i in range(len(b)):
        if b[i] == UInt8(ord(",")):
            cut = i
    return _text_of(b, 0, cut)


def _proof_matches(
    password: String, client_proof_b64: String, auth_message: String
) raises -> Tuple[Bool, String]:
    """Whether the client proof is the one `password` makes for
    `auth_message`, and the server signature (base64) to send when it is."""
    var salt = _scram_salt()
    var salted = pbkdf2_hmac_sha256_32(
        password.as_bytes(), Span[UInt8](salt), FAKE_PG_SCRAM_ITERATIONS
    )
    var client_key = hmac_sha256(
        Span[UInt8](salted), String("Client Key").as_bytes()
    )
    var stored_key = sha256(Span[UInt8](client_key))
    var client_sig = hmac_sha256(
        Span[UInt8](stored_key), auth_message.as_bytes()
    )
    # The client's key, as its proof gives it: proof XOR client signature. A
    # proof of the wrong length is padded with zeros, so it cannot match.
    var proof = base64_decode(client_proof_b64)
    var recovered = Array[UInt8, 32](fill=0)
    for i in range(32):
        var p = proof[i] if i < len(proof) else UInt8(0)
        recovered[i] = p ^ client_sig[i]
    var ok = (
        constant_time_eq_32(sha256(Span[UInt8](recovered)), stored_key)
        and len(proof) == 32
    )
    var server_key = hmac_sha256(
        Span[UInt8](salted), String("Server Key").as_bytes()
    )
    var server_sig = hmac_sha256(
        Span[UInt8](server_key), auth_message.as_bytes()
    )
    return (ok, base64_encode(Span[UInt8](server_sig)))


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
            Path(FAKE_PG_TLS_CERT_PATH).read_text(),
            Path(FAKE_PG_TLS_KEY_PATH).read_text(),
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

    def read_frame(
        mut self,
        mut reactor: Reactor[NoopSink],
        mut kind: UInt8,
        mut body: List[UInt8],
    ) raises -> Bool:
        """The next typed frontend message: its type byte and body."""
        var head = List[UInt8]()
        if not self.read_exact(reactor, 5, head):
            return False
        kind = head[0]
        return self.read_exact(reactor, _i32(head, 1) - 4, body)


# -----------------------------------------------------------------------------
# The server
# -----------------------------------------------------------------------------
struct _Session(Movable):
    """What one connection has in flight: the transaction status byte
    (`I` idle, `T` in a transaction, `E` failed), whether the messages up to
    the next Sync are being skipped after an error, which scripted Parse
    the unnamed statement holds (-1 for none), which scripted COPY in is
    reading data (-1 for none) and whether the frames a failed COPY in still
    receives are being dropped."""

    var status: UInt8
    var skipping: Bool
    var parse: Int
    var hung_up: Bool
    var copy: Int
    var run: CopyInRun
    var drop_copy: Bool

    def __init__(out self):
        self.status = UInt8(ord("I"))
        self.skipping = False
        self.parse = -1
        self.hung_up = False
        self.copy = -1
        self.run = CopyInRun()
        self.drop_copy = False

    def fail(mut self, mut out: List[UInt8], sqlstate: String, text: String):
        _error(out, "ERROR", sqlstate, text)
        if self.status == UInt8(ord("T")):
            self.status = UInt8(ord("E"))


struct _Workers[so: MutOrigin](ForkJoinBody):
    """The body of `serve`: every thread runs one worker of the server."""

    # SAFETY: `server` borrows the `FakePgServer` that `serve` runs on, with
    # a concrete origin; `serve` joins every thread (`fork_join`) before it
    # returns, so the server outlives them. The threads share it: the script
    # is only read, the listener and the log are touched under `_lock`, and
    # everything else a worker uses is its own.
    var server: Pointer[FakePgServer, Self.so]

    def __init__(out self, server: Pointer[FakePgServer, Self.so]):
        self.server = server

    def run(self, tid: Int) raises:
        self.server[]._worker()


struct FakePgServer(Movable):
    """The server of one run: the script it follows, the listener it accepts
    on and the log it fills. `serve` runs it on the calling thread."""

    var script: FakePgScript
    var listener: Optional[TcpListener]
    var wake_fd: Int32
    var log: FakePgLog
    var _lock: SpinMutex

    def __init__(
        out self,
        var script: FakePgScript,
        var listener: TcpListener,
        wake_fd: Int32,
    ):
        self.script = script^
        self.listener = Optional[TcpListener](listener^)
        self.wake_fd = wake_fd
        self.log = FakePgLog()
        self._lock = SpinMutex()

    def serve(mut self) raises:
        """Serve `script.connections` connections, up to that many at the
        same time, each on its own thread. A thread ends without a failure
        when the wake end of the runner's pair becomes readable (the client
        body is done) and no client is waiting to be accepted. The listener
        is closed when this returns."""
        if self.script.connections <= 0:
            _ = self.listener.take()
            return
        tls_init()
        var workers = _Workers(Pointer(to=self))
        try:
            fork_join(workers, self.script.connections)
        finally:
            _ = self.listener.take()

    def _record_user(mut self, connection: Int, var user: String):
        self._lock.lock()
        self.log.record_user(connection, user^)
        self._lock.unlock()

    def _record_database(mut self, connection: Int, var database: String):
        self._lock.lock()
        self.log.record_database(connection, database^)
        self._lock.unlock()

    def _record_sql(mut self, connection: Int, var sql: String):
        self._lock.lock()
        self.log.record_sql(connection, sql^)
        self._lock.unlock()

    def _record_tls(mut self, connection: Int):
        self._lock.lock()
        self.log.record_tls(connection)
        self._lock.unlock()

    def _record_ready(mut self, connection: Int):
        self._lock.lock()
        self.log.record_ready(connection)
        self._lock.unlock()

    def _record_copy_frame(
        mut self, connection: Int, tuples: List[List[UInt8]], cancelled: Bool
    ):
        self._lock.lock()
        for t in tuples:
            self.log.record_copied_row(connection, t.copy())
        if cancelled:
            self.log.record_copy_fail(connection)
        self._lock.unlock()

    def _worker(mut self) raises:
        """One thread: wait for a client, accept it, serve it."""
        var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        var listen_fd = self.listener.value().fd()
        while True:
            _ = wait_readable(listen_fd, self.wake_fd, -1)
            # Accepting and numbering are one step, so the numbers follow the
            # order of accept.
            var index = -1
            var fd = Int32(-1)
            self._lock.lock()
            try:
                var accepted = self.listener.value().try_accept()
                if accepted.is_ready():
                    fd = Int32(Int(accepted.value()))
                    index = self.log.open_connection()
            except e:
                self._lock.unlock()
                raise e^
            self._lock.unlock()
            if index >= 0:
                var chan = _Chan(TcpStream(fd))
                self._connection(index, chan, reactor)
                return
            if self.wake_fd >= 0 and wait_readable(
                self.wake_fd, Int32(-1), 0
            ):
                return

    def _connection(
        mut self,
        index: Int,
        mut chan: _Chan,
        mut reactor: Reactor[NoopSink],
    ) raises:
        # The startup packets: SSLRequest, then the StartupMessage.
        var startup = List[UInt8]()
        while True:
            var head = List[UInt8]()
            startup = List[UInt8]()
            if not chan.read_exact(reactor, 4, head):
                return
            if not chan.read_exact(reactor, _i32(head, 0) - 4, startup):
                return
            var code = _i32(startup, 0)
            if code == _PROTOCOL_3_0:
                break
            if code != _SSL_REQUEST:
                raise Error(
                    "komira_test_fake_postgres: unsupported startup code "
                    + String(code)
                )
            var answer = List[UInt8]()
            answer.append(
                UInt8(ord("S")) if self.script.tls_accept else UInt8(ord("N"))
            )
            _ = chan.send(reactor, answer)
            if self.script.tls_accept:
                if not chan.start_tls():
                    return
                self._record_tls(index)

        var user = String("")
        var database = String("")
        var fields = List[String]()
        var start = 4
        for i in range(4, len(startup)):
            if startup[i] == 0:
                fields.append(_text_of(startup, start, i))
                start = i + 1
        for i in range(0, len(fields) - 1, 2):
            if fields[i] == "user":
                user = fields[i + 1]
            elif fields[i] == "database":
                database = fields[i + 1]
        self._record_user(index, user)
        self._record_database(index, database)

        var out = List[UInt8]()
        if self.script.auth != FAKE_PG_AUTH_SCRAM:
            # An MD5 (with a salt) or a cleartext request; the client refuses
            # it and goes, and the fake waits for that.
            var md5 = self.script.auth == FAKE_PG_AUTH_MD5
            _auth(
                out,
                _AUTH_MD5 if md5 else _AUTH_CLEARTEXT,
                "salt" if md5 else "",
            )
            _ = chan.send(reactor, out)
            var kind = UInt8(0)
            var body = List[UInt8]()
            _ = chan.read_frame(reactor, kind, body)
            return
        var login = self._scram(index, chan, reactor, user)
        if login != _LOGIN_OK:
            return

        out = List[UInt8]()
        if database != self.script.database:
            _error(out, "FATAL", "3D000", "no such database")
            _ = chan.send(reactor, out)
            return
        _parameter(out, "server_version", "16.0")
        _parameter(out, "client_encoding", "UTF8")
        var key = List[UInt8]()
        _put_i32(key, 4242)
        _put_i32(key, 0x4B4F4D49)
        _message(out, "K", key)
        _ready(out, UInt8(ord("I")))
        if not chan.send(reactor, out):
            return
        self._record_ready(index)
        self._session(index, chan, reactor)

    def _scram(
        mut self,
        index: Int,
        mut chan: _Chan,
        mut reactor: Reactor[NoopSink],
        user: String,
    ) raises -> UInt8:
        # AuthenticationSASL: the mechanism list, each name NUL-terminated
        # and the list ended by one more NUL, all inside the frame.
        var mechanisms = List[UInt8]()
        _put_i32(mechanisms, _AUTH_SASL)
        _put_cstr(mechanisms, "SCRAM-SHA-256")
        mechanisms.append(0)
        var out = List[UInt8]()
        _message(out, "R", mechanisms)
        if not chan.send(reactor, out):
            return _LOGIN_GONE
        var kind = UInt8(0)
        var body = List[UInt8]()
        if not chan.read_frame(reactor, kind, body):
            return _LOGIN_GONE
        # SASLInitialResponse: the mechanism, the length, then client-first.
        var mech_end = 0
        while body[mech_end] != 0:
            mech_end += 1
        var first_at = mech_end + 5
        var bare = _text_of(body, first_at + 3, len(body))  # past `n,,`
        var nonce = _field(bare, "r=") + _SERVER_NONCE
        var server_first = (
            "r="
            + nonce
            + ",s="
            + base64_encode(Span[UInt8](_scram_salt()))
            + ",i="
            + String(FAKE_PG_SCRAM_ITERATIONS)
        )
        out = List[UInt8]()
        _auth(out, _AUTH_SASL_CONTINUE, server_first)
        if not chan.send(reactor, out):
            return _LOGIN_GONE
        body = List[UInt8]()
        if not chan.read_frame(reactor, kind, body):
            return _LOGIN_GONE
        var client_final = _text_of(body, 0, len(body))
        var auth_message = (
            bare + "," + server_first + "," + _before_last_comma(client_final)
        )
        var verdict = _proof_matches(
            self.script.password, _field(client_final, "p="), auth_message
        )
        out = List[UInt8]()
        if (
            verdict[0]
            and user == self.script.user
            and index != self.script.refuse_login_connection
        ):
            _auth(out, _AUTH_SASL_FINAL, "v=" + verdict[1])
            _auth(out, _AUTH_OK)
            if not chan.send(reactor, out):
                return _LOGIN_GONE
            return _LOGIN_OK
        _error(out, "FATAL", "28P01", "password authentication failed")
        _ = chan.send(reactor, out)
        return _LOGIN_REFUSED

    def _session(
        mut self,
        index: Int,
        mut chan: _Chan,
        mut reactor: Reactor[NoopSink],
    ) raises:
        var session = _Session()
        while True:
            var kind = UInt8(0)
            var body = List[UInt8]()
            if not chan.read_frame(reactor, kind, body):
                return
            var out = List[UInt8]()
            if kind == UInt8(ord("X")):
                return
            if session.copy >= 0:
                self._copy_frame(index, session, kind, body, out)
            elif session.drop_copy and (
                kind == UInt8(ord("d"))
                or kind == UInt8(ord("c"))
                or kind == UInt8(ord("f"))
            ):
                pass
            elif kind == UInt8(ord("S")):
                session.skipping = False
                _ready(out, session.status)
            elif session.skipping:
                pass
            elif kind == UInt8(ord("Q")):
                session.drop_copy = False
                self._query(index, session, _text_of(body, 0, len(body) - 1), out)
                if session.hung_up:
                    return
                if session.copy < 0:
                    _ready(out, session.status)
            elif kind == UInt8(ord("P")):
                self._parse(index, session, body, out)
                if session.hung_up:
                    return
            elif kind == UInt8(ord("D")) and session.parse >= 0:
                self._describe(session, out)
            else:
                session.fail(out, "0A000", "a message the fake does not serve")
                session.skipping = True
            if len(out) > 0 and not chan.send(reactor, out):
                return

    def _parse(
        mut self,
        index: Int,
        mut session: _Session,
        body: List[UInt8],
        mut out: List[UInt8],
    ):
        var at = 0
        while body[at] != 0:  # the statement name
            at += 1
        var end = at + 1
        while body[end] != 0:
            end += 1
        var sql = _text_of(body, at + 1, end)
        self._record_sql(index, sql)
        session.parse = -1
        for i in range(len(self.script.parses)):
            if self.script.parses[i].sql == sql:
                session.parse = i
        if session.parse < 0:
            session.fail(out, "42601", "a statement the fake does not hold")
            session.skipping = True
        elif self.script.parses[session.parse].kind == FAKE_PG_PARSE_HANG_UP:
            session.hung_up = True
        elif self.script.parses[session.parse].kind == FAKE_PG_PARSE_ERROR:
            session.fail(out, self.script.parses[session.parse].sqlstate, "scripted")
            session.skipping = True
            session.parse = -1
        else:
            _message(out, "1", List[UInt8]())

    def _describe(self, session: _Session, mut out: List[UInt8]):
        var params = List[UInt8]()
        _put_i16(params, 0)
        _message(out, "t", params)
        ref parse = self.script.parses[session.parse]
        if parse.kind != FAKE_PG_PARSE_COLUMNS:
            _message(out, "n", List[UInt8]())
            return
        var desc = List[UInt8]()
        _put_i16(desc, len(parse.columns))
        for c in parse.columns:
            _put_cstr(desc, c.name)
            _put_i32(desc, 0)  # table oid
            _put_i16(desc, 0)  # attribute number
            _put_i32(desc, Int(c.type_oid))
            _put_i16(desc, -1)  # type size
            _put_i32(desc, Int(c.type_modifier))
            _put_i16(desc, 1)  # binary
        _message(out, "T", desc)

    def _query(
        mut self,
        index: Int,
        mut session: _Session,
        sql: String,
        mut out: List[UInt8],
    ):
        self._record_sql(index, sql)
        if sql.startswith("BEGIN"):
            if len(self.script.begin_sqlstate.as_bytes()) > 0:
                session.fail(out, self.script.begin_sqlstate, "scripted")
                return
            session.status = UInt8(ord("T"))
            _complete(out, "BEGIN")
            return
        if sql.startswith("COMMIT") and self.script.commit_hang_up:
            session.hung_up = True
            return
        if (
            sql.startswith("COMMIT")
            and len(self.script.commit_sqlstate.as_bytes()) > 0
            and (
                self.script.commit_connection < 0
                or self.script.commit_connection == index
            )
        ):
            session.status = UInt8(ord("I"))
            session.fail(out, self.script.commit_sqlstate, "scripted")
            return
        if sql.startswith("COMMIT") or sql.startswith("ROLLBACK"):
            # A COMMIT of a failed transaction rolls it back.
            var failed = session.status == UInt8(ord("E"))
            session.status = UInt8(ord("I"))
            _complete(
                out, "ROLLBACK" if failed or sql.startswith("ROLLBACK") else "COMMIT"
            )
            return
        for i in range(len(self.script.queries)):
            if self.script.queries[i].sql == sql:
                self._answer(session, self.script.queries[i], out)
                return
        for i in range(len(self.script.copies)):
            if self.script.copies[i].sql == sql:
                self._copy(session, self.script.copies[i], out)
                return
        for i in range(len(self.script.copy_ins)):
            if self.script.copy_ins[i].sql == sql:
                self._start_copy_in(session, i, out)
                return
        session.fail(out, "42601", "a statement the fake does not hold")

    def _start_copy_in(
        self, mut session: _Session, i: Int, mut out: List[UInt8]
    ):
        ref copy_in = self.script.copy_ins[i]
        if copy_in.refused:
            session.fail(out, copy_in.sqlstate, "scripted")
            return
        session.copy = i
        session.run = CopyInRun(copy_in)
        copy_in_response(out, copy_in.columns)

    def _copy_frame(
        mut self,
        index: Int,
        mut session: _Session,
        kind: UInt8,
        body: List[UInt8],
        mut out: List[UInt8],
    ):
        """One frontend message of a COPY in: the run answers it, the tuples
        it completed and a CopyFail are logged, and an ending is followed by
        ReadyForQuery."""
        var tuples = List[List[UInt8]]()
        var verdict = session.run.feed(kind, body, out, tuples)
        self._record_copy_frame(index, tuples, verdict == COPY_IN_CANCELLED)
        if verdict == COPY_IN_MORE:
            return
        session.copy = -1
        if verdict != COPY_IN_DONE:
            session.drop_copy = verdict == COPY_IN_FAILED
            if session.status == UInt8(ord("T")):
                session.status = UInt8(ord("E"))
        _ready(out, session.status)

    def _answer(
        self, mut session: _Session, query: FakePgQuery, mut out: List[UInt8]
    ):
        if query.kind == FAKE_PG_QUERY_ERROR:
            session.fail(out, query.text, "scripted")
            return
        if query.kind == FAKE_PG_QUERY_COMMAND:
            _complete(out, query.text)
            return
        var desc = List[UInt8]()
        _put_i16(desc, len(query.names))
        for name in query.names:
            _put_cstr(desc, name)
            _put_i32(desc, 0)  # table oid
            _put_i16(desc, 0)  # attribute number
            _put_i32(desc, 25)  # text
            _put_i16(desc, -1)  # type size
            _put_i32(desc, -1)  # type modifier
            _put_i16(desc, 0)  # text format
        _message(out, "T", desc)
        for r in range(query.row_count):
            var row = List[UInt8]()
            _put_i16(row, query.width)
            for c in range(query.width):
                ref cell = query.values[r * query.width + c]
                if cell:
                    _put_i32(row, len(cell.value().as_bytes()))
                    _put_text(row, cell.value())
                else:
                    _put_i32(row, -1)
            _message(out, "D", row)
        _complete(out, "SELECT " + String(query.row_count))

    def _copy(
        self, mut session: _Session, copy: FakePgCopy, mut out: List[UInt8]
    ):
        if len(copy.sqlstate.as_bytes()) > 0:
            session.fail(out, copy.sqlstate, "scripted")
            return
        var begin = List[UInt8]()
        begin.append(1)  # binary overall
        _put_i16(begin, copy.column_count)
        for _ in range(copy.column_count):
            _put_i16(begin, 1)
        _message(out, "H", begin)
        var header = List[UInt8]()
        _put_text(header, "PGCOPY\n")
        header.append(0xFF)
        _put_text(header, "\r\n")
        header.append(0)
        _put_i32(header, 0)  # flags
        _put_i32(header, 0)  # no header extension
        _message(out, "d", header)
        var at = 0
        while at < len(copy.tuples):
            var n = _i32(copy.tuples, at)
            var tuple = List[UInt8](capacity=n)
            for i in range(at + 4, at + 4 + n):
                tuple.append(copy.tuples[i])
            _message(out, "d", tuple)
            at += 4 + n
        var trailer = List[UInt8]()
        _put_i16(trailer, -1)
        _message(out, "d", trailer)
        _message(out, "c", List[UInt8]())
        _complete(out, "COPY " + String(copy.row_count))
