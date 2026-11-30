# =============================================================================
# apns/tests/test_apns_signing_key.mojo
# =============================================================================
#
# The signing key and its provider token. The `.p8` files are built here, in
# DER and then PEM, around the P-256 key of RFC 6979 appendix A.2.5 (a
# published test key), so no key file is committed and each malformed
# variant differs from a good file in one field.
#
#   test_a_good_key_signs_a_provider_token_apns_reads
#       the token's header and claims byte for byte (`alg`, `kid`; `iss`,
#       `iat`; nothing else), the signature verifying under the key's public
#       point, one time giving one token and another time another, and the
#       four ECPrivateKey forms (curve and public key each present or not)
#       signing the same token.
#   test_a_signing_key_failure_raises
#       every refusal of the key file and of the two identifiers, each by
#       its exact message (which holds no byte of the input), and the
#       accepting side of each boundary: the scalars 1 and n - 1,
#       identifiers of exactly ten characters, and bytes the parser does not
#       read (after the public key, the PrivateKeyInfo's attributes).
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from crypto.ecdsa_p256 import ecdsa_p256_verify
from encoding import base64_url_decode_nopad, hex_decode, pem_encode
from secret_store import SecretValue

from apns import ApnsSigningKey


comptime _KEY_ID = "ABC123DEFG"
comptime _TEAM_ID = "DEF123GHIJ"

# RFC 6979 appendix A.2.5: the private key x and the public key (Ux, Uy).
comptime _D = "C9AFA9D845BA75166B5C215767B1D6934E50C3DB36E89B127B8A622B120F6721"
comptime _UX = "60FED4BA255A9D31C961EB74C6356D68C049B8923B61FA6CE669622E60F29FB6"
comptime _UY = "7903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E9F5177A3C294D4462299"
# The public point of the private key 1 (the P-256 generator): another
# key's public key.
comptime _GX = "6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296"
comptime _GY = "4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5"
comptime _N = "FFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551"
comptime _N_MINUS_1 = "FFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632550"
comptime _ONE = "0000000000000000000000000000000000000000000000000000000000000001"
comptime _ZERO = "0000000000000000000000000000000000000000000000000000000000000000"

comptime _EC_ALG = "06072A8648CE3D020106082A8648CE3D030107"
comptime _RSA_ALG = "06092A864886F70D0101010500"
# id-ecPublicKey on secp384r1.
comptime _P384_ALG = "06072A8648CE3D020106052B81040022"
comptime _P256_OID = "06082A8648CE3D030107"
comptime _P384_OID = "06052B81040022"


# -----------------------------------------------------------------------------
# Building key files.
# -----------------------------------------------------------------------------


def _hex(s: String) raises -> List[UInt8]:
    return hex_decode(s.as_bytes())


def _cat(a: List[UInt8], b: List[UInt8]) -> List[UInt8]:
    var out = a.copy()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _tlv(identifier: UInt8, contents: List[UInt8]) -> List[UInt8]:
    """One DER TLV, its length in the short form or one or two octets."""
    var out = List[UInt8]()
    out.append(identifier)
    var n = len(contents)
    if n < 128:
        out.append(UInt8(n))
    elif n < 256:
        out.append(0x81)
        out.append(UInt8(n))
    else:
        out.append(0x82)
        out.append(UInt8(n >> 8))
        out.append(UInt8(n & 0xFF))
    for i in range(n):
        out.append(contents[i])
    return out^


def _bits(x: String, y: String) raises -> List[UInt8]:
    """The ECPrivateKey [1] field for the public point (x, y)."""
    var point = _cat(_hex("0004"), _cat(_hex(x), _hex(y)))
    return _tlv(0xA1, _tlv(0x03, point))


def _ec_key(
    d: String, curve: Bool, public: Bool
) raises -> List[UInt8]:
    """An ECPrivateKey: version 1, the private key `d`, then the curve and
    the public key (of the RFC 6979 key) when asked for."""
    var inner = _cat(_hex("020101"), _tlv(0x04, _hex(d)))
    if curve:
        inner = _cat(inner, _tlv(0xA0, _hex(_P256_OID)))
    if public:
        inner = _cat(inner, _bits(_UX, _UY))
    return _tlv(0x30, inner)


def _pkcs8(alg: String, ec_key: List[UInt8]) raises -> List[UInt8]:
    """A PrivateKeyInfo, version 0, of the algorithm contents `alg` and the
    ECPrivateKey DER `ec_key`."""
    var inner = _cat(_hex("020100"), _tlv(0x30, _hex(alg)))
    inner = _cat(inner, _tlv(0x04, ec_key))
    return _tlv(0x30, inner)


def _p8(der: List[UInt8]) raises -> SecretValue:
    return SecretValue.from_string(pem_encode("PRIVATE KEY", Span(der)))


def _good_der() raises -> List[UInt8]:
    return _pkcs8(_EC_ALG, _ec_key(_D, True, True))


def _refusal_of(p8: SecretValue, key_id: String, team_id: String) -> String:
    try:
        _ = ApnsSigningKey.from_p8(p8, key_id, team_id)
        return String("<accepted>")
    except e:
        return String(e)


def _refusal(der: List[UInt8]) raises -> String:
    return _refusal_of(_p8(der), String(_KEY_ID), String(_TEAM_ID))


# -----------------------------------------------------------------------------
# A good key.
# -----------------------------------------------------------------------------


def _segment(token: String, index: Int) raises -> String:
    """The `index`th dot-separated segment of `token`."""
    var parts = token.split(".")
    assert_equal(len(parts), 3, "a compact JWS has three segments")
    return String(parts[index])


def _decoded(segment: String) raises -> String:
    var b = base64_url_decode_nopad(segment)
    return String(unsafe_from_utf8=Span(b))


def test_a_good_key_signs_a_provider_token_apns_reads() raises:
    var key = ApnsSigningKey.from_p8(
        _p8(_good_der()), String(_KEY_ID), String(_TEAM_ID)
    )
    assert_equal(key.key_id(), _KEY_ID)
    assert_equal(key.team_id(), _TEAM_ID)
    var token = key.provider_token(Int64(1_790_000_000))
    assert_equal(
        _decoded(_segment(token, 0)), '{"alg":"ES256","kid":"ABC123DEFG"}'
    )
    assert_equal(
        _decoded(_segment(token, 1)), '{"iss":"DEF123GHIJ","iat":1790000000}'
    )
    var signing_input = _segment(token, 0) + "." + _segment(token, 1)
    var signature = base64_url_decode_nopad(_segment(token, 2))
    assert_equal(len(signature), 64)
    var public = _cat(_hex(_UX), _hex(_UY))
    assert_true(
        ecdsa_p256_verify(
            Span(public), signing_input.as_bytes(), Span(signature)
        ),
        "the token verifies under the key's public point",
    )
    var generator = _cat(_hex(_GX), _hex(_GY))
    assert_false(
        ecdsa_p256_verify(
            Span(generator), signing_input.as_bytes(), Span(signature)
        ),
        "and not under another key's",
    )

    assert_equal(key.provider_token(Int64(1_790_000_000)), token)
    var later = key.provider_token(Int64(1_790_003_000))
    assert_true(later != token)
    assert_equal(
        _decoded(_segment(later, 1)), '{"iss":"DEF123GHIJ","iat":1790003000}'
    )

    # The curve and the public key are optional; each form is the same key.
    for curve in [False, True]:
        for public_key in [False, True]:
            var form = ApnsSigningKey.from_p8(
                _p8(_pkcs8(_EC_ALG, _ec_key(_D, curve, public_key))),
                String(_KEY_ID),
                String(_TEAM_ID),
            )
            assert_equal(form.provider_token(Int64(1_790_000_000)), token)


# -----------------------------------------------------------------------------
# Refusals.
# -----------------------------------------------------------------------------


def _ec_contents(var inner: List[UInt8]) raises -> List[UInt8]:
    """A PrivateKeyInfo whose ECPrivateKey SEQUENCE holds `inner`."""
    return _pkcs8(_EC_ALG, _tlv(0x30, inner))


def test_a_signing_key_failure_raises() raises:
    var good = _good_der()
    var ok = String("<accepted>")
    assert_equal(_refusal(good), ok)

    # The identifiers.
    assert_equal(
        _refusal_of(_p8(good), String("ABC123DEF"), String(_TEAM_ID)),
        "apns: the key id is not 10 characters",
    )
    assert_equal(
        _refusal_of(_p8(good), String("ABC123DEFGH"), String(_TEAM_ID)),
        "apns: the key id is not 10 characters",
    )
    assert_equal(
        _refusal_of(_p8(good), String("abc123defg"), String(_TEAM_ID)),
        "apns: the key id holds a character outside [A-Z0-9]",
    )
    assert_equal(
        _refusal_of(_p8(good), String("ABC123DEF@"), String(_TEAM_ID)),
        "apns: the key id holds a character outside [A-Z0-9]",
    )
    assert_equal(
        _refusal_of(_p8(good), String(_KEY_ID), String("")),
        "apns: the team id is not 10 characters",
    )
    assert_equal(
        _refusal_of(_p8(good), String(_KEY_ID), String("com.exampl")),
        "apns: the team id holds a character outside [A-Z0-9]",
    )
    assert_equal(
        _refusal_of(_p8(good), String("ZZZZZZZZZZ"), String("0000000000")),
        ok,
    )

    # The armor.
    var not_pem = SecretValue.from_string(String("not a key file"))
    assert_equal(
        _refusal_of(not_pem, String(_KEY_ID), String(_TEAM_ID)),
        "apns: the .p8 is not one PEM PRIVATE KEY block",
    )
    var sec1 = SecretValue.from_string(
        pem_encode("EC PRIVATE KEY", Span(_ec_key(_D, True, True)))
    )
    assert_equal(
        _refusal_of(sec1, String(_KEY_ID), String(_TEAM_ID)),
        "apns: the .p8 is not one PEM PRIVATE KEY block",
    )

    # The PrivateKeyInfo.
    assert_equal(
        _refusal(_tlv(0x31, _hex("020100"))),
        "apns: the .p8 is not a PKCS#8 PrivateKeyInfo",
    )
    # An outer length running past the end of the file.
    assert_equal(
        _refusal(_hex("3010020100")),
        "apns: the .p8 is not a PKCS#8 PrivateKeyInfo",
    )
    assert_equal(
        _refusal(_cat(good, _hex("00"))),
        "apns: the .p8 holds bytes after its PrivateKeyInfo",
    )
    assert_equal(
        _refusal(_hex("3000")),
        "apns: the .p8 has no PrivateKeyInfo version",
    )
    var v1 = _cat(_hex("020101"), _tlv(0x30, _hex(_EC_ALG)))
    v1 = _cat(v1, _tlv(0x04, _ec_key(_D, True, True)))
    assert_equal(
        _refusal(_tlv(0x30, v1)),
        "apns: the .p8's PrivateKeyInfo version is not 0",
    )
    var wide = _cat(_hex("02020000"), _tlv(0x30, _hex(_EC_ALG)))
    wide = _cat(wide, _tlv(0x04, _ec_key(_D, True, True)))
    assert_equal(
        _refusal(_tlv(0x30, wide)),
        "apns: the .p8's PrivateKeyInfo version is not 0",
    )
    assert_equal(
        _refusal(_tlv(0x30, _hex("020100"))),
        "apns: the .p8 has no private key algorithm",
    )
    assert_equal(
        _refusal(_pkcs8(_RSA_ALG, _ec_key(_D, True, True))),
        "apns: the .p8 does not hold an EC key on P-256",
    )
    assert_equal(
        _refusal(_pkcs8(_P384_ALG, _ec_key(_D, True, True))),
        "apns: the .p8 does not hold an EC key on P-256",
    )
    assert_equal(
        _refusal(_tlv(0x30, _cat(_hex("020100"), _tlv(0x30, _hex(_EC_ALG))))),
        "apns: the .p8 has no private key",
    )

    # The ECPrivateKey.
    assert_equal(
        _refusal(_pkcs8(_EC_ALG, _tlv(0x04, _hex(_D)))),
        "apns: the .p8's private key is not an ECPrivateKey",
    )
    assert_equal(
        _refusal(_ec_contents(List[UInt8]())),
        "apns: the .p8's ECPrivateKey has no version",
    )
    assert_equal(
        _refusal(_ec_contents(_cat(_hex("020100"), _tlv(0x04, _hex(_D))))),
        "apns: the .p8's ECPrivateKey version is not 1",
    )
    assert_equal(
        _refusal(_ec_contents(_cat(_hex("02020001"), _tlv(0x04, _hex(_D))))),
        "apns: the .p8's ECPrivateKey version is not 1",
    )
    assert_equal(
        _refusal(_ec_contents(_hex("020101"))),
        "apns: the .p8's ECPrivateKey has no private key",
    )
    # A private key whose length runs past the ECPrivateKey SEQUENCE, but
    # not past the file: the SEQUENCE claims 5 of the 37 bytes that follow
    # its header.
    var short = _cat(_hex("3005020101"), _tlv(0x04, _hex(_D)))
    assert_equal(
        _refusal(_pkcs8(_EC_ALG, short)),
        "apns: the .p8's ECPrivateKey has no private key",
    )
    var d31 = String(String(_D)[byte=2:])
    assert_equal(
        _refusal(_ec_contents(_cat(_hex("020101"), _tlv(0x04, _hex(d31))))),
        "apns: the .p8's private key is not 32 bytes",
    )
    var d33 = String("00") + _D
    assert_equal(
        _refusal(_ec_contents(_cat(_hex("020101"), _tlv(0x04, _hex(d33))))),
        "apns: the .p8's private key is not 32 bytes",
    )

    # The scalar's range, both sides of each end.
    var out_of_range = String(
        "apns: the .p8's private key is not a scalar from 1 to n - 1"
    )
    assert_equal(_refusal(_pkcs8(_EC_ALG, _ec_key(_ZERO, False, False))), out_of_range)
    assert_equal(_refusal(_pkcs8(_EC_ALG, _ec_key(_N, False, False))), out_of_range)
    var all_ff = String()
    for _ in range(32):
        all_ff += "FF"
    assert_equal(
        _refusal(_pkcs8(_EC_ALG, _ec_key(all_ff, False, False))), out_of_range
    )
    assert_equal(_refusal(_pkcs8(_EC_ALG, _ec_key(_ONE, False, False))), ok)
    assert_equal(_refusal(_pkcs8(_EC_ALG, _ec_key(_N_MINUS_1, False, False))), ok)

    # The curve.
    var base = _cat(_hex("020101"), _tlv(0x04, _hex(_D)))
    assert_equal(
        _refusal(_ec_contents(_cat(base, _tlv(0xA0, _hex(_P384_OID))))),
        "apns: the .p8's curve is not P-256",
    )
    # A [0] whose length runs past the end of the file.
    assert_equal(
        _refusal(_ec_contents(_cat(base, _hex("A040")))),
        "apns: the .p8's curve is unreadable",
    )

    # The public key, and what may follow the private key.
    assert_equal(
        _refusal(_ec_contents(_cat(base, _tlv(0x04, _hex("00"))))),
        "apns: the .p8's ECPrivateKey holds an unknown field",
    )
    assert_equal(
        _refusal(_ec_contents(_cat(base, _tlv(0xA1, _tlv(0x04, _hex("00")))))),
        "apns: the .p8's public key is unreadable",
    )
    assert_equal(
        _refusal(_ec_contents(_cat(base, _bits(_GX, _GY)))),
        "apns: the .p8's public key is not the one of its private key",
    )
    # What the parser does not read: bytes after the ECPrivateKey's public
    # key, and the PrivateKeyInfo's attributes after its private key.
    var trailing = _cat(_cat(base, _bits(_UX, _UY)), _tlv(0x04, _hex("00")))
    assert_equal(_refusal(_ec_contents(trailing)), ok)
    var with_attributes = _cat(_hex("020100"), _tlv(0x30, _hex(_EC_ALG)))
    with_attributes = _cat(with_attributes, _tlv(0x04, _ec_key(_D, True, True)))
    with_attributes = _cat(with_attributes, _tlv(0xA0, _hex("0500")))
    assert_equal(_refusal(_tlv(0x30, with_attributes)), ok)
    # The point with the compressed-form byte in place of 0x04.
    var compressed = _cat(_hex("0002"), _cat(_hex(_UX), _hex(_UY)))
    assert_equal(
        _refusal(_ec_contents(_cat(base, _tlv(0xA1, _tlv(0x03, compressed))))),
        "apns: the .p8's public key is not the one of its private key",
    )
    assert_equal(
        _refusal(_ec_contents(_cat(base, _tlv(0xA1, _tlv(0x03, _hex("0004")))))),
        "apns: the .p8's public key is not the one of its private key",
    )


def main() raises:
    test_a_good_key_signs_a_provider_token_apns_reads()
    print("PASS a good key signs a provider token APNs reads")
    test_a_signing_key_failure_raises()
    print("PASS a signing-key failure raises")
