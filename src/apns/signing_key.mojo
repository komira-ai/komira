# =============================================================================
# apns/signing_key.mojo -- the APNs signing key (a team's `.p8` auth key)
#   and the provider token it signs.
# =============================================================================
#
# APNs token-based authentication: every request carries
#
#   authorization: bearer <provider token>
#
# where the provider token is a JWT signed with ES256 by the team's APNs auth
# key:
#
#   header  {"alg":"ES256","kid":"<key id>"}
#   claims  {"iss":"<team id>","iat":<Unix seconds>}
#
# and nothing else: APNs reads exactly these members.
#
# THE KEY FILE. `ApnsSigningKey.from_p8(p8, key_id, team_id)` reads the
# `.p8` Apple's developer account hands out: one PEM `PRIVATE KEY` block
# holding a PKCS#8 PrivateKeyInfo (RFC 5208), version 0, whose algorithm is
# id-ecPublicKey on prime256v1, and whose key is an RFC 5915 ECPrivateKey:
# version 1, a 32-byte private key, then optionally the curve ([0],
# prime256v1) and optionally the public key ([1]), which must be the private
# key's own. The private key must be a scalar from 1 to n - 1. Nothing
# after these is read: not the PrivateKeyInfo's optional attributes, and not
# bytes after the ECPrivateKey's public key.
#
# `key_id` and `team_id` are the identifiers the developer account shows
# for the key and for the team: each exactly ten ASCII capital letters and
# digits. A value of another shape is refused, so a bundle id or a file path
# passed in the wrong place stops the boot instead of signing tokens APNs
# refuses.
#
# Every refusal raises `apns: <fixed text>`. No text holds a byte of the key
# file, the key, or either identifier.
#
# WHY NOT jose's JwsSigner: its `kid` is always a function of the public key
# (a thumbprint), so a token can never name a key it was not signed with.
# APNs requires the key id Apple assigned, which is not derived from the key.
#
# ENCAPSULATION: `SecretValue` and `String` in, `String` out; no pointer
# crosses this file's API. The scalar lives in a zeroizing `SecretValue`.
# The decoded DER is wiped on every path; the scalar is checked in place and
# copied out of it only once every check passed, and that copy is wiped once
# it is in the `SecretValue`.
# =============================================================================

from crypto import zeroize_list
from crypto.cert.asn1 import DerTlv, der_parse_tlv
from crypto.ecdsa_p256 import (
    ecdsa_p256_generate_pubkey,
    ecdsa_p256_sign_deterministic,
)
from encoding import base64_url_encode_nopad, pem_decode
from json import write_i64_dec, write_json_string
from secret_store import SecretValue


# The length of an APNs key id and of a team id.
comptime APNS_ID_LEN: Int = 10

comptime _SCALAR_LEN: Int = 32

# The DER identifier octets this file reads.
comptime _DER_SEQUENCE: UInt8 = 0x30
comptime _DER_INTEGER: UInt8 = 0x02
comptime _DER_BIT_STRING: UInt8 = 0x03
comptime _DER_OCTET_STRING: UInt8 = 0x04
comptime _DER_CONTEXT_0: UInt8 = 0xA0
comptime _DER_CONTEXT_1: UInt8 = 0xA1


def _refuse(reason: String) -> Error:
    return Error(String("apns: ") + reason)


def _ec_p256_algorithm() -> List[UInt8]:
    """The contents of the AlgorithmIdentifier SEQUENCE of a P-256 key:
    OID id-ecPublicKey (1.2.840.10045.2.1), then OID prime256v1
    (1.2.840.10045.3.1.7)."""
    var out = List[UInt8]()
    for b in [
        0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01,
        0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07,
    ]:
        out.append(UInt8(b))
    return out^


def _prime256v1_oid() -> List[UInt8]:
    """OID prime256v1 as a whole TLV: the contents of ECPrivateKey's [0]."""
    var out = List[UInt8]()
    for b in [
        0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07,
    ]:
        out.append(UInt8(b))
    return out^


def _p256_order() -> List[UInt8]:
    """The order n of the P-256 group, big-endian (SEC 2 section 2.4.2)."""
    var out = List[UInt8]()
    for b in [
        0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00,
        0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
        0xBC, 0xE6, 0xFA, 0xAD, 0xA7, 0x17, 0x9E, 0x84,
        0xF3, 0xB9, 0xCA, 0xC2, 0xFC, 0x63, 0x25, 0x51,
    ]:
        out.append(UInt8(b))
    return out^


def check_apns_identifier(value: String, what: String) raises:
    """Refuse `value` (named `what` in the message) unless it is exactly ten
    ASCII capital letters and digits."""
    var b = value.as_bytes()
    if len(b) != APNS_ID_LEN:
        raise _refuse(what + " is not 10 characters")
    for i in range(len(b)):
        var c = b[i]
        var ok = (c >= UInt8(ord("A")) and c <= UInt8(ord("Z"))) or (
            c >= UInt8(ord("0")) and c <= UInt8(ord("9"))
        )
        if not ok:
            raise _refuse(what + " holds a character outside [A-Z0-9]")


def _tlv(
    der: Span[UInt8, _], pos: Int, end: Int, identifier: UInt8, what: String
) raises -> DerTlv:
    """The TLV at `pos`, refused as `what` unless its identifier octet is
    `identifier`, its length parses, and it ends by `end`."""
    if pos >= end or der[pos] != identifier:
        raise _refuse(what)
    var tlv: DerTlv
    try:
        tlv = der_parse_tlv(der, pos)
    except:
        raise _refuse(what)
    if tlv.end_pos > end:
        raise _refuse(what)
    return tlv


def _contents_are(
    der: Span[UInt8, _], tlv: DerTlv, want: List[UInt8]
) -> Bool:
    """Whether the contents of `tlv` are exactly `want`."""
    if tlv.value_len != len(want):
        return False
    for i in range(len(want)):
        if der[tlv.value_pos + i] != want[i]:
            return False
    return True


def _scalar_in_range(d: Span[UInt8, _]) -> Bool:
    """Whether the 32-byte big-endian `d` is from 1 to n - 1. AWS-LC would
    reduce a larger value modulo n and sign with another key than the file
    names.

    Constant time: every byte of `d` is read, and no branch depends on it.
    `d < n` is the borrow out of `d - n`, from the least significant byte
    up; `d != 0` is the OR of every byte."""
    var order = _p256_order()
    var any_bit = UInt8(0)
    var borrow = 0
    for k in range(_SCALAR_LEN):
        var i = _SCALAR_LEN - 1 - k
        any_bit |= d[i]
        # diff is in -256..255; bit 8 of its two's complement is set
        # exactly when it is negative.
        var diff = Int(d[i]) - Int(order[i]) - borrow
        borrow = (diff >> 8) & 1
    return (any_bit != UInt8(0)) & (borrow == 1)


def _p8_scalar(der: Span[UInt8, _]) raises -> List[UInt8]:
    """The 32-byte private key of the PKCS#8 P-256 key `der` (the file
    header says what is read). The caller wipes the list it returns."""
    var n = len(der)
    var outer = _tlv(
        der, 0, n, _DER_SEQUENCE, "the .p8 is not a PKCS#8 PrivateKeyInfo"
    )
    if outer.end_pos != n:
        raise _refuse("the .p8 holds bytes after its PrivateKeyInfo")
    var version = _tlv(
        der,
        outer.value_pos,
        outer.end_pos,
        _DER_INTEGER,
        "the .p8 has no PrivateKeyInfo version",
    )
    if version.value_len != 1 or der[version.value_pos] != UInt8(0):
        raise _refuse("the .p8's PrivateKeyInfo version is not 0")
    var algorithm = _tlv(
        der,
        version.end_pos,
        outer.end_pos,
        _DER_SEQUENCE,
        "the .p8 has no private key algorithm",
    )
    if not _contents_are(der, algorithm, _ec_p256_algorithm()):
        raise _refuse("the .p8 does not hold an EC key on P-256")
    var key = _tlv(
        der,
        algorithm.end_pos,
        outer.end_pos,
        _DER_OCTET_STRING,
        "the .p8 has no private key",
    )
    var ec = _tlv(
        der,
        key.value_pos,
        key.end_pos,
        _DER_SEQUENCE,
        "the .p8's private key is not an ECPrivateKey",
    )
    var ec_version = _tlv(
        der,
        ec.value_pos,
        ec.end_pos,
        _DER_INTEGER,
        "the .p8's ECPrivateKey has no version",
    )
    if ec_version.value_len != 1 or der[ec_version.value_pos] != UInt8(1):
        raise _refuse("the .p8's ECPrivateKey version is not 1")
    var d = _tlv(
        der,
        ec_version.end_pos,
        ec.end_pos,
        _DER_OCTET_STRING,
        "the .p8's ECPrivateKey has no private key",
    )
    if d.value_len != _SCALAR_LEN:
        raise _refuse("the .p8's private key is not 32 bytes")
    # Every check reads the private key in place; it is copied out only
    # after the last one passed, so no refusal leaves a copy to wipe.
    var d_lo = d.value_pos
    var d_hi = d.value_pos + _SCALAR_LEN
    if not _scalar_in_range(der[d_lo:d_hi]):
        raise _refuse("the .p8's private key is not a scalar from 1 to n - 1")

    var at = d.end_pos
    if at < ec.end_pos and der[at] == _DER_CONTEXT_0:
        var params = _tlv(
            der, at, ec.end_pos, _DER_CONTEXT_0, "the .p8's curve is unreadable"
        )
        if not _contents_are(der, params, _prime256v1_oid()):
            raise _refuse("the .p8's curve is not P-256")
        at = params.end_pos
    if at < ec.end_pos:
        var public = _tlv(
            der,
            at,
            ec.end_pos,
            _DER_CONTEXT_1,
            "the .p8's ECPrivateKey holds an unknown field",
        )
        var bits = _tlv(
            der,
            public.value_pos,
            public.end_pos,
            _DER_BIT_STRING,
            "the .p8's public key is unreadable",
        )
        # The BIT STRING holds 0 unused bits, the uncompressed-point byte
        # 0x04, then x || y.
        var xy = ecdsa_p256_generate_pubkey(der[d_lo:d_hi])
        var want = List[UInt8](capacity=66)
        want.append(0x00)
        want.append(0x04)
        for i in range(64):
            want.append(xy[i])
        if not _contents_are(der, bits, want):
            raise _refuse(
                "the .p8's public key is not the one of its private key"
            )
    var scalar = List[UInt8](capacity=_SCALAR_LEN)
    for i in range(d_lo, d_hi):
        scalar.append(der[i])
    return scalar^


struct ApnsSigningKey(Movable):
    """A team's APNs auth key: the P-256 private key of its `.p8` file, the
    key id Apple assigned to it, and the team id. It signs provider tokens
    (`provider_token`)."""

    var _scalar: SecretValue
    var _key_id: String
    var _team_id: String

    def __init__(
        out self,
        *,
        var _scalar: SecretValue,
        var _key_id: String,
        var _team_id: String,
    ):
        self._scalar = _scalar^
        self._key_id = _key_id^
        self._team_id = _team_id^

    @staticmethod
    def from_p8(
        p8: SecretValue, key_id: String, team_id: String
    ) raises -> ApnsSigningKey:
        """The key in the `.p8` file's bytes `p8`, with its `key_id` and the
        `team_id`. Raises `apns: ...` for an identifier that is not ten
        capital letters and digits, and for a file that is not one PEM
        `PRIVATE KEY` block holding a PKCS#8 P-256 key whose private key is
        from 1 to n - 1 (and whose public key, when given, is its own)."""
        check_apns_identifier(key_id, String("the key id"))
        check_apns_identifier(team_id, String("the team id"))
        var der: List[UInt8]
        try:
            der = pem_decode(p8.revealed_bytes(), "PRIVATE KEY")
        except:
            raise _refuse("the .p8 is not one PEM PRIVATE KEY block")
        var scalar: List[UInt8]
        try:
            scalar = _p8_scalar(Span(der))
        except e:
            zeroize_list(der)
            raise e^
        zeroize_list(der)
        var secret = SecretValue(Span(scalar))
        zeroize_list(scalar)
        return ApnsSigningKey(
            _scalar=secret^, _key_id=key_id.copy(), _team_id=team_id.copy()
        )

    def key_id(self) -> String:
        """The key id every provider token names as `kid`."""
        return self._key_id.copy()

    def team_id(self) -> String:
        """The team id every provider token names as `iss`."""
        return self._team_id.copy()

    def provider_token(self, issued_at: Int64) raises -> String:
        """The provider token issued at `issued_at` (Unix seconds): the
        compact JWS of `{"iss":"<team id>","iat":<issued_at>}` under the
        header `{"alg":"ES256","kid":"<key id>"}`, signed with the key's
        deterministic ECDSA (RFC 6979), so one key and one time give one
        token."""
        var header = List[UInt8]()
        header.extend(Span(String('{"alg":"ES256","kid":').as_bytes()))
        write_json_string(header, self._key_id)
        header.append(0x7D)  # '}'
        var claims = List[UInt8]()
        claims.extend(Span(String('{"iss":').as_bytes()))
        write_json_string(claims, self._team_id)
        claims.extend(Span(String(',"iat":').as_bytes()))
        write_i64_dec(claims, issued_at)
        claims.append(0x7D)  # '}'
        var signing_input = (
            base64_url_encode_nopad(Span(header))
            + "."
            + base64_url_encode_nopad(Span(claims))
        )
        var rs = ecdsa_p256_sign_deterministic(
            self._scalar.revealed_bytes(), signing_input.as_bytes()
        )
        var sig = List[UInt8](capacity=64)
        for i in range(64):
            sig.append(rs[i])
        return signing_input + "." + base64_url_encode_nopad(Span(sig))
