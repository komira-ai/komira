"""db_postgres.wire: `sslmode` `verify-ca` and `verify-full` with a root
certificate file, against a fake server.

A loopback TCP connection on a kernel-chosen port (port 0) carries the
handshake: the server end is an in-process s2n connection holding
http_core's throwaway leaf certificate (issued by http_core's test root,
naming `localhost` and 127.0.0.1), the client end is the `PgTlsHandshake`
under test, stepped in turn with the server. The "other CA" is
http_core's self-signed smoke certificate, which did not issue the leaf.

What each test holds:

  1. A server certificate from another CA is refused under `verify-ca`:
     DATABASE_TLS_VERIFY_FAILED, with no `tls=` field.
  2. `verify-ca` with the root that issued the certificate accepts it for a
     host it does not name: the chain is checked, the name is not.
  3. `verify-full` with the same root file refuses that host
     (DATABASE_TLS_VERIFY_FAILED) and accepts `localhost`, which the
     certificate names: the root file replaces the trust store and the name
     is still checked.
  4. A root file that cannot be read, or that holds no certificate, is
     refused by name before any handshake byte is sent, in either mode.
  5. The modes: `verify-ca` and `verify-full` check the chain, only
     `verify-full` checks the name; each names its root file (none for the
     platform's store and for `require`) and carries libpq's sslmode name.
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

from db_postgres.wire.pg_config import PgSite, PgTlsMode
from db_postgres.wire.pg_tls import PgTlsHandshake

comptime BRT = BlockingRuntime[NoopSink]
comptime LOC = "postgres://localhost:5432/crm"
comptime FIXTURES = "src/http_core/tests/fixtures/"
comptime ROOT = "src/http_core/tests/fixtures/tls/root_ca.pem"
comptime OTHER_CA = "src/http_core/tests/fixtures/smoke_cert.pem"
# A host the leaf certificate does not name.
comptime ELSEWHERE = "db.elsewhere.test"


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


def _site(mode: PgTlsMode) -> PgSite:
    return PgSite.of(String("localhost"), UInt16(5432), String("crm"), mode)


def _step(mut hs: PgTlsHandshake, mut raised: String) -> UInt8:
    """One client round; a refusal lands in `raised`."""
    try:
        return hs.step()
    except e:
        raised = String(e)
        return TLS_OUTCOME_ERROR


def _handshake(mode: PgTlsMode, server_name: String) raises -> String:
    """Run a `mode` handshake that sends `server_name` against the leaf
    server: "" when both sides finished, else what the client raised
    (building the handshake included)."""
    tls_init()
    var fds = _tcp_pair()
    var server_config = TlsConfig()
    server_config.load_cert(
        Path(String(FIXTURES) + "tls/leaf_cert.pem").read_text(),
        Path(String(FIXTURES) + "tls/leaf_key.pem").read_text(),
    )
    var server = TlsConnection(server_config)
    server.bind_fd(fds[0])
    var result = String("the handshake did not finish in 256 rounds")
    try:
        var hs = PgTlsHandshake(_site(mode), server_name, fds[1])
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
                    result = raised
                    break
                cl_done = o == TLS_OUTCOME_DONE
                if o == TLS_OUTCOME_BLOCKED_ON_READ:
                    cl_wait = fds[1]
            if sv_done and cl_done:
                result = String("")
                break
            if (sv_done or sv_wait >= 0) and (cl_done or cl_wait >= 0):
                _ = wait_readable(sv_wait, cl_wait, -1)
        _ = hs^
    except e:
        result = String(e)
    _ = server^
    _ = server_config^
    close_fd(fds[0])
    close_fd(fds[1])
    return result


# -----------------------------------------------------------------------------
# Tests
# -----------------------------------------------------------------------------
def test_verify_ca_refuses_a_certificate_from_another_ca() raises:
    assert_equal(
        _handshake(PgTlsMode.verify_ca(String(OTHER_CA)), String("localhost")),
        String("DATABASE_TLS_VERIFY_FAILED: connect ") + LOC,
    )


def test_verify_ca_accepts_its_ca_for_any_host() raises:
    assert_equal(
        _handshake(PgTlsMode.verify_ca(String(ROOT)), String(ELSEWHERE)),
        String(""),
        "the chain is trusted; the name is not checked",
    )


def test_verify_full_with_a_root_file_checks_the_name() raises:
    assert_equal(
        _handshake(PgTlsMode.verify_full(String(ROOT)), String(ELSEWHERE)),
        String("DATABASE_TLS_VERIFY_FAILED: connect ") + LOC,
        "a host the certificate does not name",
    )
    assert_equal(
        _handshake(PgTlsMode.verify_full(String(ROOT)), String("localhost")),
        String(""),
        "the host the certificate names",
    )
    assert_equal(
        _handshake(PgTlsMode.verify_full(String(OTHER_CA)), String("localhost")),
        String("DATABASE_TLS_VERIFY_FAILED: connect ") + LOC,
        "the root file replaces the trust store",
    )


def test_an_unusable_root_file_is_refused() raises:
    var missing = String("src/db_postgres/tests/no_such_root.pem")
    var head = String("DATABASE_TLS_VERIFY_FAILED: connect ") + LOC
    assert_equal(
        _handshake(PgTlsMode.verify_ca(missing), String("localhost")),
        head + ": the root certificate file cannot be read: " + missing,
    )
    var key = String(FIXTURES) + "tls/leaf_key.pem"
    assert_equal(
        _handshake(PgTlsMode.verify_full(key), String("localhost")),
        head + ": the root certificate file holds no certificate: " + key,
    )


def test_the_modes() raises:
    var ca = PgTlsMode.verify_ca(String(ROOT))
    assert_true(ca.verifies(), "verify-ca checks the chain")
    assert_false(ca.checks_host_name(), "verify-ca does not check the name")
    assert_equal(ca.root_file().value(), String(ROOT), "its root file")
    assert_equal(ca.name(), String("verify-ca"))
    var full = PgTlsMode.verify_full(String(ROOT))
    assert_true(full.verifies() and full.checks_host_name(), "verify-full")
    assert_equal(full.root_file().value(), String(ROOT), "its root file")
    assert_equal(full.name(), String("verify-full"))
    assert_false(Bool(PgTlsMode.verify_full().root_file()), "platform store")
    var req = PgTlsMode.require()
    assert_false(req.verifies() or req.checks_host_name(), "require")
    assert_false(Bool(req.root_file()), "require names no root file")
    assert_equal(req.name(), String("require"))
    assert_equal(
        _site(ca).message(String("DATABASE_TRANSPORT"), String("connect")),
        String("DATABASE_TRANSPORT: connect ") + LOC,
        "a verify-ca message carries no tls= field",
    )


def main() raises:
    test_verify_ca_refuses_a_certificate_from_another_ca()
    test_verify_ca_accepts_its_ca_for_any_host()
    test_verify_full_with_a_root_file_checks_the_name()
    test_an_unusable_root_file_is_refused()
    test_the_modes()
    print("test_pg_tls_verify_ca: 5 passed")
