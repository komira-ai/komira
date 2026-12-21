"""db_postgres.wire: the TLS modes, the SSLRequest answer and the refusal of
MD5 and cleartext passwords, against a fake server.

A loopback TCP connection on a kernel-chosen port (port 0) carries the
handshake: the server end is an in-process s2n connection holding
http_core's throwaway leaf certificate (issued by a test root that no trust
store holds), the client end is the `PgTlsHandshake` under test, stepped in
turn with the server.

What each test holds:

  1. `verify-full`, the default mode, refuses the server's certificate by
     name: DATABASE_TLS_VERIFY_FAILED, with no `tls=` field.
  2. `require` completes the same handshake; the session it hands out
     carries a StartupMessage (with client_encoding UTF8) to the server, and
     the server's request for an MD5 password, read back over it, is refused
     by name with `method=md5 tls=require`.
  3. A request for a cleartext password is refused with
     `method=cleartext`; a request for SASL passes.
  4. A connection reset during the handshake is DATABASE_TRANSPORT, in
     either mode, never a verify failure.
  5. The SSLRequest answer: `S` goes on, `N` is DATABASE_TLS_REQUIRED.
  6. `pg_refuse_auth_method` passes SASL, AuthenticationOk and any message
     that is not an authentication request.
  7. `PgConfig` defaults to verify-full; its site names host, port and
     database and nothing else; the modes carry libpq's sslmode names.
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

from db_postgres.wire.connection import PgConnection, pg_refuse_auth_method
from db_postgres.wire.pg_config import PgConfig, PgSite, PgTlsMode
from db_postgres.wire.pg_tls import PgTlsHandshake, pg_ssl_reply_check
from db_postgres.wire.pgwire import BackendMessage, encode_startup, put_i32_be

comptime BRT = BlockingRuntime[NoopSink]
comptime LOC = "postgres://localhost:5432/crm"


# -----------------------------------------------------------------------------
# The rig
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


def _server_config() raises -> TlsConfig:
    var c = TlsConfig()
    c.load_cert(
        Path("src/http_core/tests/fixtures/tls/leaf_cert.pem").read_text(),
        Path("src/http_core/tests/fixtures/tls/leaf_key.pem").read_text(),
    )
    return c^


def _site(mode: PgTlsMode) -> PgSite:
    return PgSite.of(String("localhost"), UInt16(5432), String("crm"), mode)


def _step(mut hs: PgTlsHandshake, mut raised: String) -> UInt8:
    """One client round; a refusal lands in `raised`."""
    try:
        return hs.step()
    except e:
        raised = String(e)
        return TLS_OUTCOME_ERROR


def _drive(
    mut server: TlsConnection, mut hs: PgTlsHandshake, client_fd: Int32
) raises -> String:
    """Step server and client in turn until both finish (""), or the client
    raises (its message)."""
    var sv_done = False
    var cl_done = False
    for _ in range(256):
        var sv_wait = Int32(-1)
        var cl_wait = Int32(-1)
        if not sv_done:
            var o = server.handshake()
            sv_done = o == TLS_OUTCOME_DONE or o == TLS_OUTCOME_ERROR
            if o == TLS_OUTCOME_BLOCKED_ON_READ:
                sv_wait = server.fd()
        if not cl_done:
            var raised = String("")
            var o = _step(hs, raised)
            if o == TLS_OUTCOME_ERROR:
                return raised
            cl_done = o == TLS_OUTCOME_DONE
            if o == TLS_OUTCOME_BLOCKED_ON_READ:
                cl_wait = client_fd
        if sv_done and cl_done:
            return String("")
        if (sv_done or sv_wait >= 0) and (cl_done or cl_wait >= 0):
            _ = wait_readable(sv_wait, cl_wait, -1)
    return String("the handshake did not finish in 256 rounds")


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
    mut server: TlsConnection, server_fd: Int32, n: Int
) raises -> List[UInt8]:
    """What the client sent, read until there are at least `n` bytes: a
    record the client has written need not be readable on the server end yet
    when the client's call returns (on macOS loopback it can arrive a moment
    later). Read one round at a time with a wait on `server_fd` between
    rounds (at most 64 rounds)."""
    var out = _recv_all(server)
    for _ in range(64):
        if len(out) >= n:
            return out^
        _ = wait_readable(server_fd, Int32(-1), -1)
        for b in _recv_all(server):
            out.append(b)
    return out^


def _auth(sub: Int32, extra: Int) -> List[UInt8]:
    """An Authentication message with subcode `sub` and `extra` zero bytes
    after it (an MD5 request carries a 4-byte salt)."""
    var body = List[UInt8]()
    put_i32_be(body, sub)
    for _ in range(extra):
        body.append(0)
    var out = List[UInt8]()
    out.append(UInt8(ord("R")))
    put_i32_be(out, Int32(len(body) + 4))
    for b in body:
        out.append(b)
    return out^


def _startup_bytes() -> List[UInt8]:
    """The StartupMessage for user `app` and database `crm`, spelled out:
    length, protocol 3.0, then user, database and client_encoding UTF8."""
    var body = List[UInt8]()
    put_i32_be(body, Int32(196608))
    var kvs: List[String] = [
        "user", "app", "database", "crm", "client_encoding", "UTF8"
    ]
    for kv in kvs:
        for c in kv.as_bytes():
            body.append(c)
        body.append(0)
    body.append(0)
    var out = List[UInt8]()
    put_i32_be(out, Int32(len(body) + 4))
    for b in body:
        out.append(b)
    return out^


def _auth_msg(sub: Int32) -> BackendMessage:
    var body = List[UInt8]()
    put_i32_be(body, sub)
    return BackendMessage(UInt8(ord("R")), body^)


def _startup_refusal(mode: PgTlsMode, sub: Int32, extra: Int) raises -> String:
    """Run a `mode` handshake, send the StartupMessage over it, have the
    server ask for authentication subcode `sub`, and return what
    `pg_refuse_auth_method` raised on the request the connection read (""
    when it passed). Also checks the StartupMessage the server received.

    The steps are startup_and_auth's up to its refusal; startup_and_auth
    itself goes on to SCRAM, which a single-threaded fake server cannot
    answer."""
    tls_init()
    var fds = _tcp_pair()
    var server_config = _server_config()
    var server = TlsConnection(server_config)
    server.bind_fd(fds[0])
    var hs = PgTlsHandshake(_site(mode), String("localhost"), fds[1])
    var hs_raised = _drive(server, hs, fds[1])
    if len(hs_raised.as_bytes()) > 0:
        close_fd(fds[0])
        close_fd(fds[1])
        return "handshake: " + hs_raised
    var conn = PgConnection(hs^.into_stream(TcpStream(fds[1])), _site(mode))
    _send(server, _auth(sub, extra))
    var rt = BRT.new(NoopSink(_placeholder=UInt8(0)))
    var raised = String("")
    try:
        conn.send_bytes[BRT](
            rt.reactor(),
            Span[UInt8](encode_startup(String("app"), String("crm"))),
        )
        pg_refuse_auth_method(conn.read_message[BRT](rt.reactor()), conn.site())
    except e:
        raised = String(e)
    var want = _startup_bytes()
    var sent = _recv_at_least(server, fds[0], len(want))
    assert_equal(len(sent), len(want), "StartupMessage length")
    for i in range(len(want)):
        assert_equal(Int(sent[i]), Int(want[i]), "StartupMessage byte")
    conn.close()
    _ = rt^
    _ = server^
    _ = server_config^
    close_fd(fds[0])
    return raised


# -----------------------------------------------------------------------------
# Tests
# -----------------------------------------------------------------------------
def test_verify_full_refuses_an_untrusted_certificate() raises:
    tls_init()
    var fds = _tcp_pair()
    var server_config = _server_config()
    var server = TlsConnection(server_config)
    server.bind_fd(fds[0])
    var hs = PgTlsHandshake(
        _site(PgTlsMode.verify_full()), String("localhost"), fds[1]
    )
    assert_equal(
        _drive(server, hs, fds[1]),
        "DATABASE_TLS_VERIFY_FAILED: connect " + LOC,
    )
    _ = hs^
    _ = server^
    _ = server_config^
    close_fd(fds[0])
    close_fd(fds[1])
    print("  ok: verify-full refuses an untrusted certificate")


def test_require_connects_and_md5_is_refused() raises:
    assert_equal(
        _startup_refusal(PgTlsMode.require(), Int32(5), 4),
        "DATABASE_AUTH_METHOD_UNSUPPORTED: connect "
        + LOC
        + " method=md5 tls=require",
    )
    print("  ok: require connects; an MD5 request is refused by name")


def test_cleartext_is_refused_and_sasl_passes() raises:
    assert_equal(
        _startup_refusal(PgTlsMode.require(), Int32(3), 0),
        "DATABASE_AUTH_METHOD_UNSUPPORTED: connect "
        + LOC
        + " method=cleartext tls=require",
    )
    assert_equal(_startup_refusal(PgTlsMode.require(), Int32(10), 0), "")
    print("  ok: a cleartext request is refused by name; a SASL one passes")


def test_reset_during_handshake_is_a_transport_failure() raises:
    tls_init()
    for verify in range(2):
        var mode = PgTlsMode.verify_full() if verify == 1 else PgTlsMode.require()
        var fds = _tcp_pair()
        var hs = PgTlsHandshake(_site(mode), String(""), fds[1])
        var raised = String("")
        var first = _step(hs, raised)
        assert_equal(Int(first), Int(TLS_OUTCOME_BLOCKED_ON_READ), "hello sent")
        # The ClientHello is unread on the server's socket: closing it
        # resets the connection.
        close_fd(fds[0])
        _ = wait_readable(fds[1], Int32(-1), -1)
        var second = _step(hs, raised)
        assert_equal(Int(second), Int(TLS_OUTCOME_ERROR), "reset")
        var tls = String("") if verify == 1 else String(" tls=require")
        assert_equal(
            raised,
            "DATABASE_TRANSPORT: connect "
            + LOC
            + tls
            + ": the TLS handshake failed",
        )
        _ = hs^
        close_fd(fds[1])
    print("  ok: a reset during the handshake is DATABASE_TRANSPORT")


def test_ssl_request_answer() raises:
    pg_ssl_reply_check(UInt8(ord("S")), _site(PgTlsMode.verify_full()))
    var raised = String("")
    try:
        pg_ssl_reply_check(UInt8(ord("N")), _site(PgTlsMode.verify_full()))
    except e:
        raised = String(e)
    assert_equal(raised, "DATABASE_TLS_REQUIRED: connect " + LOC)
    raised = String("")
    try:
        pg_ssl_reply_check(UInt8(ord("N")), _site(PgTlsMode.require()))
    except e:
        raised = String(e)
    assert_equal(raised, "DATABASE_TLS_REQUIRED: connect " + LOC + " tls=require")
    print("  ok: S goes on to TLS; N is DATABASE_TLS_REQUIRED")


def test_refuse_auth_method_passes_the_rest() raises:
    var site = _site(PgTlsMode.verify_full())
    pg_refuse_auth_method(_auth_msg(Int32(10)), site)
    pg_refuse_auth_method(_auth_msg(Int32(0)), site)
    var not_auth = List[UInt8]()
    put_i32_be(not_auth, Int32(5))
    pg_refuse_auth_method(BackendMessage(UInt8(ord("S")), not_auth^), site)
    var raised = String("")
    try:
        pg_refuse_auth_method(_auth_msg(Int32(5)), site)
    except e:
        raised = String(e)
    assert_equal(
        raised, "DATABASE_AUTH_METHOD_UNSUPPORTED: connect " + LOC + " method=md5"
    )
    print("  ok: SASL, AuthenticationOk and other messages pass")


def test_config_defaults_and_mode_names() raises:
    var config = PgConfig(
        String("db.example.com"),
        UInt16(6432),
        String("app"),
        String("a password no message holds"),
        String("crm"),
    )
    assert_true(config.tls.verifies(), "verify-full by default")
    assert_equal(config.site().location, "postgres://db.example.com:6432/crm")
    assert_equal(config.tls.name(), "verify-full")
    config.tls = PgTlsMode.require()
    assert_false(config.site().tls.verifies(), "require does not verify")
    assert_equal(config.tls.name(), "require")
    print("  ok: PgConfig defaults to verify-full; mode names")


def main() raises:
    print("== db_postgres.wire TLS modes and authentication refusals ==")
    test_verify_full_refuses_an_untrusted_certificate()
    test_require_connects_and_md5_is_refused()
    test_cleartext_is_refused_and_sasl_passes()
    test_reset_during_handshake_is_a_transport_failure()
    test_ssl_request_answer()
    test_refuse_auth_method_passes_the_rest()
    test_config_defaults_and_mode_names()
    print("== PASSED ==")
