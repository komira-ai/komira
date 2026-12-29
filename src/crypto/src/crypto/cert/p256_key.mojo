# =============================================================================
# crypto/cert/p256_key.mojo — an ECDSA P-256 private key, in PKCS#8 and SEC1
# =============================================================================
#
# `P256PrivateKey` holds one P-256 private key as the PKCS#8 DER aws-lc
# writes for it, and wipes those bytes when it is dropped. Every operation
# hands the bytes to aws-lc (crypto.internal.asm.pki_ffi), which parses,
# generates and encodes the key; the PEM armor is `encoding`'s (RFC 7468).
#
# Forms read and written:
#   - PKCS#8 PrivateKeyInfo (RFC 5208), DER and PEM `PRIVATE KEY`;
#   - SEC1 ECPrivateKey (RFC 5915) naming its curve, PEM `EC PRIVATE KEY`;
#   - the public key as a DER SubjectPublicKeyInfo (RFC 5480).
# A key of another type or curve is refused (`NotP256`), and so is an
# encrypted PKCS#8 key (`NotDer`: its label is neither of the two above).
# =============================================================================

from encoding.pem import (
    PEM_LABEL_PRIVATE_KEY,
    pem_decode,
    pem_encode,
    pem_label,
)

from crypto.cert.pki_types import PKI_NOT_DER, pki_error
from crypto.internal.asm.pki_ffi import (
    p256_generate_pkcs8,
    p256_matches_certificate,
    p256_pkcs8_check,
    p256_pkcs8_from_sec1,
    p256_sec1_from_pkcs8,
    p256_spki_from_pkcs8,
)
from crypto.zeroize import zeroize_list


comptime PEM_LABEL_EC_PRIVATE_KEY: StaticString = "EC PRIVATE KEY"
"""The PEM label of a SEC1 ECPrivateKey (RFC 5915 section 4)."""


struct P256PrivateKey(Movable):
    """An ECDSA P-256 private key. Not copyable: it is moved, and its bytes
    are wiped when it is dropped."""

    var _pkcs8: List[UInt8]

    def __init__(out self, *, var _checked_pkcs8: List[UInt8]):
        """For this module only: the key whose PKCS#8 DER aws-lc wrote,
        `_checked_pkcs8`. Callers use `generate`, `from_pkcs8_der` or
        `from_pem`, which check the bytes."""
        self._pkcs8 = _checked_pkcs8^

    def __del__(deinit self):
        zeroize_list(self._pkcs8)

    @staticmethod
    def generate() raises -> P256PrivateKey:
        """A new key from aws-lc's random number generator."""
        return P256PrivateKey(
            _checked_pkcs8=p256_generate_pkcs8("P256PrivateKey.generate")
        )

    @staticmethod
    def from_pkcs8_der(der: Span[UInt8, _]) raises -> P256PrivateKey:
        """The key of the DER PKCS#8 PrivateKeyInfo `der`.

        Raises `NotDer` (not one PKCS#8 key, or bytes after it) or `NotP256`
        (another key type or curve)."""
        return P256PrivateKey(
            _checked_pkcs8=p256_pkcs8_check(der, "P256PrivateKey.from_pkcs8_der")
        )

    @staticmethod
    def from_pem(pem: String) raises -> P256PrivateKey:
        """The key of the first PEM block of `pem`: a PKCS#8 `PRIVATE KEY` or
        a SEC1 `EC PRIVATE KEY` naming its curve.

        Raises `NotDer` (a block of another label, or DER that is not one key
        of its form), `NotP256`, or `encoding`'s error for text that is not
        PEM."""
        comptime function = "P256PrivateKey.from_pem"
        var label = pem_label(pem)
        var der: List[UInt8]
        if label == PEM_LABEL_PRIVATE_KEY:
            der = pem_decode(pem, PEM_LABEL_PRIVATE_KEY)
            try:
                var checked = p256_pkcs8_check(Span(der), function)
                zeroize_list(der)
                return P256PrivateKey(_checked_pkcs8=checked^)
            except e:
                zeroize_list(der)
                raise e^
        if label == PEM_LABEL_EC_PRIVATE_KEY:
            der = pem_decode(pem, PEM_LABEL_EC_PRIVATE_KEY)
            try:
                var checked = p256_pkcs8_from_sec1(Span(der), function)
                zeroize_list(der)
                return P256PrivateKey(_checked_pkcs8=checked^)
            except e:
                zeroize_list(der)
                raise e^
        raise pki_error(
            PKI_NOT_DER,
            function,
            "the PEM block is neither PRIVATE KEY nor EC PRIVATE KEY",
        )

    def pkcs8_der(self) -> List[UInt8]:
        """The key as DER PKCS#8 (a copy, which the caller wipes)."""
        return self._pkcs8.copy()

    def pkcs8_pem(self) raises -> String:
        """The key as PEM `PRIVATE KEY` (PKCS#8)."""
        return pem_encode(PEM_LABEL_PRIVATE_KEY, Span(self._pkcs8))

    def sec1_pem(self) raises -> String:
        """The key as PEM `EC PRIVATE KEY` (SEC1, naming the curve, with the
        public key)."""
        var der = p256_sec1_from_pkcs8(
            Span(self._pkcs8), "P256PrivateKey.sec1_pem"
        )
        var pem = pem_encode(PEM_LABEL_EC_PRIVATE_KEY, Span(der))
        zeroize_list(der)
        return pem^

    def public_key_der(self) raises -> List[UInt8]:
        """The public key as a DER SubjectPublicKeyInfo (uncompressed
        point)."""
        return p256_spki_from_pkcs8(
            Span(self._pkcs8), "P256PrivateKey.public_key_der"
        )

    def matches_certificate(self, certificate_der: Span[UInt8, _]) raises -> Bool:
        """Whether this key is the private half of the key the DER X.509
        certificate `certificate_der` carries.

        Raises `NotDer` when the certificate is not one DER certificate."""
        return p256_matches_certificate(
            Span(self._pkcs8),
            certificate_der,
            "P256PrivateKey.matches_certificate",
        )
