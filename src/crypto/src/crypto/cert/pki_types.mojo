# =============================================================================
# crypto/cert/pki_types.mojo — the values certificate issuing takes and returns
# =============================================================================
#
# The types and refusals of the issuing side of `crypto.cert`: a parsed
# PKCS#10 request (csr.mojo), the fields of a certificate to sign
# (issue.mojo), and the error kinds both raise. No FFI here: the aws-lc calls
# are `crypto.internal.asm.pki_ffi`, `csr_ffi` and `cert_sign_ffi`.
#
# Every refusal is an `Error` whose message is `<kind>: <function>: <what>`,
# where <kind> is one of the `PKI_*` names below. A message never holds a byte
# of the input: the input is often a private key.
# =============================================================================


comptime PKI_NOT_DER: StaticString = "NotDer"
"""The input is not one DER (or PEM) value of the kind asked for, or bytes
follow it."""

comptime PKI_NOT_P256: StaticString = "NotP256"
"""The key is not an ECDSA key on the curve P-256."""

comptime PKI_BAD_SIGNATURE: StaticString = "BadSignature"
"""A request's self-signature is not ECDSA with SHA-256, or does not verify
under the request's own key."""

comptime PKI_KEY_MISMATCH: StaticString = "KeyMismatch"
"""The private key is not the key of the certificate it is used with."""

comptime PKI_BAD_FIELD: StaticString = "BadField"
"""A field of a certificate to sign is out of its range."""

comptime PKI_LIBRARY: StaticString = "LibraryFailure"
"""aws-lc failed in a step that no input makes fail (an allocation, say)."""


def pki_error(
    kind: StaticString, function: StaticString, what: StaticString
) -> Error:
    """The refusal `<kind>: <function>: <what>`."""
    return Error(String(kind) + ": " + String(function) + ": " + String(what))


struct CertificateRequest(Copyable, Movable):
    """A PKCS#10 certificate request (RFC 2986) whose self-signature has been
    checked: ECDSA with SHA-256 under its own P-256 key.

    `subject_attribute_count` is the number of attributes of the subject name
    (each relative distinguished name counted by its attributes), and
    `subject_common_name` is the first commonName among them, as UTF-8, or
    `None` when there is none. `public_key_der` is the request's key as a DER
    SubjectPublicKeyInfo, with the point uncompressed. `der` is the request
    as given.
    """

    var der: List[UInt8]
    var subject_attribute_count: Int
    var subject_common_name: Optional[String]
    var public_key_der: List[UInt8]

    def __init__(
        out self,
        var der: List[UInt8],
        subject_attribute_count: Int,
        var subject_common_name: Optional[String],
        var public_key_der: List[UInt8],
    ):
        """The request `der`, with the fields read from it."""
        self.der = der^
        self.subject_attribute_count = subject_attribute_count
        self.subject_common_name = subject_common_name^
        self.public_key_der = public_key_der^


@fieldwise_init
struct KeyUsage(Copyable, Movable):
    """The keyUsage bits (RFC 5280 section 4.2.1.3) a certificate carries.
    With none set the certificate has no keyUsage extension; with any set the
    extension is marked critical."""

    var digital_signature: Bool
    var key_cert_sign: Bool
    var crl_sign: Bool


struct CertificateTemplate(Copyable, Movable):
    """The fields of an X.509 v3 certificate to sign (RFC 5280).

    - `serial`: the serial number, at least 1.
    - `not_before`, `not_after`: the validity, in Unix seconds, both ends
      included; `not_before` is at most `not_after`. aws-lc writes a year
      before 2050 as UTCTime and a later one as GeneralizedTime.
    - `common_name`: the subject, one commonName as a UTF8String.
    - `uri_names`, `dns_names`, `ip_addresses`: the subjectAltName
      extension (non-critical), the URIs first, then the DNS names, then the
      IP addresses, each in list order; all three empty means no such
      extension. Each URI and DNS name is ASCII (an IA5String). Each IP
      address is in network byte order, 4 bytes (IPv4) or 16 bytes (IPv6),
      written as an iPAddress (RFC 5280 section 4.2.1.6).
    - `is_ca`, `path_len`: the basicConstraints extension, always written and
      marked critical; `path_len` is for a CA only and is at least 0.
    - `key_usage`: the keyUsage extension (see `KeyUsage`).
    - `client_auth`, `server_auth`: the extKeyUsage extension (non-critical)
      naming those purposes, client first; neither means no such extension.

    The issuer is the issuer certificate's subject (or the subject, for a
    self-signed certificate), and the signature is ECDSA with SHA-256.
    """

    var serial: UInt64
    var not_before: Int64
    var not_after: Int64
    var common_name: String
    var uri_names: List[String]
    var dns_names: List[String]
    var ip_addresses: List[List[UInt8]]
    var is_ca: Bool
    var path_len: Optional[Int]
    var key_usage: KeyUsage
    var client_auth: Bool
    var server_auth: Bool

    def __init__(
        out self,
        serial: UInt64,
        not_before: Int64,
        not_after: Int64,
        var common_name: String,
    ):
        """A certificate for `common_name` with that serial and validity, not
        a CA, with no subjectAltName, no keyUsage and no extKeyUsage."""
        self.serial = serial
        self.not_before = not_before
        self.not_after = not_after
        self.common_name = common_name^
        self.uri_names = List[String]()
        self.dns_names = List[String]()
        self.ip_addresses = List[List[UInt8]]()
        self.is_ca = False
        self.path_len = None
        self.key_usage = KeyUsage(False, False, False)
        self.client_auth = False
        self.server_auth = False
