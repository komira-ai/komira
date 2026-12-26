# =============================================================================
# jose/thumbprint.mojo: the two key ids a signer can name as its `kid`: the
#   JWK thumbprint (RFC 7638), the default, and the EC key id.
# =============================================================================
#
# THE THUMBPRINT (`jwk_thumbprint`, `KidForm.rfc7638_thumbprint()`).
# RFC 7638 section 3: the SHA-256 of a JSON object holding only the key's
# required public members, named in lexicographic order, with no whitespace,
# then base64url without padding (43 characters):
#
#   EC   {"crv":"P-256","kty":"EC","x":"...","y":"..."}  (RFC 7638 3.2)
#   OKP  {"crv":"Ed25519","kty":"OKP","x":"..."}         (RFC 8037 2)
#   RSA  {"e":"...","kty":"RSA","n":"..."}               (RFC 7638 3.2)
#
# `kid`, `alg`, `use` and `key_ops` are not part of it, so the same key gives
# the same thumbprint however it is published. Every value written is a
# fixed name or base64url text: nothing needs escaping.
#
# THE EC KEY ID (`ec_key_id`, `KidForm.ec_xy_sha256()`), for P-256 keys only:
# the SHA-256 of the 64-byte public key `x || y` (each coordinate 32 bytes,
# big-endian, leading zeros kept), base64url without padding, untruncated (43
# characters). It hashes the key bytes, not a JSON text, so a key set that
# names its keys this way and a signer that stamps the same id agree with no
# coordination and no stored id. A key of any other length is refused: an id
# for a key that cannot verify anything would hide the mistake.
#
# The two forms give different ids for one key; a `Keyring` refuses one key
# under both (keyring.mojo).
#
# ENCAPSULATION: a `Jwk` or a `Span[UInt8, _]` in, a `String` out. No pointer
# crosses this file's API, and every byte it reads is public key material.
# =============================================================================

from crypto import sha256
from encoding import base64_url_encode_nopad
from jwks import JWK_KTY_EC, JWK_KTY_OKP, JWK_KTY_RSA, Jwk


# The length of a P-256 public key `x || y`, the input of `ec_key_id`.
comptime JOSE_EC_P256_PUBLIC_KEY_BYTES: Int = 64
comptime _KID_FORM_THUMBPRINT: Int = 1
comptime _KID_FORM_EC_XY_SHA256: Int = 2


struct KidForm(ImplicitlyCopyable, Movable, Equatable):
    """Which key id a `JwsSigner` names as its `kid`: the RFC 7638
    thumbprint (the default) or, for ES256 only, the EC key id (see the file
    header)."""

    var _code: Int

    def __init__(out self, *, _code: Int):
        self._code = _code

    @staticmethod
    def rfc7638_thumbprint() -> KidForm:
        """The JWK thumbprint (RFC 7638), for every key type."""
        return KidForm(_code=_KID_FORM_THUMBPRINT)

    @staticmethod
    def ec_xy_sha256() -> KidForm:
        """`base64url(SHA-256(x || y))` of a P-256 key (`ec_key_id`)."""
        return KidForm(_code=_KID_FORM_EC_XY_SHA256)

    def __eq__(self, other: Self) -> Bool:
        return self._code == other._code

    def __ne__(self, other: Self) -> Bool:
        return self._code != other._code


def ec_key_id(xy: Span[UInt8, _]) raises -> String:
    """The EC key id of the P-256 public key `xy` (`x || y`, 64 bytes):
    `base64url(SHA-256(xy))` without padding, untruncated. Raises
    `JoseError: ...` for any other length."""
    if len(xy) != JOSE_EC_P256_PUBLIC_KEY_BYTES:
        raise Error(
            "JoseError: an EC key id is taken over a 64-byte P-256 public key"
            " (x || y)"
        )
    var digest = sha256(xy)
    return base64_url_encode_nopad(Span[UInt8, origin_of(digest)](digest))


def _member(name: String, value: String) -> String:
    return String('"') + name + '":"' + value + '"'


def _b64(b: List[UInt8]) -> String:
    return base64_url_encode_nopad(Span(b))


def thumbprint_input(key: Jwk) raises -> String:
    """The RFC 7638 JSON object hashed for `key`'s thumbprint. Raises
    `JoseError: ...` for a key type other than EC, OKP and RSA."""
    var kty = key.kty()
    if kty == JWK_KTY_EC:
        return (
            String("{")
            + _member("crv", key.crv())
            + ","
            + _member("kty", kty)
            + ","
            + _member("x", _b64(key.x()))
            + ","
            + _member("y", _b64(key.y()))
            + "}"
        )
    if kty == JWK_KTY_OKP:
        return (
            String("{")
            + _member("crv", key.crv())
            + ","
            + _member("kty", kty)
            + ","
            + _member("x", _b64(key.x()))
            + "}"
        )
    if kty == JWK_KTY_RSA:
        return (
            String("{")
            + _member("e", _b64(key.e()))
            + ","
            + _member("kty", kty)
            + ","
            + _member("n", _b64(key.n()))
            + "}"
        )
    raise Error("JoseError: the key type has no thumbprint here")


def jwk_thumbprint(key: Jwk) raises -> String:
    """The RFC 7638 SHA-256 thumbprint of `key`, base64url without padding.
    Raises as `thumbprint_input` does."""
    var digest = sha256(thumbprint_input(key).as_bytes())
    return base64_url_encode_nopad(Span[UInt8, origin_of(digest)](digest))
