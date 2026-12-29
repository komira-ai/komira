# =============================================================================
# src/http_client/client_tls.mojo — TLS with a given trust and a client
# certificate read again before each request
# =============================================================================
#
# A host that talks to its own servers trusts exactly one CA, or a fixed set
# of public roots, and proves who it is with a client certificate that
# another program renews by replacing the files in place.
#
#   * `TlsTrust` is what the client trusts: the certificates of one given
#     PEM file (`from_pem_file`) and no others, or komira's bundled roots
#     (`bundled`, `crypto.cert.mozilla_root_ders`). Neither reads the host's
#     own trust store, so trust does not depend on the machine or its
#     environment.
#   * `ClientIdentity` names the certificate (PEM chain, leaf first) and key
#     (PEM, PKCS#8) files, at most 64 KiB and 16 KiB.
#   * `ClientTlsConnector[U]` dials through `U` and runs the TLS handshake
#     with that trust, verifying the server's certificate against the host
#     the client pushed with `set_dial_host`, and presenting the identity
#     when it has one. The files are read when it is made (a pair that
#     cannot be read or does not go together raises then) and read again on
#     every `set_dial_host`, which `HttpClient` calls at the start of each
#     request. When the bytes changed, the next handshake presents the new
#     pair; when they cannot be read, or the new certificate and key do not
#     go together (a renewal caught between its two renames), the pair in
#     use is kept.
#
# A connection already open keeps the certificate it was opened with: TLS
# fixes the client's identity at the handshake. `HttpClient.send` dials for
# each request; a pooled path uses the new pair from its next new connection.
# No session ticket is looked up or stored, so a later handshake never
# resumes a session made under an earlier identity.
# =============================================================================

from std.os import stat
from std.pathlib import Path

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from crypto.cert import mozilla_root_ders
from encoding import pem_encode
from http_core.tls.s2n_shim import TlsConfig
from http_core.transport.io_stream import (
    Connector,
    IoStream,
    TRANSPORT_KIND_KERNEL_TCP,
)

from http_client.pool import VERIFY_PEER
from http_client.tls_connector import (
    TlsClientStream,
    TlsConnector,
    default_client_tls_config,
)


comptime _MAX_CERT_FILE = 64 * 1024
comptime _MAX_KEY_FILE = 16 * 1024


struct TlsTrust(Copyable, Movable):
    """The certificates a client trusts: one given PEM file's, or komira's
    bundled roots. Never the host's trust store."""

    var _pem: String

    def __init__(out self, *, var pem: String):
        self._pem = pem^

    @staticmethod
    def bundled() raises -> TlsTrust:
        """Trust komira's bundled public roots and nothing else."""
        var ders = mozilla_root_ders()
        var pem = String()
        for i in range(len(ders)):
            pem += pem_encode("CERTIFICATE", Span(ders[i]))
        return TlsTrust(pem=pem^)

    @staticmethod
    def from_pem_file(path: String) raises -> TlsTrust:
        """Trust the certificates in the PEM file at `path` and no others.
        Raises, naming the path, when it cannot be read or holds no
        certificate."""
        var pem: String
        try:
            pem = Path(path).read_text()
        except e:
            raise Error("TlsTrust: " + path + " cannot be read: " + String(e))
        if "-----BEGIN CERTIFICATE-----" not in pem:
            raise Error("TlsTrust: " + path + ": no certificate found")
        return TlsTrust(pem=pem^)

    def _apply(self, mut config: TlsConfig) raises:
        """Make these certificates the whole trust store of `config`."""
        config.wipe_trust()
        config.add_trust_pem(self._pem)


@fieldwise_init
struct ClientIdentity(Copyable, Movable):
    """The files of a client certificate: `cert_path` holds the PEM chain,
    leaf first; `key_path` the PEM private key. Neither has to exist until a
    connector reads them."""

    var cert_path: String
    var key_path: String


comptime _S_IFMT = 0o170000
comptime _S_IFREG = 0o100000


def _read_capped(path: String, cap: Int) raises -> String:
    """The text of the file at `path`, refused when it cannot be read, is not
    a regular file, or is larger than `cap` bytes. The kind and size are
    checked before a byte is read, so a device or a pipe is never read. The
    messages name the file, never its bytes."""
    var why = String("")
    var text = String("")
    try:
        var st = stat(path)
        if Int(st.st_mode) & _S_IFMT != _S_IFREG:
            why = String(" is not a regular file")
        elif Int(st.st_size) > cap:
            why = " is larger than " + String(cap) + " bytes"
        else:
            text = Path(path).read_text()
    except e:
        raise Error("ClientIdentity: " + path + " cannot be read: " + String(e))
    if why:
        raise Error("ClientIdentity: " + path + why)
    return text^


struct _HandOver[S: IoStream & Movable & Deinitable](
    Connector, Movable, Deinitable
):
    """The connector under `ClientTlsConnector`'s TLS layer. That layer is
    only ever handed a connected stream (`TlsConnector.upgrade`), so it
    never dials, and this connector refuses to."""

    comptime Stream = Self.S

    var _placeholder: UInt8

    def __init__(out self):
        self._placeholder = UInt8(0)

    def connect[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        ip_be: UInt32,
        port: UInt16,
    ) raises -> Self.S:
        raise Error("ClientTlsConnector: the TLS layer does not dial")

    def transport_kind(self) -> UInt8:
        return TRANSPORT_KIND_KERNEL_TCP

    def is_tls(self) -> Bool:
        return False

    def set_dial_host(mut self, var host: String):
        pass


def _tls_layer[S: IoStream & Movable & Deinitable](
    trust: TlsTrust,
    identity: Optional[ClientIdentity],
    cert_pem: String,
    key_pem: String,
    alpn_h2: Bool,
) raises -> TlsConnector[_HandOver[S]]:
    """A TLS layer that trusts `trust`, verifies the server, offers h2 when
    `alpn_h2`, and presents `cert_pem` with `key_pem` when there is an
    identity (whose paths the refusal names)."""
    var config = default_client_tls_config(alpn_h2)
    trust._apply(config)
    if identity:
        try:
            config.load_cert(cert_pem, key_pem)
        except e:
            raise Error(
                "ClientIdentity: " + identity.value().cert_path + " and "
                + identity.value().key_path
                + " do not hold a certificate and the key that goes with it: "
                + String(e)
            )
    return TlsConnector[_HandOver[S]](config^, _HandOver[S](), VERIFY_PEER)


struct ClientTlsConnector[U: Connector](Connector, Movable, Deinitable):
    """A TLS connector with a given trust and an optional client identity
    read again before each request. See the module header."""

    comptime Stream = TlsClientStream[Self.U.Stream]

    var _underlying: Self.U
    var _tls: TlsConnector[_HandOver[Self.U.Stream]]
    var _trust: TlsTrust
    var _identity: Optional[ClientIdentity]
    var _cert_pem: String
    var _key_pem: String
    var _alpn_h2: Bool
    var _server_name: String

    def __init__(
        out self,
        var underlying: Self.U,
        var trust: TlsTrust,
        identity: Optional[ClientIdentity] = None,
        alpn_h2: Bool = False,
    ) raises:
        """A connector that dials through `underlying` and trusts `trust`.
        With an `identity`, reads its files now and raises, naming them,
        when they cannot be read, are too large, or do not hold a
        certificate and the key that goes with it."""
        var cert_pem = String()
        var key_pem = String()
        if identity:
            cert_pem = _read_capped(identity.value().cert_path, _MAX_CERT_FILE)
            key_pem = _read_capped(identity.value().key_path, _MAX_KEY_FILE)
        self._tls = _tls_layer[Self.U.Stream](
            trust, identity, cert_pem, key_pem, alpn_h2
        )
        self._underlying = underlying^
        self._trust = trust^
        self._identity = identity.copy()
        self._cert_pem = cert_pem^
        self._key_pem = key_pem^
        self._alpn_h2 = alpn_h2
        self._server_name = String("")

    def _reread(mut self):
        """Read the identity's files again; when their bytes changed and
        they go together, the next handshake presents them. Any failure
        keeps the pair in use."""
        if not self._identity:
            return
        try:
            var cert = _read_capped(
                self._identity.value().cert_path, _MAX_CERT_FILE
            )
            var key = _read_capped(self._identity.value().key_path, _MAX_KEY_FILE)
            if cert == self._cert_pem and key == self._key_pem:
                return
            var tls = _tls_layer[Self.U.Stream](
                self._trust, self._identity, cert, key, self._alpn_h2
            )
            tls.set_handshake_deadline_us(self._tls.handshake_deadline_us())
            self._tls = tls^
            self._cert_pem = cert^
            self._key_pem = key^
        except:
            pass

    def set_dial_host(mut self, var host: String):
        """The per-request push: read the identity again, then take `host`
        as the name to send in SNI and to verify the server's certificate
        against. Forwarded to the underlying connector."""
        self._reread()
        self._underlying.set_dial_host(host.copy())
        self._tls.set_dial_host(host.copy())
        self._server_name = host^

    def set_handshake_deadline_us(mut self, deadline_us: Int64):
        """The wall-clock budget of each handshake, in microseconds, with
        `TlsConnector.set_handshake_deadline_us`'s rule (a non-positive or
        too large value leaves it unchanged). Kept across a new identity."""
        self._tls.set_handshake_deadline_us(deadline_us)

    def handshake_deadline_us(self) -> Int64:
        """The wall-clock budget of each handshake, in microseconds."""
        return self._tls.handshake_deadline_us()

    def connect[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        ip_be: UInt32,
        port: UInt16,
    ) raises -> Self.Stream:
        """Dial through the underlying connector, then run the handshake on
        the connection. Refused before any dial when no host was pushed:
        there would be no name to verify the server against."""
        if self._server_name.byte_length() == 0:
            raise Error(
                "ClientTlsConnector: refusing to dial with no server name to"
                " verify; HttpClient pushes the URL's host with set_dial_host"
            )
        var plain = self._underlying.connect[RT](reactor, ip_be, port)
        return self._tls.upgrade[RT](reactor, plain^)

    def transport_kind(self) -> UInt8:
        return self._underlying.transport_kind()

    def is_tls(self) -> Bool:
        return True
