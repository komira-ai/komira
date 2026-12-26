# =============================================================================
# crypto/cert/csr.mojo — PKCS#10 certificate requests (RFC 2986) over aws-lc
# =============================================================================
#
# `csr_parse` reads a request and checks its self-signature; `csr_build`
# makes one for a P-256 key. aws-lc does the parsing, the verifying and the
# encoding (crypto.internal.asm.csr_ffi). The key's bytes are lent to it, not
# copied.
# =============================================================================

from crypto.cert.p256_key import P256PrivateKey
from crypto.cert.pki_types import CertificateRequest
from crypto.internal.asm.csr_ffi import csr_build_ffi, csr_parse_ffi


def csr_parse(der: Span[UInt8, _]) raises -> CertificateRequest:
    """The DER PKCS#10 request `der`, once its self-signature is ECDSA with
    SHA-256 and verifies under the request's own P-256 key.

    Raises `NotDer` (not one DER request, or bytes after it), `NotP256` (the
    key is not P-256) or `BadSignature`."""
    return csr_parse_ffi(der, "csr_parse")


def csr_build(key: P256PrivateKey, common_name: String) raises -> List[UInt8]:
    """The DER PKCS#10 request of `key` for a subject of one commonName,
    `common_name` (a UTF8String), with an extensionRequest attribute listing
    no extension, signed with ECDSA P-256 and SHA-256.

    The nonce is RFC 6979's, so one key and one name give the same bytes
    every time."""
    return csr_build_ffi(Span(key._pkcs8), common_name, "csr_build")
