# =============================================================================
# crypto/internal/asm/csr_ffi.mojo — PKCS#10 certificate requests through
# aws-lc
# =============================================================================
#
# Backs `crypto.cert.csr_parse` and `csr_build` (cert/csr.mojo).
#
# Parse: aws-lc reads the DER (d2i_X509_REQ), takes the request's key
# (X509_REQ_get_pubkey), checks the signature algorithm by its NID and the
# self-signature under that key (X509_REQ_verify), and reads the subject.
#
# Build: aws-lc writes the request (X509_REQ_*, i2d_*); the one step not
# aws-lc's own is the nonce of the signature. The request is signed with the
# RFC 6979 nonce, by `crypto.ecdsa_p256_sign_deterministic` (the nonce from
# HMAC-SHA-256, the signature by aws-lc), so one key and one subject give the
# same bytes every time, as the requests of hostkeeper's Rust enroller do
# (p256's `SigningKey`). Like that enroller's (x509-cert's RequestBuilder),
# the request carries one extensionRequest attribute listing no extension.
#
# Ownership, checks and encapsulation: as pki_ffi.mojo.
# =============================================================================

from std.ffi import external_call
from std.memory import UnsafePointer

from crypto.cert.pki_types import (
    CertificateRequest,
    PKI_BAD_SIGNATURE,
    PKI_LIBRARY,
    PKI_NOT_DER,
    PKI_NOT_P256,
)
from crypto.ecdsa_p256 import ecdsa_p256_sign_deterministic
from crypto.zeroize import zeroize_list

from .pki_ffi import (
    _Bytes,
    _FfiByte,
    _FfiBytePtr,
    _FfiHandle,
    _NID_COMMON_NAME,
    _Pkey,
    _addr_of,
    _byte_ptr,
    _common_name,
    _copy_out,
    _ffi_null,
    _need,
    _need_true,
    _parse_pkcs8,
    _require_p256,
    _scalar,
    _spki_der,
)


comptime _NID_ECDSA_WITH_SHA256 = Int32(794)  # NID_ecdsa_with_SHA256
comptime _V_ASN1_UNDEF = Int32(-1)  # no AlgorithmIdentifier parameters
comptime _X509_REQ_VERSION_1 = Int(0)


# -----------------------------------------------------------------------------
# Owners (pki_ffi.mojo, "Owners").
# -----------------------------------------------------------------------------


struct _Req(Movable):
    """An X509_REQ, freed with X509_REQ_free."""

    var p: _FfiHandle

    def __init__(out self, p: _FfiHandle):
        self.p = p

    def __del__(deinit self):
        # FFI-BOUNDARY: this owner made the request (d2i_X509_REQ or
        # X509_REQ_new) and frees it, with everything set into it.
        external_call["komira_awslc_X509_REQ_free", NoneType, _FfiHandle](
            self.p
        )


struct _Stack(Movable):
    """An empty OPENSSL_STACK (the extensions of a request), freed with
    OPENSSL_sk_free."""

    var p: _FfiHandle

    def __init__(out self, p: _FfiHandle):
        self.p = p

    def __del__(deinit self):
        # FFI-BOUNDARY: this owner made the stack and frees it; it holds no
        # element.
        external_call["komira_awslc_OPENSSL_sk_free", NoneType, _FfiHandle](
            self.p
        )


struct _Algor(Movable):
    """An X509_ALGOR, freed with X509_ALGOR_free."""

    var p: _FfiHandle

    def __init__(out self, p: _FfiHandle):
        self.p = p

    def __del__(deinit self):
        # FFI-BOUNDARY: this owner made it; X509_REQ_set1_signature_algo
        # takes a copy, not this one.
        external_call["komira_awslc_X509_ALGOR_free", NoneType, _FfiHandle](
            self.p
        )


struct _Bn(Movable):
    """A BIGNUM, freed with BN_free unless an ECDSA_SIG took it over."""

    var p: _FfiHandle

    def __init__(out self, p: _FfiHandle):
        self.p = p

    def release(mut self):
        """Forgets the number: an ECDSA_SIG owns it now."""
        self.p = _ffi_null()

    def __del__(deinit self):
        # FFI-BOUNDARY: this owner made the BIGNUM and frees it, unless
        # `release` handed it to an ECDSA_SIG.
        external_call["komira_awslc_BN_free", NoneType, _FfiHandle](self.p)


struct _EcdsaSig(Movable):
    """An ECDSA_SIG, freed with ECDSA_SIG_free."""

    var p: _FfiHandle

    def __init__(out self, p: _FfiHandle):
        self.p = p

    def __del__(deinit self):
        # FFI-BOUNDARY: this owner made the signature and frees it, with the
        # two numbers set into it.
        external_call["komira_awslc_ECDSA_SIG_free", NoneType, _FfiHandle](
            self.p
        )


# -----------------------------------------------------------------------------
# Parse.
# -----------------------------------------------------------------------------


def _first_common_name(
    req: _Req, function: StaticString
) raises -> Optional[String]:
    """The first commonName of `req`'s subject as UTF-8, or None. `req` is
    borrowed for the whole call, so the name inside it stays alive."""
    # FFI-BOUNDARY: get_subject_name returns the name inside `req`, which
    # stays `req`'s; the index lookup reads it.
    var name = external_call[
        "komira_awslc_X509_REQ_get_subject_name", _FfiHandle, _FfiHandle
    ](req.p)
    var at = external_call[
        "komira_awslc_X509_NAME_get_index_by_NID",
        Int32,
        _FfiHandle,
        Int32,
        Int32,
    ](name, _NID_COMMON_NAME, Int32(-1))
    if at < 0:
        return None
    # FFI-BOUNDARY: the entry and its string stay the name's.
    var entry = external_call[
        "komira_awslc_X509_NAME_get_entry", _FfiHandle, _FfiHandle, Int32
    ](name, at)
    var value = external_call[
        "komira_awslc_X509_NAME_ENTRY_get_data", _FfiHandle, _FfiHandle
    ](entry)
    var out = _Bytes()
    # FFI-BOUNDARY: ASN1_STRING_to_UTF8 allocates the UTF-8 into `out.p`,
    # which `out` frees.
    var n = external_call[
        "komira_awslc_ASN1_STRING_to_UTF8", Int32, _FfiBytePtr, _FfiHandle
    ](_addr_of(out.p), value)
    # A commonName of a type that is not text (a BIT STRING, say) has no
    # UTF-8 form.
    _need_true(
        n >= 0, PKI_NOT_DER, function, "the commonName is not a text string"
    )
    var text = _copy_out(out, Int(n))
    return String(from_utf8=Span(text))


def _subject_attribute_count(req: _Req) -> Int:
    """The number of attributes of `req`'s subject. `req` is borrowed for the
    whole call."""
    # FFI-BOUNDARY: the name stays `req`'s; the count reads it.
    var name = external_call[
        "komira_awslc_X509_REQ_get_subject_name", _FfiHandle, _FfiHandle
    ](req.p)
    return Int(
        external_call[
            "komira_awslc_X509_NAME_entry_count", Int32, _FfiHandle
        ](name)
    )


def _read_request(
    req: _Req, der: Span[UInt8, _], function: StaticString
) raises -> CertificateRequest:
    """The fields of the parsed request `req`, once its key is P-256 and its
    self-signature is ECDSA with SHA-256 and verifies."""
    # FFI-BOUNDARY: X509_REQ_get_pubkey returns a new reference to the
    # request's key, which `key` owns, or NULL for a key aws-lc cannot use.
    var key = _Pkey(
        external_call[
            "komira_awslc_X509_REQ_get_pubkey", _FfiHandle, _FfiHandle
        ](req.p)
    )
    _ = _need(key.p, PKI_NOT_P256, function, "the key is not an ECDSA P-256 key")
    _require_p256(key, function)
    # FFI-BOUNDARY: reads the request's signature algorithm; no pointer kept.
    var algorithm = external_call[
        "komira_awslc_X509_REQ_get_signature_nid", Int32, _FfiHandle
    ](req.p)
    _need_true(
        algorithm == _NID_ECDSA_WITH_SHA256,
        PKI_BAD_SIGNATURE,
        function,
        "the self-signature is not ECDSA with SHA-256",
    )
    # FFI-BOUNDARY: both objects stay their owners'; aws-lc verifies and keeps
    # no pointer.
    var rc = external_call[
        "komira_awslc_X509_REQ_verify", Int32, _FfiHandle, _FfiHandle
    ](req.p, key.p)
    _need_true(
        rc == 1,
        PKI_BAD_SIGNATURE,
        function,
        "the self-signature does not verify",
    )
    var copy = List[UInt8](capacity=len(der))
    for i in range(len(der)):
        copy.append(der[i])
    return CertificateRequest(
        copy^,
        _subject_attribute_count(req),
        _first_common_name(req, function),
        _spki_der(key, function),
    )


def csr_parse_ffi(
    der: Span[UInt8, _], function: StaticString
) raises -> CertificateRequest:
    """The PKCS#10 request `der`, read once its self-signature checks.

    Raises `NotDer` (not one DER request, or bytes after it), `NotP256` (its
    key is not P-256) or `BadSignature` (the signature is not ECDSA with
    SHA-256, or does not verify)."""
    var start = _byte_ptr(der)
    var at = start
    # FFI-BOUNDARY: d2i_X509_REQ reads `der` through `at`, advances `at`, and
    # returns a new X509_REQ that `req` owns, or NULL.
    var req = _Req(
        external_call[
            "komira_awslc_d2i_X509_REQ",
            _FfiHandle,
            _FfiHandle,
            _FfiBytePtr,
            Int,
        ](_ffi_null(), _addr_of(at), len(der))
    )
    _ = _need(req.p, PKI_NOT_DER, function, "not one DER PKCS#10 request")
    _need_true(
        Int(at) - Int(start) == len(der),
        PKI_NOT_DER,
        function,
        "bytes follow the request",
    )
    return _read_request(req, der, function)


# -----------------------------------------------------------------------------
# Build.
# -----------------------------------------------------------------------------


def _signature_der(
    r_s: Array[UInt8, 64], function: StaticString
) raises -> List[UInt8]:
    """The DER ECDSA-Sig-Value (RFC 3279) of the signature `r_s` (r then s,
    32 big-endian bytes each), written by aws-lc."""
    var halves = List[UInt8](capacity=64)
    for i in range(64):
        halves.append(r_s[i])
    var bytes = Span(halves)
    # FFI-BOUNDARY: BN_bin2bn reads 32 bytes of `halves` (alive in this
    # frame) into a new BIGNUM that `r` (then `s`) owns.
    var r = _Bn(
        external_call[
            "komira_awslc_BN_bin2bn", _FfiHandle, _FfiByte, UInt, _FfiHandle
        ](_byte_ptr(bytes[0:32]), UInt(32), _ffi_null())
    )
    _ = _need(r.p, PKI_LIBRARY, function, "BN_bin2bn failed")
    var s = _Bn(
        external_call[
            "komira_awslc_BN_bin2bn", _FfiHandle, _FfiByte, UInt, _FfiHandle
        ](_byte_ptr(bytes[32:64]), UInt(32), _ffi_null())
    )
    _ = len(halves)  # `halves` is alive across both calls (pki_ffi.mojo)
    _ = _need(s.p, PKI_LIBRARY, function, "BN_bin2bn failed")
    # FFI-BOUNDARY: ECDSA_SIG_new returns a new ECDSA_SIG that `sig` owns.
    var sig = _EcdsaSig(external_call["komira_awslc_ECDSA_SIG_new", _FfiHandle]())
    _ = _need(sig.p, PKI_LIBRARY, function, "ECDSA_SIG_new failed")
    # FFI-BOUNDARY: on success ECDSA_SIG_set0 takes `r` and `s` over, so their
    # owners forget them; on failure they stay with their owners.
    var rc = external_call[
        "komira_awslc_ECDSA_SIG_set0",
        Int32,
        _FfiHandle,
        _FfiHandle,
        _FfiHandle,
    ](sig.p, r.p, s.p)
    _need_true(rc == 1, PKI_LIBRARY, function, "ECDSA_SIG_set0 failed")
    r.release()
    s.release()
    var out = _Bytes()
    var n = UInt(0)
    # SAFETY: `n` is this frame's, alive across the call, which writes it.
    var n_ptr = (
        UnsafePointer(to=n)
        .unsafe_mut_cast[False]()
        .unsafe_origin_cast[ImmStaticOrigin]()
    )
    # FFI-BOUNDARY: ECDSA_SIG_to_bytes allocates the DER into `out.p`, which
    # `out` frees, and writes its length into `n`.
    rc = external_call[
        "komira_awslc_ECDSA_SIG_to_bytes",
        Int32,
        _FfiBytePtr,
        UnsafePointer[UInt, ImmStaticOrigin],
        _FfiHandle,
    ](_addr_of(out.p), n_ptr, sig.p)
    _ = sig.p  # `sig` is alive across the call (pki_ffi.mojo, Ownership)
    _need_true(rc == 1, PKI_LIBRARY, function, "ECDSA_SIG_to_bytes failed")
    return _copy_out(out, Int(n))


def _sign_request(
    req: _Req, key: _Pkey, function: StaticString
) raises -> List[UInt8]:
    """Signs `req` with `key` (ECDSA P-256, SHA-256, RFC 6979 nonce) and
    returns its DER. Both are borrowed for the whole call."""
    var tbs = _Bytes()
    # FFI-BOUNDARY: i2d_re_X509_REQ_tbs allocates the DER of the request's
    # CertificationRequestInfo into `tbs.p`, which `tbs` frees.
    var n = external_call[
        "komira_awslc_i2d_re_X509_REQ_tbs", Int32, _FfiHandle, _FfiBytePtr
    ](req.p, _addr_of(tbs.p))
    _ = _need(
        tbs.p.bitcast[NoneType](),
        PKI_LIBRARY,
        function,
        "i2d_re_X509_REQ_tbs failed",
    )
    var info = _copy_out(tbs, Int(n))
    var scalar = _scalar(key, function)
    var r_s: Array[UInt8, 64]
    try:
        r_s = ecdsa_p256_sign_deterministic(Span(scalar), Span(info))
    except e:
        zeroize_list(scalar)
        raise e^
    zeroize_list(scalar)
    var signature = _signature_der(r_s, function)
    # FFI-BOUNDARY: X509_ALGOR_new returns a new X509_ALGOR that `algorithm`
    # owns; OBJ_nid2obj returns aws-lc's static object, which set0 takes and
    # which is never freed.
    var algorithm = _Algor(
        external_call["komira_awslc_X509_ALGOR_new", _FfiHandle]()
    )
    _ = _need(algorithm.p, PKI_LIBRARY, function, "X509_ALGOR_new failed")
    var oid = external_call["komira_awslc_OBJ_nid2obj", _FfiHandle, Int32](
        _NID_ECDSA_WITH_SHA256
    )
    var rc = external_call[
        "komira_awslc_X509_ALGOR_set0",
        Int32,
        _FfiHandle,
        _FfiHandle,
        Int32,
        _FfiHandle,
    ](algorithm.p, oid, _V_ASN1_UNDEF, _ffi_null())
    _need_true(rc == 1, PKI_LIBRARY, function, "X509_ALGOR_set0 failed")
    # FFI-BOUNDARY: the request takes copies of the algorithm and of the
    # signature bytes (`signature`, alive in this frame).
    rc = external_call[
        "komira_awslc_X509_REQ_set1_signature_algo",
        Int32,
        _FfiHandle,
        _FfiHandle,
    ](req.p, algorithm.p)
    _ = algorithm.p  # alive across the call (pki_ffi.mojo, Ownership)
    _need_true(rc == 1, PKI_LIBRARY, function, "set1_signature_algo failed")
    rc = external_call[
        "komira_awslc_X509_REQ_set1_signature_value",
        Int32,
        _FfiHandle,
        _FfiByte,
        UInt,
    ](req.p, _byte_ptr(Span(signature)), UInt(len(signature)))
    _ = len(signature)  # alive across the call (pki_ffi.mojo, Ownership)
    _need_true(rc == 1, PKI_LIBRARY, function, "set1_signature_value failed")
    var out = _Bytes()
    # FFI-BOUNDARY: i2d_X509_REQ allocates the DER into `out.p`, which `out`
    # frees.
    var m = external_call[
        "komira_awslc_i2d_X509_REQ", Int32, _FfiHandle, _FfiBytePtr
    ](req.p, _addr_of(out.p))
    _ = _need(
        out.p.bitcast[NoneType](), PKI_LIBRARY, function, "i2d_X509_REQ failed"
    )
    return _copy_out(out, Int(m))


def _fill_request(
    req: _Req, key: _Pkey, common_name: String, function: StaticString
) raises:
    """Sets the version, the subject (one commonName), the key and an empty
    extensionRequest attribute of `req`. Both are borrowed for the call."""
    # FFI-BOUNDARY: each setter keeps a copy (or a new reference) of what it
    # is given; the owners here keep theirs.
    var rc = external_call[
        "komira_awslc_X509_REQ_set_version", Int32, _FfiHandle, Int
    ](req.p, _X509_REQ_VERSION_1)
    _need_true(rc == 1, PKI_LIBRARY, function, "X509_REQ_set_version failed")
    var name = _common_name(common_name, function)
    rc = external_call[
        "komira_awslc_X509_REQ_set_subject_name",
        Int32,
        _FfiHandle,
        _FfiHandle,
    ](req.p, name.p)
    _ = name.p  # alive across the call (pki_ffi.mojo, Ownership)
    _need_true(rc == 1, PKI_LIBRARY, function, "set_subject_name failed")
    rc = external_call[
        "komira_awslc_X509_REQ_set_pubkey", Int32, _FfiHandle, _FfiHandle
    ](req.p, key.p)
    _need_true(rc == 1, PKI_LIBRARY, function, "X509_REQ_set_pubkey failed")
    # FFI-BOUNDARY: OPENSSL_sk_new_null returns a new empty stack that
    # `extensions` owns; X509_REQ_add_extensions encodes it and keeps no
    # pointer to it.
    var extensions = _Stack(
        external_call["komira_awslc_OPENSSL_sk_new_null", _FfiHandle]()
    )
    _ = _need(extensions.p, PKI_LIBRARY, function, "OPENSSL_sk_new_null failed")
    rc = external_call[
        "komira_awslc_X509_REQ_add_extensions",
        Int32,
        _FfiHandle,
        _FfiHandle,
    ](req.p, extensions.p)
    _ = extensions.p  # alive across the call (pki_ffi.mojo, Ownership)
    _need_true(rc == 1, PKI_LIBRARY, function, "add_extensions failed")


def csr_build_ffi(
    pkcs8: Span[UInt8, _], common_name: String, function: StaticString
) raises -> List[UInt8]:
    """The DER PKCS#10 request of the P-256 PKCS#8 key `pkcs8` for the
    subject commonName `common_name`, signed with the RFC 6979 nonce."""
    var key = _parse_pkcs8(pkcs8, function)
    # FFI-BOUNDARY: X509_REQ_new returns a new X509_REQ that `req` owns.
    var req = _Req(external_call["komira_awslc_X509_REQ_new", _FfiHandle]())
    _ = _need(req.p, PKI_LIBRARY, function, "X509_REQ_new failed")
    _fill_request(req, key, common_name, function)
    return _sign_request(req, key, function)
