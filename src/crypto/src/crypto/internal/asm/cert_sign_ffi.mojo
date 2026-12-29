# =============================================================================
# crypto/internal/asm/cert_sign_ffi.mojo — X.509 certificates built and
# signed by aws-lc
# =============================================================================
#
# Backs `crypto.cert.certificate_sign` and `certificate_self_sign`
# (cert/issue.mojo). aws-lc builds the certificate (X509_new, X509_set_*),
# encodes every extension (X509V3_EXT_nconf_nid over fixed text for
# basicConstraints, keyUsage and extKeyUsage; X509_add1_ext_i2d over
# GENERAL_NAME objects for subjectAltName, so a name is never parsed as text
# and an IP address is its bytes, never a dotted or colon form), signs it
# (X509_sign, ECDSA with SHA-256) and writes the DER (i2d_X509). The fields are checked here first (`_check_template`).
#
# Ownership, checks and encapsulation: as pki_ffi.mojo.
# =============================================================================

from std.ffi import external_call
from std.memory import UnsafePointer

from crypto.cert.pki_types import (
    CertificateTemplate,
    PKI_BAD_FIELD,
    PKI_KEY_MISMATCH,
    PKI_LIBRARY,
)

from .pki_ffi import (
    _Bytes,
    _FfiByte,
    _FfiBytePtr,
    _FfiHandle,
    _Pkey,
    _X509,
    _addr_of,
    _byte_ptr,
    _common_name,
    _copy_out,
    _ffi_null,
    _need,
    _need_true,
    _parse_pkcs8,
    _parse_spki,
    _parse_x509,
)
from .sha256_ffi import _evp_sha256


comptime _NID_KEY_USAGE = Int32(83)  # NID_key_usage
comptime _NID_SUBJECT_ALT_NAME = Int32(85)  # NID_subject_alt_name
comptime _NID_BASIC_CONSTRAINTS = Int32(87)  # NID_basic_constraints
comptime _NID_EXT_KEY_USAGE = Int32(126)  # NID_ext_key_usage
comptime _GEN_DNS = Int32(2)  # GEN_DNS
comptime _GEN_URI = Int32(6)  # GEN_URI
comptime _GEN_IPADD = Int32(7)  # GEN_IPADD
comptime _X509_VERSION_3 = Int(2)  # X509_VERSION_3
comptime _X509V3_ADD_DEFAULT = UInt(0)  # X509V3_ADD_DEFAULT


# -----------------------------------------------------------------------------
# Owners (pki_ffi.mojo, "Owners").
# -----------------------------------------------------------------------------


struct _Time(Movable):
    """An ASN1_TIME, freed with ASN1_TIME_free."""

    var p: _FfiHandle

    def __init__(out self, p: _FfiHandle):
        self.p = p

    def __del__(deinit self):
        # FFI-BOUNDARY: this owner made the time (ASN1_TIME_set_posix) and
        # frees it; X509_set1_not* takes a copy.
        external_call["komira_awslc_ASN1_TIME_free", NoneType, _FfiHandle](
            self.p
        )


struct _Extension(Movable):
    """An X509_EXTENSION, freed with X509_EXTENSION_free."""

    var p: _FfiHandle

    def __init__(out self, p: _FfiHandle):
        self.p = p

    def __del__(deinit self):
        # FFI-BOUNDARY: this owner made the extension and frees it;
        # X509_add_ext takes a copy.
        external_call[
            "komira_awslc_X509_EXTENSION_free", NoneType, _FfiHandle
        ](self.p)


struct _GeneralNames(Movable):
    """A GENERAL_NAMES stack, freed with GENERAL_NAMES_free (which frees the
    names pushed onto it)."""

    var p: _FfiHandle

    def __init__(out self, p: _FfiHandle):
        self.p = p

    def __del__(deinit self):
        # FFI-BOUNDARY: this owner made the stack and frees it with every name
        # it took; X509_add1_ext_i2d encodes it and keeps no pointer.
        external_call["komira_awslc_GENERAL_NAMES_free", NoneType, _FfiHandle](
            self.p
        )


struct _GeneralName(Movable):
    """A GENERAL_NAME, freed with GENERAL_NAME_free unless a stack took it
    over."""

    var p: _FfiHandle

    def __init__(out self, p: _FfiHandle):
        self.p = p

    def release(mut self):
        """Forgets the name: a GENERAL_NAMES stack owns it now."""
        self.p = _ffi_null()

    def __del__(deinit self):
        # FFI-BOUNDARY: this owner made the name and frees it (with the string
        # set into it), unless `release` handed it to a stack.
        external_call["komira_awslc_GENERAL_NAME_free", NoneType, _FfiHandle](
            self.p
        )


struct _Asn1String(Movable):
    """An ASN1_STRING, freed with ASN1_STRING_free unless a GENERAL_NAME took
    it over."""

    var p: _FfiHandle

    def __init__(out self, p: _FfiHandle):
        self.p = p

    def release(mut self):
        """Forgets the string: a GENERAL_NAME owns it now."""
        self.p = _ffi_null()

    def __del__(deinit self):
        # FFI-BOUNDARY: this owner made the string and frees it, unless
        # `release` handed it to a GENERAL_NAME.
        external_call["komira_awslc_ASN1_STRING_free", NoneType, _FfiHandle](
            self.p
        )


# -----------------------------------------------------------------------------
# The fields, checked before aws-lc sees them.
# -----------------------------------------------------------------------------


def _is_ascii(text: String) -> Bool:
    """Whether every byte of `text` is below 0x80 (an IA5String)."""
    var bytes = text.as_bytes()
    for i in range(len(bytes)):
        if bytes[i] >= 0x80:
            return False
    return True


def _check_template(t: CertificateTemplate, function: StaticString) raises:
    """Raises `BadField` for a field out of its range."""
    _need_true(t.serial != 0, PKI_BAD_FIELD, function, "the serial number is 0")
    _need_true(
        t.not_before <= t.not_after,
        PKI_BAD_FIELD,
        function,
        "the validity ends before it starts",
    )
    if t.path_len:
        _need_true(
            t.is_ca,
            PKI_BAD_FIELD,
            function,
            "a path length is set on a certificate that is not a CA",
        )
        _need_true(
            t.path_len.value() >= 0,
            PKI_BAD_FIELD,
            function,
            "the path length is negative",
        )
    for i in range(len(t.uri_names)):
        _need_true(
            _is_ascii(t.uri_names[i]),
            PKI_BAD_FIELD,
            function,
            "a URI name is not ASCII",
        )
    for i in range(len(t.dns_names)):
        _need_true(
            _is_ascii(t.dns_names[i]),
            PKI_BAD_FIELD,
            function,
            "a DNS name is not ASCII",
        )
    for i in range(len(t.ip_addresses)):
        var n = len(t.ip_addresses[i])
        if n != 4 and n != 16:
            raise Error(
                String(PKI_BAD_FIELD)
                + ": "
                + String(function)
                + ": an IP address is "
                + String(n)
                + " bytes, not 4 (IPv4) or 16 (IPv6)"
            )


# -----------------------------------------------------------------------------
# Building.
# -----------------------------------------------------------------------------


def _c_text(text: String) -> List[UInt8]:
    """`text` as the bytes of a NUL-terminated C string."""
    var bytes = text.as_bytes()
    var out = List[UInt8](capacity=len(bytes) + 1)
    for i in range(len(bytes)):
        out.append(bytes[i])
    out.append(0)
    return out^


def _add_text_extension(
    cert: _X509, nid: Int32, text: String, function: StaticString
) raises:
    """Adds the extension `nid` that aws-lc encodes from `text`, which this
    file writes from fixed words only (no field of a template is text in
    it)."""
    var c_text = _c_text(text)
    # FFI-BOUNDARY: aws-lc reads the NUL-terminated `c_text` (alive in this
    # frame) and returns a new X509_EXTENSION that `extension` owns; NULL for
    # the config and the context is aws-lc's documented "none".
    var extension = _Extension(
        external_call[
            "komira_awslc_X509V3_EXT_nconf_nid",
            _FfiHandle,
            _FfiHandle,
            _FfiHandle,
            Int32,
            _FfiByte,
        ](_ffi_null(), _ffi_null(), nid, _byte_ptr(Span(c_text)))
    )
    _ = len(c_text)  # alive across the call (pki_ffi.mojo, Ownership)
    _ = _need(extension.p, PKI_LIBRARY, function, "X509V3_EXT_nconf_nid failed")
    # FFI-BOUNDARY: X509_add_ext appends a copy; both owners keep theirs.
    var rc = external_call[
        "komira_awslc_X509_add_ext", Int32, _FfiHandle, _FfiHandle, Int32
    ](cert.p, extension.p, Int32(-1))
    _ = extension.p  # alive across the call (pki_ffi.mojo, Ownership)
    _need_true(rc == 1, PKI_LIBRARY, function, "X509_add_ext failed")


def _set_string(
    value: _Asn1String, bytes: Span[UInt8, _], function: StaticString
) raises:
    """Sets the contents of `value` to `bytes`."""
    # FFI-BOUNDARY: ASN1_STRING_set copies `len(bytes)` bytes (borrowed by
    # this function) into `value`.
    var rc = external_call[
        "komira_awslc_ASN1_STRING_set", Int32, _FfiHandle, _FfiByte, Int
    ](value.p, _byte_ptr(bytes), len(bytes))
    _need_true(rc == 1, PKI_LIBRARY, function, "ASN1_STRING_set failed")


def _push_name(
    names: _GeneralNames, kind: Int32, text: String, function: StaticString
) raises:
    """Pushes onto `names` a GENERAL_NAME of `kind` holding `text` as an
    IA5String."""
    # FFI-BOUNDARY: ASN1_IA5STRING_new returns a new string that `value`
    # owns.
    var value = _Asn1String(
        external_call["komira_awslc_ASN1_IA5STRING_new", _FfiHandle]()
    )
    _ = _need(value.p, PKI_LIBRARY, function, "ASN1_IA5STRING_new failed")
    _set_string(value, text.as_bytes(), function)
    _push_value(names, kind, value^, function)


def _push_ip_address(
    names: _GeneralNames, address: List[UInt8], function: StaticString
) raises:
    """Pushes onto `names` an iPAddress GENERAL_NAME holding the bytes of
    `address` as an OCTET STRING."""
    # FFI-BOUNDARY: ASN1_OCTET_STRING_new returns a new string that `value`
    # owns.
    var value = _Asn1String(
        external_call["komira_awslc_ASN1_OCTET_STRING_new", _FfiHandle]()
    )
    _ = _need(value.p, PKI_LIBRARY, function, "ASN1_OCTET_STRING_new failed")
    _set_string(value, Span(address), function)
    _push_value(names, _GEN_IPADD, value^, function)


def _push_value(
    names: _GeneralNames,
    kind: Int32,
    var value: _Asn1String,
    function: StaticString,
) raises:
    """Pushes onto `names` a GENERAL_NAME of `kind` holding `value`, which
    the name takes over."""
    # FFI-BOUNDARY: GENERAL_NAME_new returns a new name that `name` owns;
    # GENERAL_NAME_set0_value takes `value` over, so its owner forgets it.
    var name = _GeneralName(
        external_call["komira_awslc_GENERAL_NAME_new", _FfiHandle]()
    )
    _ = _need(name.p, PKI_LIBRARY, function, "GENERAL_NAME_new failed")
    external_call[
        "komira_awslc_GENERAL_NAME_set0_value",
        NoneType,
        _FfiHandle,
        Int32,
        _FfiHandle,
    ](name.p, kind, value.p)
    value.release()
    # FFI-BOUNDARY: on success the stack takes `name` over, so its owner
    # forgets it; OPENSSL_sk_push returns 0 on failure, and `name` stays with
    # its owner.
    var count = external_call[
        "komira_awslc_OPENSSL_sk_push", UInt, _FfiHandle, _FfiHandle
    ](names.p, name.p)
    _need_true(count != 0, PKI_LIBRARY, function, "OPENSSL_sk_push failed")
    name.release()


def _add_alt_names(
    cert: _X509, t: CertificateTemplate, function: StaticString
) raises:
    """Adds the subjectAltName extension (non-critical): the URIs, then the
    DNS names, then the IP addresses."""
    # FFI-BOUNDARY: GENERAL_NAMES_new returns a new stack that `names` owns.
    var names = _GeneralNames(
        external_call["komira_awslc_GENERAL_NAMES_new", _FfiHandle]()
    )
    _ = _need(names.p, PKI_LIBRARY, function, "GENERAL_NAMES_new failed")
    for i in range(len(t.uri_names)):
        _push_name(names, _GEN_URI, t.uri_names[i], function)
    for i in range(len(t.dns_names)):
        _push_name(names, _GEN_DNS, t.dns_names[i], function)
    for i in range(len(t.ip_addresses)):
        _push_ip_address(names, t.ip_addresses[i], function)
    # FFI-BOUNDARY: aws-lc encodes `names` into a new extension of `cert` and
    # keeps no pointer to `names`.
    var rc = external_call[
        "komira_awslc_X509_add1_ext_i2d",
        Int32,
        _FfiHandle,
        Int32,
        _FfiHandle,
        Int32,
        UInt,
    ](cert.p, _NID_SUBJECT_ALT_NAME, names.p, Int32(0), _X509V3_ADD_DEFAULT)
    _ = names.p  # alive across the call (pki_ffi.mojo, Ownership)
    _need_true(rc == 1, PKI_LIBRARY, function, "X509_add1_ext_i2d failed")


def _basic_constraints_text(t: CertificateTemplate) -> String:
    """aws-lc's text for the basicConstraints of `t` (always critical)."""
    if not t.is_ca:
        return "critical,CA:FALSE"
    var text = String("critical,CA:TRUE")
    if t.path_len:
        text += ",pathlen:" + String(t.path_len.value())
    return text


def _key_usage_text(t: CertificateTemplate) -> String:
    """aws-lc's text for the keyUsage of `t` (critical), or "" for none."""
    var words = List[String]()
    if t.key_usage.digital_signature:
        words.append("digitalSignature")
    if t.key_usage.key_cert_sign:
        words.append("keyCertSign")
    if t.key_usage.crl_sign:
        words.append("cRLSign")
    if len(words) == 0:
        return ""
    return "critical," + String(",").join(words)


def _extended_key_usage_text(t: CertificateTemplate) -> String:
    """aws-lc's text for the extKeyUsage of `t` (non-critical), or "" for
    none."""
    var words = List[String]()
    if t.client_auth:
        words.append("clientAuth")
    if t.server_auth:
        words.append("serverAuth")
    return String(",").join(words)


def _set_time(
    cert: _X509, not_after: Bool, unix: Int64, function: StaticString
) raises:
    """Sets notBefore (or notAfter) of `cert` to the Unix time `unix`."""
    # FFI-BOUNDARY: ASN1_TIME_set_posix returns a new ASN1_TIME that `time`
    # owns, or NULL for a time outside the years 0 to 9999.
    var time = _Time(
        external_call[
            "komira_awslc_ASN1_TIME_set_posix", _FfiHandle, _FfiHandle, Int64
        ](_ffi_null(), unix)
    )
    _ = _need(
        time.p,
        PKI_BAD_FIELD,
        function,
        "the validity is outside the years 0 to 9999",
    )
    var rc: Int32
    # FFI-BOUNDARY: the setter keeps a copy; `time` keeps its own.
    if not_after:
        rc = external_call[
            "komira_awslc_X509_set1_notAfter", Int32, _FfiHandle, _FfiHandle
        ](cert.p, time.p)
    else:
        rc = external_call[
            "komira_awslc_X509_set1_notBefore", Int32, _FfiHandle, _FfiHandle
        ](cert.p, time.p)
    _ = time.p  # alive across the call (pki_ffi.mojo, Ownership)
    _need_true(rc == 1, PKI_LIBRARY, function, "X509_set1_not* failed")


def _fill(
    cert: _X509,
    t: CertificateTemplate,
    subject_key: _Pkey,
    function: StaticString,
) raises:
    """Sets every field of `cert` but its issuer: version 3, serial,
    validity, subject, key and extensions. All are borrowed for the call."""
    # FFI-BOUNDARY: each setter keeps a copy (or a new reference) of what it
    # is given; get_serialNumber returns the integer inside `cert`.
    var rc = external_call[
        "komira_awslc_X509_set_version", Int32, _FfiHandle, Int
    ](cert.p, _X509_VERSION_3)
    _need_true(rc == 1, PKI_LIBRARY, function, "X509_set_version failed")
    var serial = external_call[
        "komira_awslc_X509_get_serialNumber", _FfiHandle, _FfiHandle
    ](cert.p)
    rc = external_call[
        "komira_awslc_ASN1_INTEGER_set_uint64", Int32, _FfiHandle, UInt64
    ](serial, t.serial)
    _need_true(rc == 1, PKI_LIBRARY, function, "ASN1_INTEGER_set_uint64 failed")
    _set_time(cert, False, t.not_before, function)
    _set_time(cert, True, t.not_after, function)
    var name = _common_name(t.common_name, function)
    rc = external_call[
        "komira_awslc_X509_set_subject_name", Int32, _FfiHandle, _FfiHandle
    ](cert.p, name.p)
    _ = name.p  # alive across the call (pki_ffi.mojo, Ownership)
    _need_true(rc == 1, PKI_LIBRARY, function, "X509_set_subject_name failed")
    rc = external_call[
        "komira_awslc_X509_set_pubkey", Int32, _FfiHandle, _FfiHandle
    ](cert.p, subject_key.p)
    _need_true(rc == 1, PKI_LIBRARY, function, "X509_set_pubkey failed")
    _add_text_extension(
        cert, _NID_BASIC_CONSTRAINTS, _basic_constraints_text(t), function
    )
    var key_usage = _key_usage_text(t)
    if key_usage:
        _add_text_extension(cert, _NID_KEY_USAGE, key_usage, function)
    var extended_key_usage = _extended_key_usage_text(t)
    if extended_key_usage:
        _add_text_extension(
            cert, _NID_EXT_KEY_USAGE, extended_key_usage, function
        )
    if len(t.uri_names) + len(t.dns_names) + len(t.ip_addresses) > 0:
        _add_alt_names(cert, t, function)


def _set_issuer(cert: _X509, issuer: _X509, function: StaticString) raises:
    """Sets `cert`'s issuer to `issuer`'s subject (a copy). Both are borrowed
    for the call, so the name inside `issuer` stays alive."""
    # FFI-BOUNDARY: get_subject_name returns the name inside `issuer`; the
    # setter keeps a copy of it.
    var name = external_call[
        "komira_awslc_X509_get_subject_name", _FfiHandle, _FfiHandle
    ](issuer.p)
    var rc = external_call[
        "komira_awslc_X509_set_issuer_name", Int32, _FfiHandle, _FfiHandle
    ](cert.p, name)
    _need_true(rc == 1, PKI_LIBRARY, function, "X509_set_issuer_name failed")


def _sign(cert: _X509, key: _Pkey, function: StaticString) raises -> List[UInt8]:
    """Signs `cert` with `key` (ECDSA with SHA-256) and returns its DER."""
    # FFI-BOUNDARY: X509_sign writes the signature into `cert`; EVP_sha256 is
    # aws-lc's static method table, never freed.
    var n = external_call[
        "komira_awslc_X509_sign", Int32, _FfiHandle, _FfiHandle, _FfiHandle
    ](cert.p, key.p, _evp_sha256())
    _need_true(n > 0, PKI_LIBRARY, function, "X509_sign failed")
    var out = _Bytes()
    # FFI-BOUNDARY: i2d_X509 allocates the DER into `out.p`, which `out`
    # frees.
    var m = external_call["komira_awslc_i2d_X509", Int32, _FfiHandle, _FfiBytePtr](
        cert.p, _addr_of(out.p)
    )
    _ = _need(out.p.bitcast[NoneType](), PKI_LIBRARY, function, "i2d_X509 failed")
    return _copy_out(out, Int(m))


def _new_x509(function: StaticString) raises -> _X509:
    """A new, empty X509."""
    # FFI-BOUNDARY: X509_new returns a new X509 that the returned owner owns.
    var cert = _X509(external_call["komira_awslc_X509_new", _FfiHandle]())
    _ = _need(cert.p, PKI_LIBRARY, function, "X509_new failed")
    return cert^


def certificate_sign_ffi(
    t: CertificateTemplate,
    subject_public_key: Span[UInt8, _],
    issuer_pkcs8: Span[UInt8, _],
    issuer_certificate: Span[UInt8, _],
    function: StaticString,
) raises -> List[UInt8]:
    """The DER certificate of `t` for the P-256 SubjectPublicKeyInfo
    `subject_public_key`, issued by the certificate `issuer_certificate` and
    signed with its key `issuer_pkcs8`.

    Raises `BadField`, `NotDer` (a key or the issuer certificate is not one
    DER value), `NotP256` or `KeyMismatch` (the issuer key is not the issuer
    certificate's)."""
    _check_template(t, function)
    var subject_key = _parse_spki(subject_public_key, function)
    var issuer_key = _parse_pkcs8(issuer_pkcs8, function)
    var issuer = _parse_x509(issuer_certificate, function)
    # FFI-BOUNDARY: both objects stay their owners'; aws-lc compares the
    # issuer certificate's public key with the issuer key.
    var rc = external_call[
        "komira_awslc_X509_check_private_key", Int32, _FfiHandle, _FfiHandle
    ](issuer.p, issuer_key.p)
    _need_true(
        rc == 1,
        PKI_KEY_MISMATCH,
        function,
        "the issuer key is not the key of the issuer certificate",
    )
    var cert = _new_x509(function)
    _fill(cert, t, subject_key, function)
    _set_issuer(cert, issuer, function)
    return _sign(cert, issuer_key, function)


def certificate_self_sign_ffi(
    t: CertificateTemplate, pkcs8: Span[UInt8, _], function: StaticString
) raises -> List[UInt8]:
    """The DER certificate of `t` for the P-256 PKCS#8 key `pkcs8`, issued by
    itself (issuer = subject) and signed with that key."""
    _check_template(t, function)
    var key = _parse_pkcs8(pkcs8, function)
    var cert = _new_x509(function)
    _fill(cert, t, key, function)
    _set_issuer(cert, cert, function)
    return _sign(cert, key, function)
