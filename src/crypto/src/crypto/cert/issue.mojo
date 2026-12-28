# =============================================================================
# crypto/cert/issue.mojo — X.509 certificates signed with a P-256 key
# =============================================================================
#
# `certificate_sign` issues a certificate under an issuer certificate and its
# key; `certificate_self_sign` makes a self-signed one (a CA's own). aws-lc
# builds, encodes and signs the certificate
# (crypto.internal.asm.cert_sign_ffi); the fields are a `CertificateTemplate`
# (pki_types.mojo). The key's bytes are lent to aws-lc, not copied.
# =============================================================================

from crypto.cert.p256_key import P256PrivateKey
from crypto.cert.pki_types import CertificateTemplate
from crypto.internal.asm.cert_sign_ffi import (
    certificate_self_sign_ffi,
    certificate_sign_ffi,
)


def certificate_sign(
    template: CertificateTemplate,
    subject_public_key: Span[UInt8, _],
    issuer_key: P256PrivateKey,
    issuer_certificate: Span[UInt8, _],
) raises -> List[UInt8]:
    """The DER certificate of `template` for the P-256 key
    `subject_public_key` (a DER SubjectPublicKeyInfo, such as
    `CertificateRequest.public_key_der`), whose issuer is the subject of the
    DER certificate `issuer_certificate`, signed by `issuer_key` with ECDSA
    and SHA-256.

    Raises `BadField` (a field out of its range), `NotDer`, `NotP256`, or
    `KeyMismatch` when `issuer_key` is not the key of `issuer_certificate`."""
    return certificate_sign_ffi(
        template,
        subject_public_key,
        Span(issuer_key._pkcs8),
        issuer_certificate,
        "certificate_sign",
    )


def certificate_self_sign(
    template: CertificateTemplate, key: P256PrivateKey
) raises -> List[UInt8]:
    """The DER certificate of `template` for `key`, its issuer its own
    subject, signed by `key` with ECDSA and SHA-256.

    Raises `BadField` (a field out of its range)."""
    return certificate_self_sign_ffi(
        template, Span(key._pkcs8), "certificate_self_sign"
    )
