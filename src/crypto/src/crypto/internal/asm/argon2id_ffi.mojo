# =============================================================================
# crypto/internal/asm/argon2id_ffi.mojo
# =============================================================================
#
# Argon2id (RFC 9106) via libsodium 1.0.20's Argon2 core, which BUCK's
# `:sodium_native` builds from the pinned release archive with every global
# symbol renamed komira_sodium_X, together with the entry of
# native/komira_crypto_argon2id.c.
#
# Backs `argon2id` in argon2id.mojo.
#
# # Symbols used
#
#   * komira_crypto_argon2id (as komira_sodium_komira_crypto_argon2id)
#
# # C signature (native/komira_crypto_argon2id.c)
#
#   int komira_crypto_argon2id(uint8_t *out, uint32_t outlen,
#                              const uint8_t *pwd, uint32_t pwdlen,
#                              const uint8_t *salt, uint32_t saltlen,
#                              const uint8_t *secret, uint32_t secretlen,
#                              const uint8_t *ad, uint32_t adlen,
#                              uint32_t t_cost, uint32_t m_cost,
#                              uint32_t lanes);
#
# Returns 0 (ARGON2_OK) or a negative ARGON2_* code of libsodium's argon2.h.
#
# # Encapsulation discipline
#
#   * ZERO UnsafePointer in public sigs (the function takes Spans and a
#     mutable List, and returns the C status as an Int).
#   * ZERO wildcard origins.
#   * ZERO unsafe_from_address / take_pointee / ArcPointer.
#   * The external_call carries a `# SAFETY:` and an `# FFI-BOUNDARY:`
#     comment.
# =============================================================================

from std.ffi import external_call
from std.memory import UnsafePointer


# -----------------------------------------------------------------------------
# The package's FFI origin, as in hkdf_ffi.mojo: a concrete static origin for
# pointers that live only across one synchronous external_call, while the
# caller holds each buffer's real origin in scope.
# -----------------------------------------------------------------------------
comptime _FFI_ORIGIN = ImmStaticOrigin
comptime _FfiByte = UnsafePointer[UInt8, _FFI_ORIGIN]


@always_inline
def _span_ptr(s: Span[UInt8, _]) -> _FfiByte:
    """Coerce a `Span[UInt8, _]` to an FFI byte pointer (_FFI_ORIGIN)."""
    return (
        s.unsafe_ptr()
        .unsafe_mut_cast[False]()
        .unsafe_origin_cast[_FFI_ORIGIN]()
    )


# -----------------------------------------------------------------------------
# argon2id_ffi: one Argon2id computation, into `out`.
# -----------------------------------------------------------------------------


def argon2id_ffi(
    mut out: List[UInt8],
    password: Span[UInt8, _],
    salt: Span[UInt8, _],
    secret: Span[UInt8, _],
    associated_data: Span[UInt8, _],
    iterations: UInt32,
    memory_kib: UInt32,
    parallelism: UInt32,
) -> Int:
    """Argon2id v0x13 written over all of `out` (`len(out)` is the tag
    length). Returns 0, or the negative ARGON2_* code of libsodium's
    argon2.h for the input it refused or an allocation that failed; `out`
    is then unspecified. The caller holds every length to 32 bits."""
    var out_span = Span[UInt8](out)
    # SAFETY: komira_crypto_argon2id writes exactly len(out) bytes to
    # out_ptr and reads len(password), len(salt), len(secret) and
    # len(associated_data) bytes from the other four pointers; each length
    # is passed beside its pointer, and an empty span's pointer is never
    # read (argon2_ctx accepts any pointer with a zero length). Every buffer
    # is owned by the caller and borrowed here for the synchronous call.
    # FFI-BOUNDARY: libsodium's argon2_ctx through the C shim of
    # native/komira_crypto_argon2id.c, in this package's own archive
    # (libkomira_sodium.a). Mojo owns and frees all five buffers; the shim
    # allocates the Argon2 memory itself, wipes and frees it before it
    # returns, and keeps no pointer past the call.
    var rc = external_call[
        "komira_sodium_komira_crypto_argon2id",
        Int32,
        _FfiByte,  # out
        UInt32,  # outlen
        _FfiByte,  # pwd
        UInt32,  # pwdlen
        _FfiByte,  # salt
        UInt32,  # saltlen
        _FfiByte,  # secret
        UInt32,  # secretlen
        _FfiByte,  # ad
        UInt32,  # adlen
        UInt32,  # t_cost
        UInt32,  # m_cost
        UInt32,  # lanes
    ](
        _span_ptr(out_span),
        UInt32(len(out_span)),
        _span_ptr(password),
        UInt32(len(password)),
        _span_ptr(salt),
        UInt32(len(salt)),
        _span_ptr(secret),
        UInt32(len(secret)),
        _span_ptr(associated_data),
        UInt32(len(associated_data)),
        iterations,
        memory_kib,
        parallelism,
    )
    return Int(rc)
