# =============================================================================
# src/http_core/src/http_core/tls/client_peer_chain.mojo — the certificate chain a server
# presented, read by its client
# =============================================================================
#
# `server_cert_chain(conn)` is the chain the server of the client-mode `conn`
# sent, leaf first, each certificate as DER, once `handshake()` has returned
# DONE. It is the chain as sent: on a connection that verifies, it is not the
# chain the client built to a root it trusts (a root the server did not send
# is not in it).
#
# `UnverifiedChainProbe` is a client-mode connection that verifies nothing
# and can send no application data: it runs a handshake only so that its caller can read
# the chain and close. A caller that pins a CA by hash and does not trust it
# yet probes, checks the hash of the certificate the chain ends in, and then
# opens a new connection that trusts that CA (`TlsConfig.add_trust_pem`) and
# verifies. The probe offers TLS 1.2 and TLS 1.3 and no ALPN protocol.
#
# s2n-tls's own call, s2n_connection_get_peer_cert_chain, gives the chain its
# validator built, and only after it verified, so neither the probe nor the
# as-sent chain can use it. The certificates come from
# `native/komira_http_core_peer_chain.c`, which reads the list s2n parses the
# server's certificates into, in the order the server sent them; s2n keeps
# at most seven (its default maximum chain depth): a connection that
# verifies fails a longer chain, and the probe reads its first seven.
#
# FFI-BOUNDARY: `komira_http_core_peer_cert_chain_wire` takes the
# s2n_connection_t that `s2n_shim.mojo`'s `_S2nConnectionHandle` owns and
# frees, and a buffer `_peer_chain_wire` owns; it reads the one, writes the
# other, keeps neither, and allocates nothing the caller frees.
# =============================================================================

from std.ffi import external_call

from http_core.tls.ffi import S2nBytePtr, S2nOpaquePtr, _S2N_FFI_ORIGIN
from http_core.tls.s2n_shim import TlsConfig, TlsConnection, _null_ptr
from http_core.tls.server_tls import _split_cert_list


# The error of `server_cert_chain` on a connection whose handshake has not
# completed: not started, still running, or failed.
comptime SERVER_CERT_CHAIN_BEFORE_HANDSHAKE = "server_cert_chain: the handshake has not returned DONE"

# The error of `server_cert_chain` on a server-mode connection.
comptime SERVER_CERT_CHAIN_SERVER_MODE = "server_cert_chain: a server-mode connection; client_cert_chain reads the chain its client presented"

# The return of komira_http_core_peer_cert_chain_wire for a server-mode
# connection (the other negative return is -1).
comptime _WIRE_SERVER_MODE: Int64 = -2


def _komira_http_core_peer_cert_chain_wire(
    conn: S2nOpaquePtr, buf: S2nBytePtr, buf_cap: UInt64
) -> Int64:
    """`int64_t komira_http_core_peer_cert_chain_wire(struct s2n_connection
    *conn, uint8_t *out, uint64_t out_cap)`: the length of the server's
    certificates as a TLS certificate list, written to `buf` when `buf_cap`
    is at least that; -2 for a server-mode connection, -1 for a NULL one or
    a certificate that cannot be encoded."""
    # SAFETY: synchronous; `conn` is a live connection the caller holds and
    # `buf` addresses `buf_cap` writable bytes (or is NULL with `buf_cap` 0).
    # The C keeps neither pointer (FFI-BOUNDARY above).
    return external_call["komira_http_core_peer_cert_chain_wire", Int64](
        conn, buf, buf_cap
    )


def _wire_len(rc: Int64) raises -> Int:
    """The length a call of komira_http_core_peer_cert_chain_wire returned,
    or its refusal."""
    if rc == _WIRE_SERVER_MODE:
        raise Error(SERVER_CERT_CHAIN_SERVER_MODE)
    if rc < 0:  # cov: unreachable the connection is live, and aws-lc re-encodes any certificate it parsed
        raise Error("server_cert_chain: a certificate s2n holds cannot be encoded")  # cov: unreachable the connection is live, and aws-lc re-encodes any certificate it parsed
    return Int(rc)


def _peer_chain_wire(conn: S2nOpaquePtr) raises -> List[UInt8]:
    """The certificates the server of `conn` sent, as a TLS certificate list;
    empty when s2n holds none."""
    var total = _wire_len(
        _komira_http_core_peer_cert_chain_wire(conn, _null_ptr[UInt8, _S2N_FFI_ORIGIN](), 0)
    )
    var wire = List[UInt8](length=total, fill=UInt8(0))
    # SAFETY: `wire` owns `total` bytes for the whole synchronous call, which
    # writes at most `total` of them and keeps no pointer. The immutable origin
    # is the FFI carrier's (`_S2N_FFI_ORIGIN`), as for `TlsConnection.recv`'s
    # buffer; `wire` is read only after the call.
    var buf = wire.unsafe_ptr().unsafe_mut_cast[False]().unsafe_origin_cast[_S2N_FFI_ORIGIN]()
    _ = _wire_len(_komira_http_core_peer_cert_chain_wire(conn, buf, UInt64(total)))
    return wire^


def server_cert_chain(conn: TlsConnection) raises -> List[List[UInt8]]:
    """The certificates the server of the client-mode `conn` sent, leaf
    first, each as DER, in the order it sent them.

    Read it once `handshake()` has returned DONE; no application data need
    have been sent. On a connection that verifies, these are the certificates it
    verified, as the server sent them (a root of the trust store the server
    did not send is not among them).

    Raises `SERVER_CERT_CHAIN_BEFORE_HANDSHAKE` when the handshake has not
    returned DONE (a handshake that failed never does), and
    `SERVER_CERT_CHAIN_SERVER_MODE` on a server-mode connection.
    """
    if not conn._handshake_done:
        raise Error(SERVER_CERT_CHAIN_BEFORE_HANDSHAKE)
    # The handle `_raw` is passed by value to the synchronous reads, which
    # copy the certificates out while `conn` is borrowed.
    var wire = _peer_chain_wire(conn._handle[]._raw)
    return _split_cert_list(Span(wire))


struct UnverifiedChainProbe(Movable, Deinitable):
    """A client-mode TLS connection that verifies nothing and can send no
    application data: its handshake is run only to read the chain the server
    presents (`server_cert_chain`).

    It checks no certificate and no host name, so the chain it reads is
    whatever the peer sent: trust none of it until the caller has checked
    it, as a caller that pins a CA by hash does with the certificate the
    chain ends in, and then talk to the server over a new connection that
    trusts that CA and verifies. It has no `send` or `recv`.

    Use it as a `TlsConnection`: `set_server_name` (optional), `bind_fd` with
    a connected socket the caller owns and closes, then `handshake()` until
    DONE or ERROR, parking on the BLOCKED outcomes. Dropping it frees the
    connection and sends no alert.
    """

    var _conn: TlsConnection

    def __init__(out self) raises:
        """A probe on a config of its own that verifies nothing and offers
        TLS 1.2 and TLS 1.3 (s2n's `default_tls13` policy). Raises when s2n
        cannot allocate the config or the connection."""
        var config = TlsConfig()
        config.disable_verify()
        config.set_cipher_preferences("default_tls13")
        self._conn = TlsConnection.new_client(config)

    def set_server_name(mut self, host: String) raises:
        """Send `host` as the server name (SNI); call it before
        `handshake()`. As `TlsConnection.set_server_name`."""
        self._conn.set_server_name(host)

    def bind_fd(mut self, fd: Int32) raises:
        """Run the handshake over the connected socket `fd`, which the caller
        keeps open until it drops the probe, and then closes. As
        `TlsConnection.bind_fd`."""
        self._conn.bind_fd(fd)

    def handshake(mut self) -> UInt8:
        """One step of the handshake: `TLS_OUTCOME_DONE`, `_BLOCKED_ON_READ`,
        `_BLOCKED_ON_WRITE` or `_ERROR`, as `TlsConnection.handshake`."""
        return self._conn.handshake()

    def server_cert_chain(self) raises -> List[List[UInt8]]:
        """The certificates the server sent, leaf first, each as DER; see the
        free function `server_cert_chain`, whose errors it raises."""
        return server_cert_chain(self._conn)
