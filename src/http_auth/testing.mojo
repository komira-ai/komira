# =============================================================================
# http_auth/testing.mojo: fixtures for tests of code that uses this
#   package: sign an RS256 or ES256 compact JWS with a test key, and publish
#   that key as a JWK Set.
# =============================================================================
#
# Tests of a bearer-JWT path need tokens whose signatures are VALID over
# hostile headers and claims; a token whose header was swapped after signing
# is refused by the signature check whatever the header gate does, so it
# proves nothing about the gate. These functions make such tokens from a
# PKCS#8 RSA key (for example one read through crypto's
# `rsa_pkcs8_der_from_pem`) or from a 32-byte P-256 scalar, with no network
# and no outside tool.
#
# RS256 signing is crypto's `rsa_sha256_sign`; the public half is read from
# the PKCS#8 DER with crypto's ASN.1 reader. ES256 signing is crypto's
# `ecdsa_p256_sign_deterministic` (RFC 6979, so a token is the same bytes
# every run); the public half is jose's `JwsSigner.es256` derivation, which
# also refuses a scalar outside 1..n-1. Nothing here verifies.
# =============================================================================

from crypto import rsa_sha256_sign
from crypto.cert.asn1 import der_parse_integer_to_bytes, der_parse_tlv
from crypto.ecdsa_p256 import ecdsa_p256_sign_deterministic
from encoding import base64_url_encode_nopad
from jose import JwsSigner
from secret_store import SecretValue


def sign_rs256_compact(
    header_json: String, payload_json: String, pkcs8_der: List[UInt8]
) raises -> String:
    """`b64url(header_json) . b64url(payload_json) . b64url(RS256 signature)`,
    signed over exactly those first two segments. The JSON texts are used
    verbatim, so a test can sign a header with a repeated key or any other
    shape it wants refused."""
    var h = base64_url_encode_nopad(Span(header_json.as_bytes()))
    var p = base64_url_encode_nopad(Span(payload_json.as_bytes()))
    var signing_input = h + String(".") + p
    var sig = rsa_sha256_sign(
        Span[UInt8, origin_of(pkcs8_der)](pkcs8_der), signing_input.as_bytes()
    )
    return (
        signing_input
        + String(".")
        + base64_url_encode_nopad(Span[UInt8, origin_of(sig)](sig))
    )


def _strip_leading_zeros(var b: List[UInt8]) -> List[UInt8]:
    var start = 0
    while start < len(b) - 1 and b[start] == UInt8(0):
        start += 1
    var out = List[UInt8]()
    for i in range(start, len(b)):
        out.append(b[i])
    return out^


def rsa_public_jwk_parts(pkcs8_der: List[UInt8]) raises -> Tuple[String, String]:
    """The base64url `n` and `e` of the RSA key in a PKCS#8 PrivateKeyInfo
    (RFC 5208: SEQUENCE { version, algorithm, OCTET STRING { RSAPrivateKey
    SEQUENCE { version, n, e, ... } } })."""
    var der = Span[UInt8, origin_of(pkcs8_der)](pkcs8_der)
    var outer = der_parse_tlv(der, 0)
    var version = der_parse_tlv(der, outer.value_pos)
    var algorithm = der_parse_tlv(der, version.end_pos)
    var octets = der_parse_tlv(der, algorithm.end_pos)
    var rsa_key = der_parse_tlv(der, octets.value_pos)
    var rsa_version = der_parse_tlv(der, rsa_key.value_pos)
    var n = der_parse_tlv(der, rsa_version.end_pos)
    var e = der_parse_tlv(der, n.end_pos)
    var n_bytes = _strip_leading_zeros(
        der_parse_integer_to_bytes(der[n.value_pos : n.value_pos + n.value_len])
    )
    var e_bytes = _strip_leading_zeros(
        der_parse_integer_to_bytes(der[e.value_pos : e.value_pos + e.value_len])
    )
    return (
        base64_url_encode_nopad(Span[UInt8, origin_of(n_bytes)](n_bytes)),
        base64_url_encode_nopad(Span[UInt8, origin_of(e_bytes)](e_bytes)),
    )


def rsa_jwk_json(pkcs8_der: List[UInt8], kid: String) raises -> String:
    """One RSA JWK object (`kty`, `alg` RS256, `use` sig, `kid`, `n`, `e`)
    for the public half of `pkcs8_der`."""
    var ne = rsa_public_jwk_parts(pkcs8_der)
    return (
        String('{"kty":"RSA","alg":"RS256","use":"sig","kid":"')
        + kid
        + String('","n":"')
        + ne[0]
        + String('","e":"')
        + ne[1]
        + String('"}')
    )


def rsa_jwks_json(pkcs8_der: List[UInt8], kid: String) raises -> String:
    """A JWK Set publishing the public half of `pkcs8_der` under `kid`."""
    return String('{"keys":[') + rsa_jwk_json(pkcs8_der, kid) + String("]}")


def sign_es256_compact(
    header_json: String, payload_json: String, scalar: List[UInt8]
) raises -> String:
    """`b64url(header_json) . b64url(payload_json) . b64url(r || s)`, the
    ES256 signature (RFC 7518 section 3.4) over exactly those first two
    segments under the 32-byte P-256 scalar `scalar`. The JSON texts are
    used verbatim, as `sign_rs256_compact` uses them. Raises for a scalar
    that is not 32 bytes."""
    if len(scalar) != 32:
        raise Error(String("http_auth: an ES256 test key is a 32-byte scalar"))
    var h = base64_url_encode_nopad(Span(header_json.as_bytes()))
    var p = base64_url_encode_nopad(Span(payload_json.as_bytes()))
    var signing_input = h + String(".") + p
    var rs = ecdsa_p256_sign_deterministic(
        Span[UInt8, origin_of(scalar)](scalar), signing_input.as_bytes()
    )
    var sig = List[UInt8]()
    for i in range(64):
        sig.append(rs[i])
    return (
        signing_input
        + String(".")
        + base64_url_encode_nopad(Span[UInt8, origin_of(sig)](sig))
    )


def ec_public_jwk_parts(scalar: List[UInt8]) raises -> Tuple[String, String]:
    """The base64url `x` and `y` (32 bytes each) of the P-256 public key of
    `scalar`. Raises as `JwsSigner.es256` does for a bad scalar."""
    var key = JwsSigner.es256(
        SecretValue(Span[UInt8, origin_of(scalar)](scalar))
    ).public_jwk()
    var x = key.x()
    var y = key.y()
    return (
        base64_url_encode_nopad(Span[UInt8, origin_of(x)](x)),
        base64_url_encode_nopad(Span[UInt8, origin_of(y)](y)),
    )


def ec_jwk_json(scalar: List[UInt8], kid: String) raises -> String:
    """One EC JWK object (`kty` EC, `crv` P-256, `alg` ES256, `use` sig,
    `kid`, `x`, `y`) for the public key of `scalar`."""
    var xy = ec_public_jwk_parts(scalar)
    return (
        String('{"kty":"EC","crv":"P-256","alg":"ES256","use":"sig","kid":"')
        + kid
        + String('","x":"')
        + xy[0]
        + String('","y":"')
        + xy[1]
        + String('"}')
    )


def ec_jwks_json(scalar: List[UInt8], kid: String) raises -> String:
    """A JWK Set publishing the public key of `scalar` under `kid`."""
    return String('{"keys":[') + ec_jwk_json(scalar, kid) + String("]}")
