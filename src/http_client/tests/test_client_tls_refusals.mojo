# =============================================================================
# test_client_tls_refusals.mojo — what ClientTlsConnector, TlsTrust and
# JudgedAddressConnector refuse, with no server
# =============================================================================
#
# The cases:
#   * a trust file that cannot be read, or that holds no certificate, is
#     refused naming the file;
#   * a client certificate or key file that cannot be read, that is not a
#     regular file (a directory here), that is larger than its cap (64 KiB,
#     16 KiB), or a certificate and key that do not go together, are refused when the connector is made, naming the files and
#     never their bytes;
#   * a dial with no host pushed is refused before the underlying connector
#     is asked to connect: there would be no name to verify the server
#     against;
#   * the host pushed reaches the underlying connector; the connector is
#     TLS and its transport kind is the underlying one's;
#   * the handshake deadline is set, a non-positive one leaves it, and it is
#     kept when a new identity is read;
#   * the layer under the TLS handshake never dials;
#   * a judged address that is not IPv4 is refused; the judged connector
#     dials through its inner connector, forwards the host, gives its
#     address back, and asks the client for no lookup.
# =============================================================================

from std.os import remove
from std.pathlib import Path
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.runtime import PerCoreAsyncRuntime
from http_client.client_tls import (
    ClientIdentity,
    ClientTlsConnector,
    TlsTrust,
    _HandOver,
)
from http_client.judged_address import JudgedAddressConnector
from http_core.tls import tls_init
from http_core.transport.io_stream import TRANSPORT_KIND_KERNEL_TCP
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from net.dns import IpAddr
from runtime_paths import test_tmpdir


comptime _RT = PerCoreAsyncRuntime[NoopSink]
comptime _FIXTURES = "src/http_core/tests/fixtures/tls/"


def _fixture(name: String) raises -> String:
    return Path(_FIXTURES + name).read_text()


def _scratch(name: String) raises -> String:
    return test_tmpdir() + "/" + name


def _reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_linux():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)
    return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)


def _root_trust() raises -> TlsTrust:
    return TlsTrust.from_pem_file(_FIXTURES + "root_ca.pem")


def _made_with(cert: String, key: String) raises -> String:
    """The message making a connector with the identity `cert`, `key`
    raised, or "" when it was made."""
    try:
        var c = ClientTlsConnector[ScriptedConnector](
            ScriptedConnector(),
            _root_trust(),
            Optional[ClientIdentity](ClientIdentity(cert.copy(), key.copy())),
        )
        _ = c^
    except e:
        return String(e)
    return String("")


def test_a_trust_file_that_cannot_be_read_is_refused() raises:
    var path = _scratch("k31_no_such_ca.pem")
    var message = String()
    try:
        _ = TlsTrust.from_pem_file(path)
    except e:
        message = String(e)
    assert_true(
        message.startswith("TlsTrust: " + path + " cannot be read: "), message
    )


def test_a_trust_file_with_no_certificate_is_refused() raises:
    tls_init()
    var path = _scratch("k31_not_a_ca.pem")
    Path(path).write_text(_fixture("client_key.pem"))
    var message = String()
    try:
        _ = TlsTrust.from_pem_file(path)
    except e:
        message = String(e)
    remove(path)
    assert_equal(message, "TlsTrust: " + path + ": no certificate found")


def test_identity_files_are_refused_by_name_when_the_connector_is_made() raises:
    tls_init()
    var cert = _scratch("k31_id_cert.pem")
    var key = _scratch("k31_id_key.pem")
    var missing = _scratch("k31_id_missing.pem")
    Path(cert).write_text(_fixture("client_cert.pem"))
    Path(key).write_text(_fixture("client_key.pem"))
    assert_equal(_made_with(cert, key), "")

    var no_cert = _made_with(missing, key)
    assert_true(
        no_cert.startswith("ClientIdentity: " + missing + " cannot be read: "),
        no_cert,
    )
    var no_key = _made_with(cert, missing)
    assert_true(
        no_key.startswith("ClientIdentity: " + missing + " cannot be read: "),
        no_key,
    )

    var directory = test_tmpdir()
    assert_equal(
        _made_with(directory, key),
        "ClientIdentity: " + directory + " is not a regular file",
    )
    assert_equal(
        _made_with(cert, directory),
        "ClientIdentity: " + directory + " is not a regular file",
    )

    var big = _scratch("k31_id_big.pem")
    Path(big).write_text(String("x") * (64 * 1024 + 1))
    assert_equal(
        _made_with(big, key),
        "ClientIdentity: " + big + " is larger than 65536 bytes",
    )
    Path(big).write_text(String("x") * (16 * 1024 + 1))
    assert_equal(
        _made_with(cert, big),
        "ClientIdentity: " + big + " is larger than 16384 bytes",
    )

    Path(key).write_text(_fixture("other_client_key.pem"))
    var mismatched = _made_with(cert, key)
    assert_true(
        mismatched.startswith(
            "ClientIdentity: " + cert + " and " + key
            + " do not hold a certificate and the key that goes with it: "
        ),
        mismatched,
    )
    # The refusal names the files and never holds their bytes.
    assert_true(mismatched.find("PRIVATE KEY").or_else(-1) < 0, mismatched)
    remove(cert)
    remove(key)
    remove(big)


def test_a_dial_with_no_host_is_refused_before_the_underlying_connect() raises:
    tls_init()
    var reactor = _reactor()
    var c = ClientTlsConnector[ScriptedConnector](
        ScriptedConnector.with_stream(ScriptedStream()), _root_trust()
    )
    var message = String()
    try:
        var stream = c.connect[_RT](reactor, UInt32(0), UInt16(443))
        _ = stream^
    except e:
        message = String(e)
    assert_equal(
        message,
        "ClientTlsConnector: refusing to dial with no server name to verify;"
        " HttpClient pushes the URL's host with set_dial_host",
    )
    assert_equal(c._underlying.connect_call_count(), 0)


def test_the_host_reaches_the_underlying_connector() raises:
    tls_init()
    var c = ClientTlsConnector[ScriptedConnector](
        ScriptedConnector(), _root_trust(), alpn_h2=True
    )
    c.set_dial_host("api.example")
    assert_equal(c._underlying.dial_hosts_len(), 1)
    assert_equal(c._underlying.dial_host_at(0), "api.example")
    assert_true(c.is_tls())
    assert_equal(c.transport_kind(), TRANSPORT_KIND_KERNEL_TCP)


def test_the_handshake_deadline_is_kept_across_a_new_identity() raises:
    tls_init()
    var cert = _scratch("k31_dl_cert.pem")
    var key = _scratch("k31_dl_key.pem")
    Path(cert).write_text(_fixture("client_cert.pem"))
    Path(key).write_text(_fixture("client_key.pem"))
    var c = ClientTlsConnector[ScriptedConnector](
        ScriptedConnector(),
        _root_trust(),
        Optional[ClientIdentity](ClientIdentity(cert.copy(), key.copy())),
    )
    assert_equal(c.handshake_deadline_us(), Int64(30_000_000))
    c.set_handshake_deadline_us(Int64(2_000_000))
    c.set_handshake_deadline_us(Int64(0))
    assert_equal(c.handshake_deadline_us(), Int64(2_000_000))
    Path(cert).write_text(_fixture("other_client_cert.pem"))
    Path(key).write_text(_fixture("other_client_key.pem"))
    c.set_dial_host("api.example")
    assert_equal(c.handshake_deadline_us(), Int64(2_000_000))
    remove(cert)
    remove(key)


def test_the_layer_under_the_handshake_never_dials() raises:
    var reactor = _reactor()
    var layer = _HandOver[ScriptedStream]()
    layer.set_dial_host("api.example")
    assert_false(layer.is_tls())
    assert_equal(layer.transport_kind(), TRANSPORT_KIND_KERNEL_TCP)
    var message = String()
    try:
        var stream = layer.connect[_RT](reactor, UInt32(0), UInt16(443))
        _ = stream^
    except e:
        message = String(e)
    assert_equal(message, "ClientTlsConnector: the TLS layer does not dial")


def test_a_judged_address_that_is_not_ipv4_is_refused() raises:
    var message = String()
    try:
        var c = JudgedAddressConnector[ScriptedConnector](
            ScriptedConnector(), IpAddr(family=Int32(10), v4_be=UInt32(0))
        )
        _ = c^
    except e:
        message = String(e)
    assert_equal(
        message,
        "JudgedAddressConnector: only an IPv4 address can be dialled; the"
        " address has family 10",
    )


def test_the_judged_connector_dials_through_its_inner_one() raises:
    var reactor = _reactor()
    var judged = IpAddr(family=Int32(2), v4_be=UInt32(0x0302000A))
    var c = JudgedAddressConnector[ScriptedConnector](
        ScriptedConnector.with_stream(ScriptedStream()), judged
    )
    assert_true(c.ignores_dial_address())
    assert_equal(c.judged_address().v4_be, UInt32(0x0302000A))
    assert_false(c.is_tls())
    assert_equal(c.transport_kind(), TRANSPORT_KIND_KERNEL_TCP)
    c.set_dial_host("hooks.example")
    assert_equal(c.inner().dial_host_at(0), "hooks.example")
    var stream = c.connect[_RT](reactor, UInt32(0), UInt16(443))
    _ = stream^
    assert_equal(c.inner().connect_call_count(), 1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
