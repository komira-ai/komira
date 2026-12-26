# =============================================================================
# src/http_core/src/http_core/tls/server_tls.mojo — server TLS with an optional client
# certificate and a certificate that can be swapped
# =============================================================================
#
# `ServerTls` builds a server-mode `TlsConfig` from a certificate chain and key
# (PEM), the ALPN protocols and, when given, a client CA file (PEM):
#
#   * With a client CA file the server asks every client for a certificate,
#     which the client need not give (s2n's S2N_CERT_AUTH_OPTIONAL). One that
#     is given must chain to a certificate of the file, or the handshake fails.
#     The file's certificates are the whole trust store (the system roots a
#     fresh s2n config starts with are wiped). No host name is checked: s2n's
#     default check compares the client's certificate with the SNI the client
#     sent, which names the server, so every connection turns it off.
#   * `swap` builds a whole new config from the new pair, reading the CA file
#     again, and `connection()` uses it from then on. A connection made before
#     co-owns the config it was made with (`TlsConnection._config`), so it keeps
#     what it negotiated and that config is freed with the last such
#     connection. A swap that fails leaves the current config in place.
#
# `client_cert_chain(conn)` is the chain the client presented, leaf first, as
# DER, once the handshake has returned DONE: what a caller reads to decide
# which client it serves.
#
# The pointer-taking calls are in `ffi_client_auth.mojo`; this module handles
# no pointer itself: it passes the s2n handles (the `_raw` fields
# `s2n_shim.mojo` owns) by value to those synchronous calls.
# =============================================================================

from std.pathlib import Path

from http_core.tls.ffi import S2N_SUCCESS, _S2N_FFI_ORIGIN
from http_core.tls.ffi_client_auth import (
    _S2N_CERT_AUTH_OPTIONAL,
    _client_cert_chain_wire,
    _s2n_config_set_client_auth_type,
    _s2n_connection_set_verify_host_callback,
)
from http_core.tls.s2n_shim import (
    TlsConfig,
    TlsConnection,
    _null_ptr,
    last_s2n_errno,
    s2n_strerror_message,
)


comptime _MALFORMED_CHAIN = "client_cert_chain: the certificate list s2n returned is malformed"


struct ServerTls(Movable, Deinitable):
    """The TLS of a server listener: its certificate and key, its ALPN
    protocols and, optionally, the CA file its clients' certificates must
    chain to. `swap` replaces the certificate and key for the connections made
    after it.

    Not shared between threads: `swap` takes it mutably, and the caller swaps
    on the thread that calls `connection()`.
    """

    var _config: TlsConfig
    var _alpn: List[String]
    var _client_ca_file: Optional[String]

    def __init__(
        out self,
        cert_pem: String,
        key_pem: String,
        alpn: List[String],
        client_ca_file: Optional[String] = None,
    ) raises:
        """Serve the chain `cert_pem` with the key `key_pem` (PKCS#8 PEM),
        offering `alpn` (at least one protocol). With `client_ca_file`, ask
        clients for a certificate that chains to a certificate of that PEM
        file; a client may give none.

        Raises when s2n refuses the pair (a key that is not the certificate's
        among them) or the protocols, when the CA file cannot be read, or when
        it holds no certificate s2n accepts.
        """
        self._config = _server_config(cert_pem, key_pem, alpn, client_ca_file)
        self._alpn = alpn.copy()
        self._client_ca_file = client_ca_file.copy()

    def swap(mut self, cert_pem: String, key_pem: String) raises:
        """Serve `cert_pem` and `key_pem` from the next `connection()` on, with
        the same protocols and the CA file read again. Connections made before
        keep the pair they negotiated. On a raise nothing changes; the reasons
        are those of `__init__`.
        """
        var fresh = _server_config(cert_pem, key_pem, self._alpn, self._client_ca_file)
        self._config = fresh^

    def connection(self) raises -> TlsConnection:
        """A server-mode connection on the current pair; bind its fd and drive
        its handshake as for `TlsConnection(config)`."""
        var conn = TlsConnection(self._config)
        if self._client_ca_file:
            # SAFETY: `conn` owns the live s2n_connection_t behind `_raw` for
            # this whole call; the call is synchronous and, with a NULL
            # callback and data, stores no pointer.
            _require(
                _s2n_connection_set_verify_host_callback(
                    conn._handle[]._raw,
                    _null_ptr[NoneType, _S2N_FFI_ORIGIN](),
                    _null_ptr[NoneType, _S2N_FFI_ORIGIN](),
                ),
                "s2n_connection_set_verify_host_callback",
            )
        return conn^


def client_cert_chain(conn: TlsConnection) raises -> List[List[UInt8]]:
    """The certificates the client of the server-mode `conn` presented, leaf
    first, each as DER; empty when it presented none or the server asked for
    none.

    Read it only after `handshake()` returned DONE: s2n stores the chain when
    it receives it, before it verifies it, so earlier, or after a handshake
    that failed, it may hold a chain that did not verify.

    Raises only when the list s2n holds is malformed, which s2n's own parse of
    the handshake rules out.
    """
    # The handle `_raw` is passed by value to the synchronous read, which
    # copies the bytes out while `conn` is borrowed.
    var wire = _client_cert_chain_wire(conn._handle[]._raw)
    return _split_cert_list(Span(wire))


def _split_cert_list(wire: Span[UInt8, _]) raises -> List[List[UInt8]]:
    """The certificates of a TLS certificate list (RFC 5246 §7.4.2): each a
    3-byte big-endian length, then that many bytes of DER. Raises on a length
    cut short, a certificate cut short, or an empty certificate."""
    var out = List[List[UInt8]]()
    var pos = 0
    while pos < len(wire):
        if pos + 3 > len(wire):
            raise Error(_MALFORMED_CHAIN)
        var n = (Int(wire[pos]) << 16) | (Int(wire[pos + 1]) << 8) | Int(wire[pos + 2])
        pos += 3
        if n == 0 or pos + n > len(wire):
            raise Error(_MALFORMED_CHAIN)
        var cert = List[UInt8](capacity=n)
        for i in range(n):
            cert.append(wire[pos + i])
        out.append(cert^)
        pos += n
    return out^


def _server_config(
    cert_pem: String,
    key_pem: String,
    alpn: List[String],
    client_ca_file: Optional[String],
) raises -> TlsConfig:
    """A whole server config: the pair, the protocols and, with a CA file, its
    certificates as the trust store and client certificates optional."""
    var config = TlsConfig()
    config.load_cert(cert_pem, key_pem)
    config.set_alpn_protocols(alpn)
    if client_ca_file:
        var path = client_ca_file.value()
        var pem = _read_ca_file(path)
        config.wipe_trust()
        try:
            config.add_trust_pem(pem)
        except e:
            raise Error(
                "ServerTls: the client CA file holds no certificate s2n accepts: "
                + path + ": " + String(e)
            )
        # SAFETY: `config` owns the live s2n_config_t; synchronous call.
        _require(
            _s2n_config_set_client_auth_type(config._raw_config_ptr(), _S2N_CERT_AUTH_OPTIONAL),
            "s2n_config_set_client_auth_type",
        )
    return config^


def _read_ca_file(path: String) raises -> String:
    try:
        return Path(path).read_text()
    except e:
        raise Error("ServerTls: the client CA file cannot be read: " + path + ": " + String(e))


def _require(rc: Int32, call: StaticString) raises:
    """Raise when an s2n call that fails only on a NULL handle failed."""
    if rc != S2N_SUCCESS:
        raise Error("ServerTls: " + String(call) + " failed: " + s2n_strerror_message(last_s2n_errno()))  # cov: unreachable both calls fail only on a NULL handle, and the handles are live
