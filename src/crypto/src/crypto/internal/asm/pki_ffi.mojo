# =============================================================================
# crypto/internal/asm/pki_ffi.mojo — P-256 keys through aws-lc, and the
# handle owners the certificate-issuing FFI shares
# =============================================================================
#
# Backs `crypto.cert.P256PrivateKey` (cert/p256_key.mojo), and holds what
# csr_ffi.mojo and cert_sign_ffi.mojo build on: the FFI origin, one owner
# struct per kind of aws-lc object (each frees its object when dropped), the
# two checks every call result goes through, and the parsers of a PKCS#8
# private key, a SubjectPublicKeyInfo and a certificate.
#
# No cryptographic code is written here: every key is parsed, generated and
# encoded by aws-lc (EVP_parse_private_key, d2i_ECPrivateKey, d2i_PUBKEY,
# d2i_X509, EC_KEY_generate_key, EVP_PKEY2PKCS8, i2d_*). This file moves
# bytes in and out and frees what aws-lc allocated.
#
# # Ownership
#
# Every aws-lc object a function here makes is held by an owner struct
# (`_Pkey`, `_X509`, ...) from the line it is made on. The owner frees it when
# it is dropped, on the normal path and when a later step raises, so no path
# leaks and none frees twice. When aws-lc takes an object over (a `set0` or an
# `assign`), the owner's `release()` forgets it first. A pointer aws-lc
# returns that the owner of another object keeps (a `get0`) is never freed.
# aws-lc's free functions do nothing with NULL.
#
# Mojo destroys a value right after its last use, and a pointer with the FFI
# origin does not tie the value it came from. So when the last use of a local
# owner or buffer would be the argument list of a call into aws-lc, a read of
# it after the call (`_ = owner.p`, `_ = len(buffer)`) keeps it alive across
# the call.
#
# # Checks
#
# Every result is checked through `_need` (a pointer must not be NULL) or
# `_need_true` (a condition must hold). Each raises `<kind>: <function>:
# <what>` (cert/pki_types.mojo) after clearing aws-lc's error queue. A result
# that is NULL only when an allocation fails is checked as `PKI_LIBRARY`.
#
# # Encapsulation
#
#   * No pointer in a public signature: every public function here takes
#     spans and returns `List[UInt8]` or `Bool`. The pointer-taking helpers
#     are private (`_`) and used by the FFI modules of certificate issuing.
#   * No wildcard origin: pointers carry `ImmStaticOrigin` (rsa_sign_ffi.mojo
#     explains why that origin is sound across a synchronous call).
#   * No `unsafe_from_address`; no move out through a pointer.
# =============================================================================

from std.ffi import external_call
from std.memory import UnsafePointer

from crypto.cert.pki_types import (
    PKI_LIBRARY,
    PKI_NOT_DER,
    PKI_NOT_P256,
    pki_error,
)


# -----------------------------------------------------------------------------
# The FFI origin and pointer aliases (FFI-BOUNDARY).
#
# The same concrete origin as rsa_sign_ffi.mojo: aws-lc objects are passed by
# value to `external_call` and never read or written from Mojo, and a buffer
# pointer is handed to aws-lc only for one synchronous call while the caller
# holds the buffer.
# -----------------------------------------------------------------------------
comptime _FFI_ORIGIN = ImmStaticOrigin
# SAFETY: `_FfiHandle` is an aws-lc object pointer (EVP_PKEY, X509, ...). It
# is NULL or the one object an owner struct below holds, which frees it once in
# `__del__`, or a `get0` pointer into an object such an owner holds while the
# borrowing function runs. Mojo never reads or writes through it: it is only
# passed to `external_call`. Its concrete origin, ImmStaticOrigin, does not tie
# the owner, so each call site keeps the owner alive past the call (see
# Ownership above).
comptime _FfiHandle = UnsafePointer[NoneType, _FFI_ORIGIN]
# SAFETY: `_FfiByte` points at bytes that are alive for one synchronous call:
# a span the caller borrows (`_byte_ptr`), a list the caller holds mutably
# (`_out_ptr`), or a buffer aws-lc allocated that a `_Bytes` owner frees once.
# Mojo reads through it only in `_copy_out`, at most the length aws-lc
# returned, while that owner is borrowed. Concrete origin: ImmStaticOrigin.
comptime _FfiByte = UnsafePointer[UInt8, _FFI_ORIGIN]
# SAFETY: `_FfiBytePtr` is the address of a local or a `_Bytes` field holding
# a `_FfiByte` (`_addr_of`): a `uint8_t **` that aws-lc writes one pointer
# through during one synchronous call while the caller's variable is alive.
# Concrete origin: ImmStaticOrigin.
comptime _FfiBytePtr = UnsafePointer[_FfiByte, _FFI_ORIGIN]

# aws-lc's numbers (include/openssl/nid.h, evp.h).
comptime _EVP_PKEY_EC = Int32(408)  # EVP_PKEY_EC, NID_X9_62_id_ecPublicKey
comptime _NID_P256 = Int32(415)  # NID_X9_62_prime256v1


@always_inline
def _ffi_null() -> _FfiHandle:
    """A NULL handle, for an owner that holds nothing yet and for a C NULL
    argument.

    # SAFETY: `Optional[UnsafePointer[...]]` has the layout of the bare
    # pointer, and `None` is its all-zero (NULL) bit pattern; reading the
    # `Optional` slot as the pointer type gives NULL without the removed null
    # constructor and without `unsafe_from_address` (rsa_sign_ffi.mojo).
    """
    var none: Optional[_FfiHandle] = None
    return UnsafePointer(to=none).bitcast[_FfiHandle]()[]


@always_inline
def _byte_ptr(s: Span[UInt8, _]) -> _FfiByte:
    """The address of `s`'s bytes, for one synchronous call that only reads
    them.

    # SAFETY: the span's own origin keeps its buffer alive in the caller
    # across the call; aws-lc reads at most `len(s)` bytes and keeps no
    # pointer past the call.
    """
    return s.unsafe_ptr().unsafe_mut_cast[False]().unsafe_origin_cast[
        _FFI_ORIGIN
    ]()


@always_inline
def _out_ptr(mut out: List[UInt8]) -> _FfiByte:
    """The address of `out`'s bytes, for one synchronous call that writes at
    most `len(out)` of them.

    # SAFETY: `out` is the caller's list, borrowed mutably here and read by
    # the caller after the call, so it is alive across the call; aws-lc
    # writes at most `len(out)` bytes and keeps no pointer past the call. The
    # pointer is typed immutable only to match the FFI aliases: `external_call`
    # passes it as a plain address.
    """
    return out.unsafe_ptr().unsafe_mut_cast[False]().unsafe_origin_cast[
        _FFI_ORIGIN
    ]()


@always_inline
def _addr_of(mut p: _FfiByte) -> _FfiBytePtr:
    """The address of the local or field `p`, as a `uint8_t **` argument that
    aws-lc writes through (the read position of a `d2i_*`, the output of an
    `i2d_*`).

    # SAFETY: `p` is the caller's variable, alive across the synchronous call
    # that receives the address; aws-lc stores one pointer through it and
    # keeps the address no longer than the call.
    """
    return (
        UnsafePointer(to=p)
        .unsafe_mut_cast[False]()
        .unsafe_origin_cast[_FFI_ORIGIN]()
    )


def _null_bytes() -> _FfiByte:
    """A NULL byte pointer: an `i2d_*` output aws-lc allocates."""
    return _ffi_null().bitcast[UInt8]()


def _clear_errors():
    """Empties aws-lc's error queue of this thread."""
    # FFI-BOUNDARY: no pointer crosses; aws-lc frees its queued errors.
    external_call["komira_awslc_ERR_clear_error", NoneType]()


def _need(
    p: _FfiHandle,
    kind: StaticString,
    function: StaticString,
    what: StaticString,
) raises -> _FfiHandle:
    """`p` when it is not NULL; otherwise raises `<kind>: <function>: <what>`
    after clearing aws-lc's error queue."""
    if Int(p) == 0:
        _clear_errors()
        raise pki_error(kind, function, what)
    return p


def _need_true(
    ok: Bool, kind: StaticString, function: StaticString, what: StaticString
) raises:
    """Raises `<kind>: <function>: <what>` after clearing aws-lc's error
    queue, unless `ok`."""
    if not ok:
        _clear_errors()
        raise pki_error(kind, function, what)


def _copy_out(bytes: _Bytes, n: Int) -> List[UInt8]:
    """The first `n` bytes of the buffer `bytes` holds, copied into a list
    Mojo owns.

    # SAFETY: aws-lc filled `bytes.p` with at least `n` bytes; `bytes` is
    # borrowed for the whole copy, so the buffer is alive while it is read.
    """
    var out = List[UInt8](capacity=n)
    for i in range(n):
        out.append(bytes.p[i])
    return out^


# -----------------------------------------------------------------------------
# Owners. Each holds one aws-lc object and frees it when dropped. `p` is read
# only by the FFI modules of certificate issuing, which pass it to aws-lc.
# -----------------------------------------------------------------------------


struct _Bytes(Movable):
    """A buffer aws-lc allocated for an output (`i2d_*`,
    `ASN1_STRING_to_UTF8`, `ECDSA_SIG_to_bytes`), freed with OPENSSL_free.
    `p` starts NULL, so aws-lc allocates it."""

    var p: _FfiByte

    def __init__(out self):
        self.p = _null_bytes()

    def __del__(deinit self):
        # FFI-BOUNDARY: aws-lc allocated `p` (or it is still NULL); this owner
        # frees it, once. OPENSSL_free zeroes the buffer before freeing it
        # (include/openssl/mem.h), so a private key's DER is wiped too.
        external_call["komira_awslc_OPENSSL_free", NoneType, _FfiByte](self.p)


struct _Pkey(Movable):
    """An EVP_PKEY, freed with EVP_PKEY_free."""

    var p: _FfiHandle

    def __init__(out self, p: _FfiHandle):
        self.p = p

    def __del__(deinit self):
        # FFI-BOUNDARY: this owner holds the one reference it took; freeing it
        # drops that reference.
        external_call["komira_awslc_EVP_PKEY_free", NoneType, _FfiHandle](
            self.p
        )


struct _EcKey(Movable):
    """An EC_KEY, freed with EC_KEY_free unless an EVP_PKEY took it over."""

    var p: _FfiHandle

    def __init__(out self, p: _FfiHandle):
        self.p = p

    def release(mut self):
        """Forgets the key: an EVP_PKEY owns it now."""
        self.p = _ffi_null()

    def __del__(deinit self):
        # FFI-BOUNDARY: this owner made the EC_KEY and frees it, unless
        # `release` handed it to an EVP_PKEY.
        external_call["komira_awslc_EC_KEY_free", NoneType, _FfiHandle](
            self.p
        )


struct _X509(Movable):
    """An X509 certificate object, freed with X509_free."""

    var p: _FfiHandle

    def __init__(out self, p: _FfiHandle):
        self.p = p

    def __del__(deinit self):
        # FFI-BOUNDARY: this owner made the X509 (d2i_X509 or X509_new) and
        # frees it, with everything set into it.
        external_call["komira_awslc_X509_free", NoneType, _FfiHandle](self.p)


struct _Pkcs8Info(Movable):
    """A PKCS8_PRIV_KEY_INFO, freed with PKCS8_PRIV_KEY_INFO_free."""

    var p: _FfiHandle

    def __init__(out self, p: _FfiHandle):
        self.p = p

    def __del__(deinit self):
        # FFI-BOUNDARY: this owner made it (EVP_PKEY2PKCS8) and frees it,
        # wiping the private key it holds.
        external_call[
            "komira_awslc_PKCS8_PRIV_KEY_INFO_free", NoneType, _FfiHandle
        ](self.p)


struct _Name(Movable):
    """An X509_NAME, freed with X509_NAME_free."""

    var p: _FfiHandle

    def __init__(out self, p: _FfiHandle):
        self.p = p

    def __del__(deinit self):
        # FFI-BOUNDARY: this owner made the name (X509_NAME_new) and frees
        # it; a `set_*_name` call takes a copy, not this one.
        external_call["komira_awslc_X509_NAME_free", NoneType, _FfiHandle](
            self.p
        )


comptime _NID_COMMON_NAME = Int32(13)  # NID_commonName
comptime _V_ASN1_UTF8STRING = Int32(12)  # V_ASN1_UTF8STRING


def _common_name(cn: String, function: StaticString) raises -> _Name:
    """A name of one attribute, commonName `cn` as a UTF8String."""
    # FFI-BOUNDARY: X509_NAME_new returns a new X509_NAME that `name` owns.
    var name = _Name(external_call["komira_awslc_X509_NAME_new", _FfiHandle]())
    _ = _need(name.p, PKI_LIBRARY, function, "X509_NAME_new failed")
    var bytes = cn.as_bytes()
    # FFI-BOUNDARY: aws-lc copies `len(bytes)` bytes of `cn`, which this
    # function borrows, into a new entry that `name` owns. The type is given,
    # so aws-lc stores the bytes as they are, as a UTF8String.
    var rc = external_call[
        "komira_awslc_X509_NAME_add_entry_by_NID",
        Int32,
        _FfiHandle,
        Int32,
        Int32,
        _FfiByte,
        Int,
        Int32,
        Int32,
    ](
        name.p,
        _NID_COMMON_NAME,
        _V_ASN1_UTF8STRING,
        _byte_ptr(bytes),
        len(bytes),
        Int32(-1),
        Int32(0),
    )
    _need_true(rc == 1, PKI_LIBRARY, function, "X509_NAME_add_entry failed")
    return name^


# -----------------------------------------------------------------------------
# Parsers. Each reads exactly one DER value: bytes after it are refused.
# -----------------------------------------------------------------------------


def _require_p256(pkey: _Pkey, function: StaticString) raises:
    """Raises `PKI_NOT_P256` unless `pkey` is an EC key on P-256."""
    # FFI-BOUNDARY: `pkey` stays its owner's; EVP_PKEY_id reads it.
    var id = external_call["komira_awslc_EVP_PKEY_id", Int32, _FfiHandle](
        pkey.p
    )
    _need_true(
        id == _EVP_PKEY_EC,
        PKI_NOT_P256,
        function,
        "the key is not an ECDSA P-256 key",
    )
    # FFI-BOUNDARY: get0 returns the EC_KEY inside `pkey` (an EC key, checked
    # above), and its group; both stay `pkey`'s and are not freed here.
    var ec = external_call[
        "komira_awslc_EVP_PKEY_get0_EC_KEY", _FfiHandle, _FfiHandle
    ](pkey.p)
    var group = external_call[
        "komira_awslc_EC_KEY_get0_group", _FfiHandle, _FfiHandle
    ](ec)
    # FFI-BOUNDARY: reads the group; no pointer is kept.
    var curve = external_call[
        "komira_awslc_EC_GROUP_get_curve_name", Int32, _FfiHandle
    ](group)
    _need_true(
        curve == _NID_P256,
        PKI_NOT_P256,
        function,
        "the key is not an ECDSA P-256 key",
    )


def _parse_pkcs8(der: Span[UInt8, _], function: StaticString) raises -> _Pkey:
    """The P-256 key of the PKCS#8 PrivateKeyInfo `der` (RFC 5208)."""
    # CBS is { const uint8_t *data; size_t len; }: two machine words.
    var cbs = Array[UInt, 2](fill=UInt(0))
    # SAFETY: `cbs` is this frame's; CBS_init writes its two words, and the
    # calls below read and advance it while `der` is borrowed by this function.
    var cbs_ptr = (
        UnsafePointer(to=cbs)
        .unsafe_mut_cast[False]()
        .unsafe_origin_cast[_FFI_ORIGIN]()
        .bitcast[NoneType]()
    )
    # FFI-BOUNDARY: CBS_init stores `der`'s address and length in `cbs`; no
    # allocation.
    external_call["komira_awslc_CBS_init", NoneType, _FfiHandle, _FfiByte, UInt](
        cbs_ptr, _byte_ptr(der), UInt(len(der))
    )
    # FFI-BOUNDARY: EVP_parse_private_key returns a new EVP_PKEY, which `key`
    # owns from here, or NULL.
    var key = _Pkey(
        external_call[
            "komira_awslc_EVP_parse_private_key", _FfiHandle, _FfiHandle
        ](cbs_ptr)
    )
    _ = _need(key.p, PKI_NOT_DER, function, "not one DER PKCS#8 private key")
    # FFI-BOUNDARY: CBS_len reads what is left of `der` after the key.
    var left = external_call["komira_awslc_CBS_len", UInt, _FfiHandle](cbs_ptr)
    _ = cbs[0]  # `cbs` is alive until here (see Ownership).
    _need_true(
        left == 0, PKI_NOT_DER, function, "bytes follow the PKCS#8 private key"
    )
    _require_p256(key, function)
    return key^


def _parse_spki(der: Span[UInt8, _], function: StaticString) raises -> _Pkey:
    """The P-256 key of the DER SubjectPublicKeyInfo `der` (RFC 5280)."""
    var start = _byte_ptr(der)
    var at = start
    # FFI-BOUNDARY: d2i_PUBKEY reads `der` through `at`, advances `at`, and
    # returns a new EVP_PKEY that `key` owns, or NULL.
    var key = _Pkey(
        external_call[
            "komira_awslc_d2i_PUBKEY",
            _FfiHandle,
            _FfiHandle,
            _FfiBytePtr,
            Int,
        ](_ffi_null(), _addr_of(at), len(der))
    )
    _ = _need(key.p, PKI_NOT_DER, function, "not one DER SubjectPublicKeyInfo")
    _need_true(
        Int(at) - Int(start) == len(der),
        PKI_NOT_DER,
        function,
        "bytes follow the SubjectPublicKeyInfo",
    )
    _require_p256(key, function)
    return key^


def _parse_x509(der: Span[UInt8, _], function: StaticString) raises -> _X509:
    """The X.509 certificate `der`."""
    var start = _byte_ptr(der)
    var at = start
    # FFI-BOUNDARY: d2i_X509 reads `der` through `at`, advances `at`, and
    # returns a new X509 that `cert` owns, or NULL.
    var cert = _X509(
        external_call[
            "komira_awslc_d2i_X509",
            _FfiHandle,
            _FfiHandle,
            _FfiBytePtr,
            Int,
        ](_ffi_null(), _addr_of(at), len(der))
    )
    _ = _need(cert.p, PKI_NOT_DER, function, "not one DER X.509 certificate")
    _need_true(
        Int(at) - Int(start) == len(der),
        PKI_NOT_DER,
        function,
        "bytes follow the certificate",
    )
    return cert^


# -----------------------------------------------------------------------------
# Encoders.
# -----------------------------------------------------------------------------


def _pkcs8_der(key: _Pkey, function: StaticString) raises -> List[UInt8]:
    """`key` as a DER PKCS#8 PrivateKeyInfo, as aws-lc writes it (the
    ECPrivateKey inside names no curve and carries the public key)."""
    # FFI-BOUNDARY: EVP_PKEY2PKCS8 returns a new PKCS8_PRIV_KEY_INFO that
    # `info` owns and frees; `key` stays its owner's.
    var info = _Pkcs8Info(
        external_call["komira_awslc_EVP_PKEY2PKCS8", _FfiHandle, _FfiHandle](
            key.p
        )
    )
    _ = _need(info.p, PKI_LIBRARY, function, "EVP_PKEY2PKCS8 failed")
    var out = _Bytes()
    # FFI-BOUNDARY: i2d allocates the DER into `out.p`, which `out` frees.
    var n = external_call[
        "komira_awslc_i2d_PKCS8_PRIV_KEY_INFO", Int32, _FfiHandle, _FfiBytePtr
    ](info.p, _addr_of(out.p))
    _ = info.p  # `info` is alive across the call (see Ownership).
    _ = _need(
        out.p.bitcast[NoneType](),
        PKI_LIBRARY,
        function,
        "i2d_PKCS8_PRIV_KEY_INFO failed",
    )
    return _copy_out(out, Int(n))


def _spki_der(key: _Pkey, function: StaticString) raises -> List[UInt8]:
    """The public half of `key` as a DER SubjectPublicKeyInfo."""
    var out = _Bytes()
    # FFI-BOUNDARY: i2d_PUBKEY allocates the DER into `out.p`, which `out`
    # frees; `key` stays its owner's.
    var n = external_call[
        "komira_awslc_i2d_PUBKEY", Int32, _FfiHandle, _FfiBytePtr
    ](key.p, _addr_of(out.p))
    _ = _need(
        out.p.bitcast[NoneType](), PKI_LIBRARY, function, "i2d_PUBKEY failed"
    )
    return _copy_out(out, Int(n))


def _pkey_of_ec(var ec: _EcKey, function: StaticString) raises -> _Pkey:
    """An EVP_PKEY that takes `ec` over."""
    # FFI-BOUNDARY: EVP_PKEY_new returns a new EVP_PKEY that `key` owns.
    var key = _Pkey(external_call["komira_awslc_EVP_PKEY_new", _FfiHandle]())
    _ = _need(key.p, PKI_LIBRARY, function, "EVP_PKEY_new failed")
    # FFI-BOUNDARY: on success EVP_PKEY_assign_EC_KEY takes `ec` over, so its
    # owner forgets it; on failure `ec` stays with its owner, which frees it.
    var rc = external_call[
        "komira_awslc_EVP_PKEY_assign_EC_KEY", Int32, _FfiHandle, _FfiHandle
    ](key.p, ec.p)
    _need_true(rc == 1, PKI_LIBRARY, function, "EVP_PKEY_assign_EC_KEY failed")
    ec.release()
    return key^


# -----------------------------------------------------------------------------
# The key functions `P256PrivateKey` calls. Each takes and returns bytes; a
# key is always passed as the PKCS#8 DER the key object holds.
# -----------------------------------------------------------------------------


def p256_pkcs8_check(
    der: Span[UInt8, _], function: StaticString
) raises -> List[UInt8]:
    """The P-256 key of the PKCS#8 DER `der`, re-encoded by aws-lc.

    Raises `NotDer` (not one PKCS#8 key, or bytes after it) or `NotP256`."""
    var key = _parse_pkcs8(der, function)
    return _pkcs8_der(key, function)


def p256_pkcs8_from_sec1(
    der: Span[UInt8, _], function: StaticString
) raises -> List[UInt8]:
    """The PKCS#8 DER of the SEC1 ECPrivateKey `der` (RFC 5915), which must
    name its curve.

    Raises `NotDer` (not one SEC1 key naming its curve, or bytes after it) or
    `NotP256`."""
    var start = _byte_ptr(der)
    var at = start
    # FFI-BOUNDARY: d2i_ECPrivateKey reads `der` through `at`, advances `at`,
    # and returns a new EC_KEY that `ec` owns, or NULL.
    var ec = _EcKey(
        external_call[
            "komira_awslc_d2i_ECPrivateKey",
            _FfiHandle,
            _FfiHandle,
            _FfiBytePtr,
            Int,
        ](_ffi_null(), _addr_of(at), len(der))
    )
    _ = _need(ec.p, PKI_NOT_DER, function, "not one DER SEC1 EC private key")
    _need_true(
        Int(at) - Int(start) == len(der),
        PKI_NOT_DER,
        function,
        "bytes follow the SEC1 EC private key",
    )
    var key = _pkey_of_ec(ec^, function)
    _require_p256(key, function)
    return _pkcs8_der(key, function)


def _sec1_der(key: _Pkey, function: StaticString) raises -> List[UInt8]:
    """`key` as a SEC1 ECPrivateKey DER (naming the curve, with the public
    key). `key` is borrowed for the whole call, so the EC_KEY inside it stays
    alive while aws-lc reads it."""
    # FFI-BOUNDARY: get0 returns the EC_KEY inside `key`, which stays `key`'s.
    var ec = external_call[
        "komira_awslc_EVP_PKEY_get0_EC_KEY", _FfiHandle, _FfiHandle
    ](key.p)
    var out = _Bytes()
    # FFI-BOUNDARY: i2d_ECPrivateKey allocates the DER into `out.p`, which
    # `out` frees.
    var n = external_call[
        "komira_awslc_i2d_ECPrivateKey", Int32, _FfiHandle, _FfiBytePtr
    ](ec, _addr_of(out.p))
    _ = _need(
        out.p.bitcast[NoneType](),
        PKI_LIBRARY,
        function,
        "i2d_ECPrivateKey failed",
    )
    return _copy_out(out, Int(n))


def p256_sec1_from_pkcs8(
    pkcs8: Span[UInt8, _], function: StaticString
) raises -> List[UInt8]:
    """The SEC1 ECPrivateKey DER (naming the curve, with the public key) of
    the P-256 PKCS#8 key `pkcs8`."""
    var key = _parse_pkcs8(pkcs8, function)
    return _sec1_der(key, function)


def p256_spki_from_pkcs8(
    pkcs8: Span[UInt8, _], function: StaticString
) raises -> List[UInt8]:
    """The DER SubjectPublicKeyInfo of the P-256 PKCS#8 key `pkcs8`."""
    var key = _parse_pkcs8(pkcs8, function)
    return _spki_der(key, function)


def p256_generate_pkcs8(function: StaticString) raises -> List[UInt8]:
    """A new P-256 key from aws-lc's random bytes, as PKCS#8 DER."""
    # FFI-BOUNDARY: EC_KEY_new_by_curve_name returns a new EC_KEY that `ec`
    # owns.
    var ec = _EcKey(
        external_call[
            "komira_awslc_EC_KEY_new_by_curve_name", _FfiHandle, Int32
        ](_NID_P256)
    )
    _ = _need(ec.p, PKI_LIBRARY, function, "EC_KEY_new_by_curve_name failed")
    # FFI-BOUNDARY: EC_KEY_generate_key writes a key into `ec`; no pointer is
    # kept.
    var rc = external_call[
        "komira_awslc_EC_KEY_generate_key", Int32, _FfiHandle
    ](ec.p)
    _need_true(rc == 1, PKI_LIBRARY, function, "EC_KEY_generate_key failed")
    var key = _pkey_of_ec(ec^, function)
    return _pkcs8_der(key, function)


def _scalar(key: _Pkey, function: StaticString) raises -> List[UInt8]:
    """The private scalar of `key` as 32 big-endian bytes. `key` is borrowed
    for the whole call, so the scalar inside it stays alive while aws-lc
    reads it."""
    # FFI-BOUNDARY: get0 returns the EC_KEY inside `key` and its private
    # scalar; both stay `key`'s.
    var ec = external_call[
        "komira_awslc_EVP_PKEY_get0_EC_KEY", _FfiHandle, _FfiHandle
    ](key.p)
    var scalar = external_call[
        "komira_awslc_EC_KEY_get0_private_key", _FfiHandle, _FfiHandle
    ](ec)
    var out = List[UInt8](length=32, fill=UInt8(0))
    # FFI-BOUNDARY: BN_bn2bin_padded writes 32 bytes into `out`, which this
    # function owns; no pointer is kept.
    var rc = external_call[
        "komira_awslc_BN_bn2bin_padded", Int32, _FfiByte, UInt, _FfiHandle
    ](_out_ptr(out), UInt(32), scalar)
    _need_true(rc == 1, PKI_LIBRARY, function, "BN_bn2bin_padded failed")
    return out^


def p256_matches_certificate(
    pkcs8: Span[UInt8, _],
    certificate_der: Span[UInt8, _],
    function: StaticString,
) raises -> Bool:
    """Whether the P-256 PKCS#8 key `pkcs8` is the private half of the key
    the certificate `certificate_der` carries (aws-lc's
    X509_check_private_key). Raises `NotDer` when the certificate is not one
    DER certificate."""
    var key = _parse_pkcs8(pkcs8, function)
    var cert = _parse_x509(certificate_der, function)
    # FFI-BOUNDARY: both objects stay their owners'; aws-lc compares the
    # certificate's public key with the key's and keeps no pointer.
    var rc = external_call[
        "komira_awslc_X509_check_private_key", Int32, _FfiHandle, _FfiHandle
    ](cert.p, key.p)
    _ = cert.p  # both are alive across the call (see Ownership)
    _ = key.p
    # A mismatch leaves an error queued; nothing reads it.
    _clear_errors()
    return rc == 1
