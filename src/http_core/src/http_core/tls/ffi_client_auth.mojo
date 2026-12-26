# =============================================================================
# src/http_core/src/http_core/tls/ffi_client_auth.mojo — s2n-tls declarations for client
# certificates on a server
# =============================================================================
#
# Raw `external_call` declarations, in the shape of `ffi.mojo` (which this file
# continues; `ffi.mojo` is over the 1000-line limit), and the one function that
# reads a pointer s2n returns, `_client_cert_chain_wire`. Everything here is
# private to the package (a leading underscore); the only caller is
# `server_tls.mojo`, whose functions take and return no pointer.
#
# FFI-BOUNDARY: nothing declared here allocates or frees. The s2n_config_t and
# s2n_connection_t handles are the ones `s2n_shim.mojo` owns and frees
# (`_S2nConfigHandle`, `_S2nConnectionHandle`). The client chain buffer
# `s2n_connection_get_client_cert_chain` points to is owned by the
# s2n_connection_t and freed with it; the caller copies it out while it holds
# the connection.
#
#   - s2n_config_set_client_auth_type         (s2n.h: s2n_cert_auth_type)
#   - s2n_connection_set_verify_host_callback (with no callback: no host check)
#   - s2n_connection_get_client_cert_chain    (the chain the client sent)
# =============================================================================

from std.ffi import external_call

from http_core.tls.ffi import S2N_SUCCESS, S2nBytePtr, S2nOpaquePtr, _S2N_FFI_ORIGIN
from http_core.tls.s2n_shim import _null_ptr


# s2n_cert_auth_type (s2n.h): S2N_CERT_AUTH_NONE = 0, S2N_CERT_AUTH_REQUIRED = 1,
# S2N_CERT_AUTH_OPTIONAL = 2. A server with OPTIONAL asks the client for a
# certificate, accepts a handshake without one, and fails one whose certificate
# does not verify.
comptime _S2N_CERT_AUTH_OPTIONAL: Int32 = 2

# SAFETY: out-parameter carriers with the concrete `_S2N_FFI_ORIGIN` of
# `ffi.mojo`. Each addresses a caller-owned local that is alive across the
# synchronous call; s2n writes one value through it and keeps no pointer.
comptime _S2nUInt32Ptr = UnsafePointer[UInt32, _S2N_FFI_ORIGIN]
# SAFETY: as above; the local is an `S2nBytePtr` s2n sets.
comptime _S2nBytePtrPtr = UnsafePointer[S2nBytePtr, _S2N_FFI_ORIGIN]


def _s2n_config_set_client_auth_type(config: S2nOpaquePtr, auth_type: Int32) -> Int32:
    """s2n.h `int s2n_config_set_client_auth_type(struct s2n_config *config,
    s2n_cert_auth_type client_auth_type)`. Fails only on a NULL config."""
    # SAFETY: synchronous config mutation through the opaque handle the caller
    # owns; s2n keeps no pointer from this call.
    return external_call["komira_s2n_config_set_client_auth_type", Int32](
        config, auth_type
    )


def _s2n_connection_set_verify_host_callback(
    conn: S2nOpaquePtr, callback: S2nOpaquePtr, data: S2nOpaquePtr
) -> Int32:
    """s2n.h `int s2n_connection_set_verify_host_callback(struct s2n_connection
    *conn, s2n_verify_host_fn verify_host_fn, void *data)`. With a NULL
    `callback` the connection checks no host name in the peer's certificate
    (tls/s2n_x509_validator.c runs the check only when the function is set,
    and the per-connection setting is not replaced by the config's).
    Fails only on a NULL connection."""
    # SAFETY: synchronous; `callback` and `data` are NULL here, so s2n stores
    # no pointer it could call or read later.
    return external_call["komira_s2n_connection_set_verify_host_callback", Int32](
        conn, callback, data
    )


def _s2n_connection_get_client_cert_chain(
    conn: S2nOpaquePtr, chain_out: _S2nBytePtrPtr, len_out: _S2nUInt32Ptr
) -> Int32:
    """s2n.h `int s2n_connection_get_client_cert_chain(struct s2n_connection
    *conn, uint8_t **der_cert_chain_out, uint32_t *cert_chain_len)`: the
    certificate list the client sent (RFC 5246 §7.4.2: each certificate a
    3-byte length, then its DER). Fails when the client sent none."""
    # SAFETY: synchronous; both out-pointers address caller locals alive across
    # the call. The buffer s2n points `*chain_out` at belongs to `conn`
    # (FFI-BOUNDARY above).
    return external_call["komira_s2n_connection_get_client_cert_chain", Int32](
        conn, chain_out, len_out
    )


def _client_cert_chain_wire(conn: S2nOpaquePtr) -> List[UInt8]:
    """A copy of the certificate list the client of `conn` sent, as s2n holds
    it; empty when s2n holds none. s2n stores the list when it receives it,
    before it verifies it, so it is the verified chain only once the handshake
    has returned DONE."""
    var chain_ptr = _null_ptr[UInt8, _S2N_FFI_ORIGIN]()
    var chain_len = UInt32(0)
    # SAFETY: both out-pointers address the two locals above, alive across the
    # synchronous call; s2n writes one value through each and keeps neither.
    # The immutable origin is the FFI carrier's (`_S2N_FFI_ORIGIN`), as for the
    # out-parameters of `s2n_shim.mojo`; the locals are read only after the call.
    var chain_out = UnsafePointer(to=chain_ptr).unsafe_mut_cast[False]().unsafe_origin_cast[_S2N_FFI_ORIGIN]()
    var len_out = UnsafePointer(to=chain_len).unsafe_mut_cast[False]().unsafe_origin_cast[_S2N_FFI_ORIGIN]()
    var rc = _s2n_connection_get_client_cert_chain(conn, chain_out, len_out)
    var wire = List[UInt8]()
    if rc != S2N_SUCCESS:
        # s2n fails this call only when the connection holds no client chain.
        return wire^
    wire.reserve(Int(chain_len))
    for i in range(Int(chain_len)):
        # SAFETY: s2n set `chain_ptr` to `chain_len` readable bytes owned by the
        # connection, which the caller holds across this call (FFI-BOUNDARY
        # above); reads stay below `chain_len`.
        wire.append(chain_ptr[i])
    return wire^
