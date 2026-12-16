"""db_postgres.wire: sessions without TLS, under `PgTlsMode.disable()` and
`PgTlsMode.prefer()`, against a fake server.

The fake server is a forked child process listening on a loopback port the
kernel chose (port 0). It answers what a Postgres server answers: SSLRequest
(when it is sent) with the byte the test names, then the StartupMessage,
SCRAM-SHA-256 (checking the client's proof against the password, and
signing with the server key), the startup's tail with a BackendKeyData, and
one simple query. The parent runs the real `PgConnection.connect` against
it; the child's exit status says what it saw, one code per expectation.

What each test holds:

  1. `disable` opens a session without TLS: the first bytes on the socket
     are the StartupMessage (no SSLRequest), SCRAM completes in plaintext,
     a statement answers, and the BackendKeyData is kept.
  2. `prefer` falls back to plaintext when the server answers SSLRequest
     with `N`: SSLRequest is sent first, then the session opens in
     plaintext on the same socket.
  3. `prefer` takes TLS when the server answers `S`: the session opens over
     TLS (the child refuses a plaintext StartupMessage), with a certificate
     no trust store holds, as libpq's `prefer` does not check it.
  4. `prefer` does not fall back to plaintext when the handshake after `S`
     fails: the connect raises DATABASE_TRANSPORT naming `tls=prefer`, and
     no StartupMessage is sent.
  5. Under `require`, a server's `N` is still refused
     (DATABASE_TLS_REQUIRED) and nothing follows on the socket; under
     `prefer`, an answer that is neither `S` nor `N` is refused the same
     way.
  5b. A server that goes wrong in plaintext is refused, each by its message,
     and the client sends nothing after: no answer to SSLRequest, an
     ErrorResponse or AuthenticationOk in place of SASL, a SASLFinal in
     place of SASLContinue, a nonce not built on the client's, a SASLFinal
     without v= or with a signature the password does not give, no
     AuthenticationOk after it, and AuthenticationOk or SASL in its place.
  6. The modes' names and predicates, and the `tls=<mode>` part of a
     message: `disable` and `prefer` name themselves, `require` keeps
     `tls=require`, the verify modes add nothing; `pg_ssl_reply_check` lets
     `N` through only under `prefer` and `disable`.
  7. A plaintext `PgReactorStream` moves bytes as they are: what it sends
     arrives unchanged, what the peer sends is received, an empty socket is
     PENDING on read, the peer's close is EOF, and nothing is ever buffered
     in the stream.
  8. A plaintext send far larger than the socket's buffers (shrunk to 4 KiB)
     finishes once the peer reads, waiting on the reactor whenever the
     socket is full: every byte arrives in order.
  9. A plaintext stream whose connection the peer reset raises a socket
     error, naming the errno, on receive and then on send.
"""

from std.ffi import external_call
from std.pathlib import Path
from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.socket_io import try_io_read, try_io_write
from async_rt.reactor.socket_setup import (
    close_fd,
    set_so_rcvbuf,
    set_so_sndbuf,
    wait_readable,
)
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.tcp_stream import TcpListener, TcpStream
from encoding import base64_decode, base64_encode
from http_core.tls import (
    TLS_OUTCOME_BLOCKED_ON_READ,
    TLS_OUTCOME_DONE,
    TLS_OUTCOME_ERROR,
    TlsConfig,
    TlsConnection,
    tls_init,
)

from db_postgres.wire.connection import PgConnection
from db_postgres.wire.pg_config import PgConfig, PgSite, PgTlsMode
from db_postgres.wire.pg_tls import (
    PG_RECV_DONE,
    PG_RECV_EOF,
    PG_RECV_PENDING,
    PgReactorStream,
    pg_ssl_reply_check,
)
from db_postgres.wire.pgwire import encode_ssl_request, encode_startup, put_i32_be
from db_postgres.wire.scram import compute_scram_client, scram_field

comptime BRT = BlockingRuntime[NoopSink]

comptime _HOST = "localhost"
comptime _USER = "app"
comptime _PASSWORD = "the password the fake server checks"
comptime _DATABASE = "crm"
comptime _SQL = "UPDATE jobs SET state = 'done'"
comptime _SALT_B64 = "c2FsdC1vZi10aGUtZmFrZQ=="  # "salt-of-the-fake"
comptime _ITERATIONS = 4096
comptime _BACKEND_PID: Int32 = 4242

# What the fake server does with the connection's first bytes.
comptime _EXPECT_STARTUP: UInt8 = 0  # no SSLRequest is expected
comptime _ANSWER_N = UInt8(ord("N"))
comptime _ANSWER_S = UInt8(ord("S"))
comptime _ANSWER_E = UInt8(ord("E"))
comptime _ANSWER_S_THEN_ALERT: UInt8 = 1  # `S`, then a TLS fatal alert
comptime _ANSWER_N_THEN_END: UInt8 = 2  # `N`, and the client must close
comptime _CLOSE_AT_SSL_REQUEST: UInt8 = 3  # read SSLRequest, answer nothing

# Where the fake server's startup goes wrong, if anywhere. After the fault
# the client must close the connection without sending more.
comptime _FAULT_NONE: UInt8 = 0
comptime _FAULT_ERROR: UInt8 = 1  # an ErrorResponse after the StartupMessage
comptime _FAULT_OK_FIRST: UInt8 = 2  # AuthenticationOk in place of SASL
comptime _FAULT_WRONG_CONTINUE: UInt8 = 3  # SASLFinal in place of SASLContinue
comptime _FAULT_FOREIGN_NONCE: UInt8 = 4  # a nonce not built on the client's
comptime _FAULT_NO_V: UInt8 = 5  # a SASLFinal with no v=
comptime _FAULT_BAD_SIGNATURE: UInt8 = 6  # a v= the password does not give
comptime _FAULT_NO_OK: UInt8 = 7  # SASLContinue in place of AuthenticationOk
comptime _FAULT_SKIP_FINAL: UInt8 = 8  # AuthenticationOk in place of SASLFinal
comptime _FAULT_WRONG_FINAL: UInt8 = 9  # SASL in place of SASLFinal

# The fake server's exit codes.
comptime _OK: Int32 = 0
comptime _GOT_SSL_REQUEST: Int32 = 10  # SSLRequest where none was expected
comptime _NO_SSL_REQUEST: Int32 = 11  # other bytes where SSLRequest was expected
comptime _BAD_STARTUP: Int32 = 12  # the StartupMessage differs
comptime _BAD_SASL: Int32 = 13  # the SASL messages are not SCRAM-SHA-256's
comptime _BAD_PROOF: Int32 = 14  # the client's proof does not match the password
comptime _BAD_QUERY: Int32 = 15  # the statement differs
comptime _SENT_AFTER_REFUSAL: Int32 = 16  # bytes after an answer the client refuses
comptime _TLS_FAILED: Int32 = 17  # the server's TLS handshake failed
comptime _BAD_BYTES: Int32 = 18  # the bytes of the plain send test differ
comptime _RAISED: Int32 = 99


# -----------------------------------------------------------------------------
# Processes
# -----------------------------------------------------------------------------
def _fork() raises -> Int32:
    """libc fork(), after flushing stdio so the child does not print the
    parent's buffered lines again. 0 in the child, its pid in the parent."""
    _ = external_call["fflush", Int32](Int(0))
    var pid = external_call["fork", Int32]()
    if pid < 0:
        raise Error("fork failed")
    return pid


def _exit_child(code: Int32):
    """libc _exit(): the child leaves without running the parent's
    destructors or at-exit handlers."""
    external_call["_exit", NoneType](code)


def _child_status(pid: Int32) raises -> Int32:
    """The exit code of the child `pid`, once it has ended; -1 when it did
    not exit normally."""
    var status = List[Int32](length=1, fill=Int32(0))
    # SAFETY: `status` holds one Int32 and outlives the call; waitpid
    # writes the status word there and keeps no pointer.
    var r = external_call["waitpid", Int32](pid, status.unsafe_ptr(), Int32(0))
    if r != pid:
        raise Error("waitpid failed")
    var st = Int(status[0])
    if (st & 0x7F) != 0:
        return Int32(-1)
    return Int32((st >> 8) & 0xFF)


# -----------------------------------------------------------------------------
# The fake server's socket, plaintext or (after `S`) TLS
# -----------------------------------------------------------------------------
struct _Wire(Movable):
    """The server end of one connection. `tls` is set once the server has
    answered `S` and finished its handshake."""

    var fd: Int32
    var config: Optional[TlsConfig]
    var tls: Optional[TlsConnection]

    def __init__(out self, fd: Int32):
        self.fd = fd
        self.config = Optional[TlsConfig]()
        self.tls = Optional[TlsConnection]()

    def start_tls(mut self, cert: String, key: String) raises -> Bool:
        """The server's TLS handshake with http_core's throwaway leaf; False
        when it fails."""
        var config = TlsConfig()
        config.load_cert(cert, key)
        var conn = TlsConnection(config)
        conn.bind_fd(self.fd)
        for _ in range(256):
            var o = conn.handshake()
            if o == TLS_OUTCOME_DONE:
                self.config = Optional[TlsConfig](config^)
                self.tls = Optional[TlsConnection](conn^)
                return True
            if o == TLS_OUTCOME_ERROR:
                return False
            if o == TLS_OUTCOME_BLOCKED_ON_READ:
                _ = wait_readable(self.fd, Int32(-1), -1)
        return False

    def read_some(mut self, max_bytes: Int) raises -> List[UInt8]:
        """Up to `max_bytes` bytes, waiting for the first; empty at the end
        of the stream (or a reset)."""
        var scratch = Array[UInt8, 16384](fill=0)
        var cap = max_bytes if max_bytes < 16384 else 16384
        var out = List[UInt8]()
        for _ in range(1_000_000):
            var got = 0
            if self.tls:
                var res = self.tls.value().recv_into_span(
                    Span[UInt8](scratch)[0:cap]
                )
                if res[0] == TLS_OUTCOME_ERROR:
                    return out^
                if res[0] != TLS_OUTCOME_DONE:
                    _ = wait_readable(self.fd, Int32(-1), -1)
                    continue
                got = res[1]
            else:
                var r = try_io_read(self.fd, Span[UInt8](scratch)[0:cap])
                if r.is_error():
                    return out^
                if r.is_would_block():
                    _ = wait_readable(self.fd, Int32(-1), -1)
                    continue
                got = Int(r.value())
            for i in range(got):
                out.append(scratch[i])
            return out^
        raise Error("read_some: no progress")

    def read_exact(mut self, n: Int) raises -> List[UInt8]:
        """Exactly `n` bytes; raises at the end of the stream before them."""
        var out = List[UInt8]()
        while len(out) < n:
            var part = self.read_some(n - len(out))
            if len(part) == 0:
                raise Error("end of stream")
            out.extend(part^)
        return out^

    def at_end(mut self) raises -> Bool:
        """Whether the client closed the connection without sending more."""
        return len(self.read_some(16384)) == 0

    def send(mut self, data: List[UInt8]) raises:
        var off = 0
        for _ in range(1_000_000):
            if off == len(data):
                return
            if self.tls:
                var res = self.tls.value().send(Span[UInt8](data)[off:])
                if res[0] == TLS_OUTCOME_ERROR:
                    raise Error("server TLS send failed")
                if res[1] > 0:
                    off += res[1]
            else:
                var r = try_io_write(self.fd, Span[UInt8](data)[off:])
                if r.is_error():
                    raise Error("server send failed")
                if r.is_ready():
                    off += Int(r.value())
        raise Error("server send did not finish")

    def read_message(mut self, want: UInt8) raises -> List[UInt8]:
        """The body of the next frontend message; raises unless its type is
        `want`."""
        var head = self.read_exact(5)
        if head[0] != want:
            raise Error("unexpected message type")
        return self.read_exact(_be32(head, 1) - 4)


def _be32(b: List[UInt8], off: Int) -> Int:
    return (
        (Int(b[off]) << 24)
        | (Int(b[off + 1]) << 16)
        | (Int(b[off + 2]) << 8)
        | Int(b[off + 3])
    )


def _same(a: List[UInt8], b: List[UInt8]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def _holds(b: List[UInt8], part: List[UInt8]) -> Bool:
    """Whether `part` occurs in `b`."""
    for i in range(len(b) - len(part) + 1):
        var hit = True
        for j in range(len(part)):
            if b[i + j] != part[j]:
                hit = False
                break
        if hit:
            return True
    return False


def _user_param() -> List[UInt8]:
    """The StartupMessage's `user` parameter, as it crosses in plaintext."""
    var out = _bytes("user")
    out.append(0)
    out.extend(_bytes(_USER))
    out.append(0)
    return out^


def _text(b: List[UInt8], start: Int, end: Int) -> String:
    var s = String("")
    for i in range(start, end):
        s += chr(Int(b[i]))
    return s^


def _bytes(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    for c in s.as_bytes():
        out.append(c)
    return out^


def _backend(t: String, body: List[UInt8]) -> List[UInt8]:
    var out = List[UInt8]()
    out.append(t.as_bytes()[0])
    put_i32_be(out, Int32(len(body) + 4))
    out.extend(Span[UInt8](body))
    return out^


def _auth(code: Int32, payload: String) -> List[UInt8]:
    var body = List[UInt8]()
    put_i32_be(body, code)
    body.extend(_bytes(payload))
    return _backend("R", body)


# -----------------------------------------------------------------------------
# The fake server's script
# -----------------------------------------------------------------------------
def _closed_after_fault(mut wire: _Wire) raises -> Int32:
    """What a fault ends with: the client closes without sending more."""
    return _OK if wire.at_end() else _SENT_AFTER_REFUSAL


def _serve_session(mut wire: _Wire, fault: UInt8) raises -> Int32:
    """From the StartupMessage to one statement's answer, then the client's
    close; or, with a `fault`, to the fault and the client's close."""
    var head = wire.read_exact(4)
    var startup = head.copy()
    startup.extend(wire.read_exact(_be32(head, 0) - 4))
    if _same(startup, encode_ssl_request()):
        return _GOT_SSL_REQUEST
    if not _same(startup, encode_startup(String(_USER), String(_DATABASE))):
        return _BAD_STARTUP
    if fault == _FAULT_ERROR:
        var fields = List[UInt8]()
        fields.extend(_bytes("SFATAL"))
        fields.append(0)
        fields.extend(_bytes("C28000"))
        fields.append(0)
        fields.extend(_bytes("Mpassword authentication failed"))
        fields.append(0)
        fields.append(0)
        wire.send(_backend("E", fields))
        return _closed_after_fault(wire)
    if fault == _FAULT_OK_FIRST:
        wire.send(_auth(Int32(0), String("")))
        return _closed_after_fault(wire)

    # AuthenticationSASL, offering SCRAM-SHA-256.
    var sasl = List[UInt8]()
    put_i32_be(sasl, Int32(10))
    sasl.extend(_bytes("SCRAM-SHA-256"))
    sasl.append(0)
    sasl.append(0)
    wire.send(_backend("R", sasl))

    # SASLInitialResponse: the mechanism, then the client-first message.
    var initial = wire.read_message(UInt8(ord("p")))
    var nul = 0
    while nul < len(initial) and initial[nul] != 0:
        nul += 1
    if _text(initial, 0, nul) != "SCRAM-SHA-256" or len(initial) < nul + 8:
        return _BAD_SASL
    if _text(initial, nul + 5, nul + 8) != "n,,":
        return _BAD_SASL
    var first_bare = _text(initial, nul + 8, len(initial))
    var client_nonce = scram_field(first_bare, String("r="))
    if fault == _FAULT_FOREIGN_NONCE:
        client_nonce = String("not-the-clients")
    var server_first = (
        String("r=")
        + client_nonce
        + "fake-server-nonce,s="
        + _SALT_B64
        + ",i="
        + String(_ITERATIONS)
    )
    if fault == _FAULT_WRONG_CONTINUE:
        wire.send(_auth(Int32(12), String("v=AAAA")))
        return _closed_after_fault(wire)
    wire.send(_auth(Int32(11), server_first))
    if fault == _FAULT_FOREIGN_NONCE:
        return _closed_after_fault(wire)

    # SASLResponse: the client-final message and its proof.
    var response = wire.read_message(UInt8(ord("p")))
    var client_final = _text(response, 0, len(response))
    var without_proof = String("c=biws,r=") + scram_field(
        client_final, String("r=")
    )
    var proof = scram_field(client_final, String("p="))
    if client_final != without_proof + ",p=" + proof:
        return _BAD_SASL
    var salt = base64_decode(String(_SALT_B64))
    var expected = compute_scram_client(
        String(_PASSWORD),
        Span[UInt8](salt),
        _ITERATIONS,
        first_bare + "," + server_first + "," + without_proof,
    )
    if expected.client_proof_b64 != proof:
        return _BAD_PROOF
    if fault == _FAULT_SKIP_FINAL:
        wire.send(_auth(Int32(0), String("")))
        return _closed_after_fault(wire)
    if fault == _FAULT_WRONG_FINAL:
        wire.send(_auth(Int32(10), String("SCRAM-SHA-256")))
        return _closed_after_fault(wire)
    if fault == _FAULT_NO_V:
        wire.send(_auth(Int32(12), String("x=1")))
        return _closed_after_fault(wire)
    if fault == _FAULT_BAD_SIGNATURE:
        var zeros = List[UInt8](length=32, fill=0)
        wire.send(_auth(Int32(12), String("v=") + base64_encode(Span[UInt8](zeros))))
        return _closed_after_fault(wire)
    if fault == _FAULT_NO_OK:
        var wrong = _auth(
            Int32(12),
            String("v=") + base64_encode(Span[UInt8](expected.server_signature)),
        )
        wrong.extend(_auth(Int32(11), String("r=again")))
        wire.send(wrong)
        return _closed_after_fault(wire)
    var tail = _auth(
        Int32(12),
        String("v=") + base64_encode(Span[UInt8](expected.server_signature)),
    )
    tail.extend(_auth(Int32(0), String("")))
    var key = List[UInt8]()
    put_i32_be(key, _BACKEND_PID)
    put_i32_be(key, Int32(77))
    tail.extend(_backend("K", key))
    tail.extend(_backend("Z", _bytes("I")))
    wire.send(tail)

    # One simple query, answered with its command tag.
    var query = wire.read_message(UInt8(ord("Q")))
    if _text(query, 0, len(query) - 1) != _SQL:
        return _BAD_QUERY
    var done = _bytes("UPDATE 7")
    done.append(0)
    var answer = _backend("C", done)
    answer.extend(_backend("Z", _bytes("I")))
    wire.send(answer)
    _ = wire.at_end()
    return _OK


def _serve(
    listener_fd: Int32, first: UInt8, fault: UInt8, cert: String, key: String
) -> Int32:
    """The child's whole run: accept one connection and answer it."""
    try:
        _ = wait_readable(listener_fd, Int32(-1), -1)
        var listener = TcpListener(listener_fd)
        var accepted = listener.try_accept()
        if not accepted.is_ready():
            return _RAISED
        var wire = _Wire(Int32(Int(accepted.value())))
        if first == _EXPECT_STARTUP:
            return _serve_session(wire, fault)
        if not _same(wire.read_exact(8), encode_ssl_request()):
            return _NO_SSL_REQUEST
        if first == _CLOSE_AT_SSL_REQUEST:
            return _OK
        if first == _ANSWER_S_THEN_ALERT:
            # `S`, then a TLS fatal alert (handshake_failure) where the
            # ServerHello belongs: the client's handshake fails at once.
            var alert: List[UInt8] = [
                UInt8(ord("S")), 0x15, 0x03, 0x03, 0x00, 0x02, 0x02, 0x28
            ]
            wire.send(alert)
            # The client's TLS records (a ClientHello first), then its
            # close. A plaintext StartupMessage, whose user parameter would
            # show, ends the run at once, so the client is not left waiting.
            var sent = List[UInt8]()
            for _ in range(1_000_000):
                var part = wire.read_some(16384)
                if len(part) == 0:
                    break
                sent.extend(part^)
                if sent[0] != 0x16 or _holds(sent, _user_param()):
                    return _SENT_AFTER_REFUSAL
            if len(sent) == 0:
                return _SENT_AFTER_REFUSAL
            return _OK
        var answer = List[UInt8]()
        answer.append(_ANSWER_N if first == _ANSWER_N_THEN_END else first)
        wire.send(answer)
        if first == _ANSWER_S:
            if not wire.start_tls(cert, key):
                return _TLS_FAILED
            return _serve_session(wire, fault)
        if first == _ANSWER_N:
            return _serve_session(wire, fault)
        return _OK if wire.at_end() else _SENT_AFTER_REFUSAL
    except e:
        print("  fake server raised:", e, flush=True)
        return _RAISED


struct _FakeServer(Movable):
    """A forked fake server on a loopback port the kernel chose."""

    var pid: Int32
    var port: UInt16
    var listener: TcpListener

    def __init__(out self, first: UInt8, fault: UInt8 = _FAULT_NONE) raises:
        tls_init()
        var cert = Path("src/http_core/tests/fixtures/tls/leaf_cert.pem").read_text()
        var key = Path("src/http_core/tests/fixtures/tls/leaf_key.pem").read_text()
        self.listener = TcpListener.bind_loopback(port=UInt16(0), backlog=Int32(1))
        self.port = self.listener.local_port()
        self.pid = _fork()
        if self.pid == 0:
            _exit_child(_serve(self.listener.fd(), first, fault, cert, key))

    def finish(var self) raises -> Int32:
        """The child's exit code, once it has ended. A connection is dialled
        and dropped first, so a child still waiting to accept (the client
        never dialled) reads its end and exits instead of waiting on."""
        var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        try:
            var nudge = TcpStream.connect_loopback[NoopSink](reactor, self.port)
            _ = nudge^
        except:
            pass  # the child has accepted and ended; nothing waits on a dial
        _ = rt^
        var code = _child_status(self.pid)
        _ = self^
        return code


def _config(port: UInt16, mode: PgTlsMode) -> PgConfig:
    var config = PgConfig(
        String(_HOST), port, String(_USER), String(_PASSWORD), String(_DATABASE)
    )
    config.tls = mode.copy()
    return config^


def _location(port: UInt16) -> String:
    return String("postgres://") + _HOST + ":" + String(Int(port)) + "/" + _DATABASE


def _open_session(mode: PgTlsMode, first: UInt8) raises:
    """Open a session in `mode` against a fake server that answers `first`,
    run one statement, close; the fake server must have seen every step."""
    var server = _FakeServer(first)
    var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var raised = String("")
    var affected = UInt64(0)
    var pid = Int32(0)
    var after_close = String("")
    try:
        var conn = PgConnection.connect[BRT](reactor, _config(server.port, mode))
        affected = conn.execute[BRT](reactor, String(_SQL))
        pid = conn.cancel_key().value().pid
        conn.close()
        try:
            _ = conn.execute[BRT](reactor, String(_SQL))
        except e:
            after_close = String(e)
    except e:
        raised = String(e)
    var code = server^.finish()
    assert_equal(code, _OK, "fake server exit code (" + raised + ")")
    assert_equal(raised, "")
    assert_equal(affected, UInt64(7))
    assert_equal(pid, _BACKEND_PID)
    assert_equal(after_close, "PgConnection.execute: connection is closed")
    _ = rt^


def _refused(
    mode: PgTlsMode, first: UInt8, fault: UInt8 = _FAULT_NONE
) raises -> String:
    """What connecting in `mode` raises against a fake server that answers
    `first` (and goes wrong at `fault`); the fake server must have seen
    nothing after its answer or its fault."""
    var server = _FakeServer(first, fault)
    var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var raised = String("")
    try:
        var conn = PgConnection.connect[BRT](reactor, _config(server.port, mode))
        conn.close()
    except e:
        raised = String(e)
    var port = server.port
    var code = server^.finish()
    assert_equal(code, _OK, "fake server exit code (" + raised + ")")
    _ = rt^
    return raised.replace(_location(port), "LOC")


# -----------------------------------------------------------------------------
# 1-5. Sessions against the fake server
# -----------------------------------------------------------------------------
def test_disable_opens_a_session_without_tls() raises:
    _open_session(PgTlsMode.disable(), _EXPECT_STARTUP)
    print("  ok: disable opens a session with no SSLRequest and no TLS")


def test_prefer_falls_back_to_plaintext_when_the_server_answers_n() raises:
    _open_session(PgTlsMode.prefer(), _ANSWER_N)
    print("  ok: prefer goes on in plaintext after the server's N")


def test_prefer_takes_tls_when_the_server_answers_s() raises:
    _open_session(PgTlsMode.prefer(), _ANSWER_S)
    print("  ok: prefer opens the session over TLS after the server's S")


def test_prefer_does_not_fall_back_when_the_handshake_fails() raises:
    assert_equal(
        _refused(PgTlsMode.prefer(), _ANSWER_S_THEN_ALERT),
        "DATABASE_TRANSPORT: connect LOC tls=prefer: the TLS handshake failed",
    )
    print("  ok: a failed handshake after S is not retried in plaintext")


def test_an_answer_the_mode_refuses_ends_the_connection() raises:
    assert_equal(
        _refused(PgTlsMode.require(), _ANSWER_N_THEN_END),
        "DATABASE_TLS_REQUIRED: connect LOC tls=require",
    )
    assert_equal(
        _refused(PgTlsMode.prefer(), _ANSWER_E),
        "DATABASE_TLS_REQUIRED: connect LOC tls=prefer",
    )
    print("  ok: require refuses N; prefer refuses an answer other than S or N")


def test_a_server_that_goes_wrong_ends_the_connection() raises:
    var plain = PgTlsMode.disable()
    assert_equal(
        _refused(PgTlsMode.prefer(), _CLOSE_AT_SSL_REQUEST),
        "pg_tls: reading SSLRequest reply returned 0",
    )
    assert_equal(
        _refused(plain.copy(), _EXPECT_STARTUP, _FAULT_ERROR),
        "PgError[FATAL 28000]: password authentication failed",
    )
    assert_equal(
        _refused(plain.copy(), _EXPECT_STARTUP, _FAULT_OK_FIRST),
        "expected AuthenticationSASL, got auth subcode 0",
    )
    assert_equal(
        _refused(plain.copy(), _EXPECT_STARTUP, _FAULT_WRONG_CONTINUE),
        "expected SASLContinue, got auth subcode 12",
    )
    assert_equal(
        _refused(plain.copy(), _EXPECT_STARTUP, _FAULT_FOREIGN_NONCE),
        "SCRAM: server nonce does not start with client nonce (possible MITM)",
    )
    assert_equal(
        _refused(plain.copy(), _EXPECT_STARTUP, _FAULT_NO_V),
        "SCRAM: server-final missing v= (got 'x=1')",
    )
    assert_equal(
        _refused(plain.copy(), _EXPECT_STARTUP, _FAULT_BAD_SIGNATURE),
        "SCRAM: server signature verification FAILED — rejecting connection"
        + " (server impersonation?)",
    )
    assert_equal(
        _refused(plain.copy(), _EXPECT_STARTUP, _FAULT_NO_OK),
        "expected AuthenticationOk, got subcode 11",
    )
    assert_equal(
        _refused(plain.copy(), _EXPECT_STARTUP, _FAULT_SKIP_FINAL),
        "SCRAM: server skipped AuthenticationSASLFinal (no v= to verify)"
        + " — rejecting",
    )
    assert_equal(
        _refused(plain.copy(), _EXPECT_STARTUP, _FAULT_WRONG_FINAL),
        "expected SASLFinal, got auth subcode 10",
    )
    print("  ok: each startup fault in plaintext is refused and ends the connection")


# -----------------------------------------------------------------------------
# 6. Modes, names and messages
# -----------------------------------------------------------------------------
def test_mode_names_predicates_and_messages() raises:
    var disable = PgTlsMode.disable()
    var prefer = PgTlsMode.prefer()
    var require = PgTlsMode.require()
    var full = PgTlsMode.verify_full()
    var ca = PgTlsMode.verify_ca(String("roots.pem"))
    assert_equal(disable.name(), "disable")
    assert_equal(prefer.name(), "prefer")
    assert_false(disable.verifies(), "disable does not verify")
    assert_false(prefer.verifies(), "prefer does not verify")
    assert_false(disable.asks_for_tls(), "disable sends no SSLRequest")
    assert_true(prefer.asks_for_tls(), "prefer sends SSLRequest")
    assert_true(require.asks_for_tls(), "require sends SSLRequest")
    assert_true(full.asks_for_tls(), "verify-full sends SSLRequest")
    assert_true(disable.takes_plaintext(), "disable is plaintext")
    assert_true(prefer.takes_plaintext(), "prefer may be plaintext")
    assert_false(require.takes_plaintext(), "require never is")
    assert_false(full.takes_plaintext(), "verify-full never is")
    assert_false(ca.takes_plaintext(), "verify-ca never is")
    assert_false(Bool(prefer.root_file()), "prefer names no root file")

    var loc = String("postgres://db.example.com:5432/crm")
    assert_equal(
        PgSite(loc.copy(), disable).message("DATABASE_TRANSPORT", "query"),
        "DATABASE_TRANSPORT: query " + loc + " tls=disable",
    )
    assert_equal(
        PgSite(loc.copy(), prefer).message("DATABASE_TRANSPORT", "query"),
        "DATABASE_TRANSPORT: query " + loc + " tls=prefer",
    )
    assert_equal(
        PgSite(loc.copy(), require).message("DATABASE_TRANSPORT", "query"),
        "DATABASE_TRANSPORT: query " + loc + " tls=require",
    )
    assert_equal(
        PgSite(loc.copy(), full).message("DATABASE_TRANSPORT", "query"),
        "DATABASE_TRANSPORT: query " + loc,
    )

    # N goes on only under the modes that take plaintext.
    pg_ssl_reply_check(UInt8(ord("N")), PgSite(loc.copy(), prefer))
    pg_ssl_reply_check(UInt8(ord("N")), PgSite(loc.copy(), disable))
    pg_ssl_reply_check(UInt8(ord("S")), PgSite(loc.copy(), prefer))
    var raised = String("")
    try:
        pg_ssl_reply_check(UInt8(ord("N")), PgSite(loc.copy(), ca))
    except e:
        raised = String(e)
    assert_equal(raised, "DATABASE_TLS_REQUIRED: connect " + loc)
    print("  ok: mode names, predicates, tls=<mode> and the N rule")


# -----------------------------------------------------------------------------
# 7-9. The plaintext stream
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


def test_plain_stream_moves_bytes_as_they_are() raises:
    var fds = _tcp_pair()
    var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var stream = PgReactorStream(plain=TcpStream(fds[1]))
    assert_false(stream.has_buffered(), "a plain stream buffers nothing")
    assert_equal(stream.fd(), fds[1])

    # What it sends arrives unchanged.
    var hello = _bytes("hello, server")
    stream.send_all[BRT](reactor, Span[UInt8](hello))
    var server = _Wire(fds[0])
    assert_true(_same(server.read_exact(len(hello)), hello), "sent bytes")

    # An empty socket is PENDING, on read.
    var into = List[UInt8]()
    var res = stream.try_recv_some[BRT](reactor, into, 64)
    assert_equal(Int(res[0]), Int(PG_RECV_PENDING))
    assert_equal(Int(res[2]), Int(TLS_OUTCOME_BLOCKED_ON_READ))
    assert_equal(len(into), 0)

    # What the peer sends is received.
    server.send(_bytes("reply"))
    _ = wait_readable(fds[1], Int32(-1), -1)
    res = stream.try_recv_some[BRT](reactor, into, 64)
    assert_equal(Int(res[0]), Int(PG_RECV_DONE))
    assert_true(_same(into, _bytes("reply")), "received bytes")
    server.send(_bytes("more"))
    assert_equal(stream.recv_some[BRT](reactor, into, 64), 4)
    assert_true(_same(into, _bytes("replymore")), "appended bytes")
    assert_false(stream.has_buffered(), "still nothing buffered")

    # The peer's close is EOF; close() leaves the fd to the drop.
    close_fd(fds[0])
    _ = wait_readable(fds[1], Int32(-1), -1)
    res = stream.try_recv_some[BRT](reactor, into, 64)
    assert_equal(Int(res[0]), Int(PG_RECV_EOF))
    assert_equal(stream.recv_some[BRT](reactor, into, 64), 0)
    stream.close()
    _ = stream^
    _ = rt^
    print("  ok: a plain stream sends, receives, waits and ends as the socket does")


def test_plain_send_parks_until_the_peer_reads() raises:
    var fds = _tcp_pair()
    set_so_sndbuf(fds[1], Int32(4096))
    set_so_rcvbuf(fds[0], Int32(4096))
    var data = List[UInt8](capacity=1 << 20)
    for i in range(1 << 20):
        data.append(UInt8(i % 251))
    var pid = _fork()
    if pid == 0:
        close_fd(fds[1])
        var code = _BAD_BYTES
        try:
            var wire = _Wire(fds[0])
            if _same(wire.read_exact(len(data)), data):
                code = _OK
        except:
            code = _RAISED
        _exit_child(code)
    close_fd(fds[0])
    var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var stream = PgReactorStream(plain=TcpStream(fds[1]))
    stream.send_all[BRT](reactor, Span[UInt8](data))
    _ = stream^
    _ = rt^
    assert_equal(_child_status(pid), _OK)
    print("  ok: a send past the socket's buffers parks and finishes in order")


def test_plain_stream_on_a_reset_socket_raises_the_errno() raises:
    var fds = _tcp_pair()
    var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var stream = PgReactorStream(plain=TcpStream(fds[1]))
    # The peer closes with a byte it never read: the kernel resets the
    # connection instead of ending it.
    stream.send_all[BRT](reactor, Span[UInt8](_bytes("x")))
    _ = wait_readable(fds[0], Int32(-1), -1)  # the byte has arrived
    close_fd(fds[0])
    _ = wait_readable(fds[1], Int32(-1), -1)
    var raised = String("")
    var into = List[UInt8]()
    try:
        _ = stream.try_recv_some[BRT](reactor, into, 64)
    except e:
        raised = String(e)
    assert_true(
        raised.startswith("pg_tls.try_recv_some: socket error (errno="), raised
    )
    assert_equal(len(into), 0)
    raised = String("")
    try:
        stream.send_all[BRT](reactor, Span[UInt8](_bytes("y")))
    except e:
        raised = String(e)
    assert_true(raised.startswith("pg_tls.send_all: socket error (errno="), raised)
    _ = stream^
    _ = rt^
    print("  ok: a reset on a plain stream is a socket error naming its errno")


def main() raises:
    print("== db_postgres.wire sessions without TLS ==")
    test_disable_opens_a_session_without_tls()
    test_prefer_falls_back_to_plaintext_when_the_server_answers_n()
    test_prefer_takes_tls_when_the_server_answers_s()
    test_prefer_does_not_fall_back_when_the_handshake_fails()
    test_an_answer_the_mode_refuses_ends_the_connection()
    test_a_server_that_goes_wrong_ends_the_connection()
    test_mode_names_predicates_and_messages()
    test_plain_stream_moves_bytes_as_they_are()
    test_plain_send_parks_until_the_peer_reads()
    test_plain_stream_on_a_reset_socket_raises_the_errno()
    print("== PASSED ==")
