# =============================================================================
# crypto/tests/test_pki_p256_keys.mojo
#
# crypto.cert.P256PrivateKey: PKCS#8 and SEC1 in PEM, PKCS#8 DER, the public
# key, generation, and the check that a key matches a certificate.
#
# Fixtures (PEM, inlined below), each written by OpenSSL:
#   * _HOST_KEY_PKCS8_PEM and _HOST_KEY_SEC1_PEM: one P-256 key in both
#     forms (`openssl genpkey`, then `openssl ec`); _HOST_SPKI_HEX is its
#     public key (`openssl pkey -pubout -outform DER`).
#   * _CA_KEY_PKCS8_PEM, _CA_CERT_PEM: a CA's key and its certificate.
#   * _P384_KEY_PKCS8_PEM, _P384_KEY_SEC1_PEM: a P-384 key in both forms.
#   * _ED25519_KEY_PKCS8_PEM: an Ed25519 key.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from encoding.pem import PEM_LABEL_CERTIFICATE, pem_decode, pem_encode

from crypto.cert import PEM_LABEL_EC_PRIVATE_KEY, P256PrivateKey, csr_build, csr_parse

comptime _HOST_KEY_PKCS8_PEM = """-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgFufcaGd06xlbwLmE
q5NZ1B4Y7KDHMomGlFDzZzqUY3mhRANCAAQAJfACpAQZ1HsBJd1GurIrq3fLDbFn
ww31x3yatTdlg6C6pyfEm5wNs4o5nBRWTkY3/toYVTTtjHo9WxSOr/3Z
-----END PRIVATE KEY-----
"""

comptime _HOST_KEY_SEC1_PEM = """-----BEGIN EC PRIVATE KEY-----
MHcCAQEEIBbn3GhndOsZW8C5hKuTWdQeGOygxzKJhpRQ82c6lGN5oAoGCCqGSM49
AwEHoUQDQgAEACXwAqQEGdR7ASXdRrqyK6t3yw2xZ8MN9cd8mrU3ZYOguqcnxJuc
DbOKOZwUVk5GN/7aGFU07Yx6PVsUjq/92Q==
-----END EC PRIVATE KEY-----
"""

comptime _CA_KEY_PKCS8_PEM = """-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQg/35rjl0vaSMcZu9q
cWzY0jr1lrgS0IuKByOpXc82mPqhRANCAATeUCKNrNA5q8uvWFEcKn8fI9UBN356
RiMDGgx2viKLj/EOE+OMvShfu5l4cA2NvIR58rA/Vll1nX8Qlo9MLSj/
-----END PRIVATE KEY-----
"""

comptime _CA_CERT_PEM = """-----BEGIN CERTIFICATE-----
MIIBXjCCAQSgAwIBAgIBATAKBggqhkjOPQQDAjAVMRMwEQYDVQQDDApFeGFtcGxl
IENBMB4XDTI2MTIwMTAwMDAwMFoXDTQ2MTIwMTAwMDAwMFowFTETMBEGA1UEAwwK
RXhhbXBsZSBDQTBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABN5QIo2s0Dmry69Y
URwqfx8j1QE3fnpGIwMaDHa+IouP8Q4T44y9KF+7mXhwDY28hHnysD9WWXWdfxCW
j0wtKP+jRTBDMBIGA1UdEwEB/wQIMAYBAf8CAQAwDgYDVR0PAQH/BAQDAgEGMB0G
A1UdDgQWBBTgRTtO8KUwo8gpH45SME1UCjvIYDAKBggqhkjOPQQDAgNIADBFAiBX
8ot/XoFEUdhGYCIo1XleKrWL1Iug1eNtkDOPHTo9hAIhAJOV72LPgaLwqBxMRC1h
gbBUFNTTH7ZmB/yenpcKYw+y
-----END CERTIFICATE-----
"""

comptime _P384_KEY_PKCS8_PEM = """-----BEGIN PRIVATE KEY-----
MIG2AgEAMBAGByqGSM49AgEGBSuBBAAiBIGeMIGbAgEBBDCJF6t0WnWtocYvsziF
p7LC4RwEnX8lN52VJrYRV03/sV6GGOMfH0isV3BZYfC7FHehZANiAAR3QbJcPol8
2hrwzpuXkq+H3xHKryqT80VsGvuHeA3HRuwBawuTuqo/kDXYc8Ixha7AcJ2Rntiw
0Oy+q0ltJ5npMFDMtvnsTpGqerExTtI9PDuc0grhRql+Lk91RuyGE+A=
-----END PRIVATE KEY-----
"""

comptime _P384_KEY_SEC1_PEM = """-----BEGIN EC PRIVATE KEY-----
MIGkAgEBBDCJF6t0WnWtocYvsziFp7LC4RwEnX8lN52VJrYRV03/sV6GGOMfH0is
V3BZYfC7FHegBwYFK4EEACKhZANiAAR3QbJcPol82hrwzpuXkq+H3xHKryqT80Vs
GvuHeA3HRuwBawuTuqo/kDXYc8Ixha7AcJ2Rntiw0Oy+q0ltJ5npMFDMtvnsTpGq
erExTtI9PDuc0grhRql+Lk91RuyGE+A=
-----END EC PRIVATE KEY-----
"""

comptime _ED25519_KEY_PKCS8_PEM = """-----BEGIN PRIVATE KEY-----
MC4CAQAwBQYDK2VwBCIEIKrwy4112LibjDbWPsiFbOvDO4iMhmH3Q71411yrP5vb
-----END PRIVATE KEY-----
"""

comptime _HOST_SPKI_HEX = (
    "3059301306072a8648ce3d020106082a8648ce3d030107034200040025f002a40419d47b"
    "0125dd46bab22bab77cb0db167c30df5c77c9ab5376583a0baa727c49b9c0db38a399c14"
    "564e4637feda185534ed8c7a3d5b148eaffdd9"
)


# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------


def _bytes_of_hex(hex: String) -> List[UInt8]:
    var digits = hex.as_bytes()
    var out = List[UInt8]()
    for i in range(0, len(digits), 2):
        out.append(UInt8(_nibble(digits[i]) * 16 + _nibble(digits[i + 1])))
    return out^


def _nibble(c: UInt8) -> Int:
    if c >= 0x61:
        return Int(c) - 0x61 + 10
    return Int(c) - 0x30


def _same(a: List[UInt8], b: List[UInt8]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


def _pem_error(pem: String) -> String:
    try:
        _ = P256PrivateKey.from_pem(pem)
    except e:
        return String(e)
    return String("no error")


def _der_error(der: List[UInt8]) -> String:
    try:
        _ = P256PrivateKey.from_pkcs8_der(Span(der))
    except e:
        return String(e)
    return String("no error")


def _match_error(key_pem: String, certificate: List[UInt8]) -> String:
    try:
        var key = P256PrivateKey.from_pem(key_pem)
        _ = key.matches_certificate(Span(certificate))
    except e:
        return String(e)
    return String("no error")


# -----------------------------------------------------------------------------
# The forms of one key
# -----------------------------------------------------------------------------


def test_pkcs8_and_sec1_pem_are_the_same_key() raises:
    var from_pkcs8 = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    var from_sec1 = P256PrivateKey.from_pem(_HOST_KEY_SEC1_PEM)
    assert_true(_same(from_pkcs8.pkcs8_der(), from_sec1.pkcs8_der()))
    assert_true(_same(from_pkcs8.public_key_der(), _bytes_of_hex(_HOST_SPKI_HEX)))
    assert_true(_same(from_sec1.public_key_der(), _bytes_of_hex(_HOST_SPKI_HEX)))


def test_pem_written_is_the_pem_openssl_wrote() raises:
    var key = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    assert_equal(key.pkcs8_pem(), String(_HOST_KEY_PKCS8_PEM))
    assert_equal(key.sec1_pem(), String(_HOST_KEY_SEC1_PEM))
    var again = P256PrivateKey.from_pem(_HOST_KEY_SEC1_PEM)
    assert_equal(again.pkcs8_pem(), String(_HOST_KEY_PKCS8_PEM))


def test_pkcs8_der_round_trip() raises:
    var key = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    var der = key.pkcs8_der()
    assert_true(_same(der, pem_decode(_HOST_KEY_PKCS8_PEM, "PRIVATE KEY")))
    var back = P256PrivateKey.from_pkcs8_der(Span(der))
    assert_true(_same(back.pkcs8_der(), der))


def test_generated_keys_are_distinct_and_usable() raises:
    var a = P256PrivateKey.generate()
    var b = P256PrivateKey.generate()
    assert_false(_same(a.pkcs8_der(), b.pkcs8_der()))
    assert_false(_same(a.public_key_der(), b.public_key_der()))
    assert_equal(len(a.public_key_der()), 91)
    var request = csr_parse(Span(csr_build(a, "host:pending")))
    assert_true(_same(request.public_key_der, a.public_key_der()))
    var again = P256PrivateKey.from_pem(a.sec1_pem())
    assert_true(_same(again.pkcs8_der(), a.pkcs8_der()))


# -----------------------------------------------------------------------------
# A key and a certificate
# -----------------------------------------------------------------------------


def test_a_key_matches_its_certificate_and_another_does_not() raises:
    var certificate = pem_decode(_CA_CERT_PEM, PEM_LABEL_CERTIFICATE)
    var ca_key = P256PrivateKey.from_pem(_CA_KEY_PKCS8_PEM)
    assert_true(ca_key.matches_certificate(Span(certificate)))
    var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    assert_false(host.matches_certificate(Span(certificate)))
    # The check leaves nothing behind: the matching key still matches.
    assert_true(ca_key.matches_certificate(Span(certificate)))


def test_a_certificate_that_is_not_der_is_refused() raises:
    var certificate = pem_decode(_CA_CERT_PEM, PEM_LABEL_CERTIFICATE)
    certificate.append(0x00)
    assert_equal(
        _match_error(_CA_KEY_PKCS8_PEM, certificate),
        "NotDer: P256PrivateKey.matches_certificate: bytes follow the"
        " certificate",
    )
    assert_equal(
        _match_error(_CA_KEY_PKCS8_PEM, List[UInt8]()),
        "NotDer: P256PrivateKey.matches_certificate: not one DER X.509"
        " certificate",
    )


# -----------------------------------------------------------------------------
# Refusals
# -----------------------------------------------------------------------------


def test_keys_of_another_curve_or_type_are_refused() raises:
    comptime not_p256 = "NotP256: P256PrivateKey.from_pem: the key is not an ECDSA P-256 key"
    assert_equal(_pem_error(_P384_KEY_PKCS8_PEM), not_p256)
    assert_equal(_pem_error(_P384_KEY_SEC1_PEM), not_p256)
    assert_equal(_pem_error(_ED25519_KEY_PKCS8_PEM), not_p256)
    assert_equal(
        _der_error(pem_decode(_P384_KEY_PKCS8_PEM, "PRIVATE KEY")),
        "NotP256: P256PrivateKey.from_pkcs8_der: the key is not an ECDSA P-256"
        " key",
    )


def test_a_block_of_another_label_is_refused() raises:
    assert_equal(
        _pem_error(_CA_CERT_PEM),
        "NotDer: P256PrivateKey.from_pem: the PEM block is neither PRIVATE KEY"
        " nor EC PRIVATE KEY",
    )


def test_der_that_is_not_one_key_is_refused() raises:
    assert_equal(
        _der_error([0x30, 0x03, 0x02, 0x01, 0x00]),
        "NotDer: P256PrivateKey.from_pkcs8_der: not one DER PKCS#8 private key",
    )
    assert_equal(
        _der_error(List[UInt8]()),
        "NotDer: P256PrivateKey.from_pkcs8_der: not one DER PKCS#8 private key",
    )
    var der = pem_decode(_HOST_KEY_PKCS8_PEM, "PRIVATE KEY")
    der.append(0x00)
    assert_equal(
        _der_error(der),
        "NotDer: P256PrivateKey.from_pkcs8_der: bytes follow the PKCS#8"
        " private key",
    )
    assert_equal(
        _pem_error(pem_encode("PRIVATE KEY", Span(der))),
        "NotDer: P256PrivateKey.from_pem: bytes follow the PKCS#8 private key",
    )


def test_sec1_that_is_not_one_key_is_refused() raises:
    var der = pem_decode(_HOST_KEY_SEC1_PEM, PEM_LABEL_EC_PRIVATE_KEY)
    der.append(0x00)
    assert_equal(
        _pem_error(pem_encode(PEM_LABEL_EC_PRIVATE_KEY, Span(der))),
        "NotDer: P256PrivateKey.from_pem: bytes follow the SEC1 EC private key",
    )
    var pkcs8 = pem_decode(_HOST_KEY_PKCS8_PEM, "PRIVATE KEY")
    assert_equal(
        _pem_error(pem_encode(PEM_LABEL_EC_PRIVATE_KEY, Span(pkcs8))),
        "NotDer: P256PrivateKey.from_pem: not one DER SEC1 EC private key",
    )


def main() raises:
    test_pkcs8_and_sec1_pem_are_the_same_key()
    test_pem_written_is_the_pem_openssl_wrote()
    test_pkcs8_der_round_trip()
    test_generated_keys_are_distinct_and_usable()
    test_a_key_matches_its_certificate_and_another_does_not()
    test_a_certificate_that_is_not_der_is_refused()
    test_keys_of_another_curve_or_type_are_refused()
    test_a_block_of_another_label_is_refused()
    test_der_that_is_not_one_key_is_refused()
    test_sec1_that_is_not_one_key_is_refused()
