# =============================================================================
# crypto/tests/test_pki_rust_csr.mojo
#
# crypto.cert.csr_parse and csr_build against the PKCS#10 request hostkeeper's
# Rust enroller makes (crates/hostkeeper-enroll/src/key.rs, HostKey::csr_der):
# subject CN=host:pending as a UTF8String, an extensionRequest attribute that
# lists no extension, ECDSA P-256 with SHA-256 and the RFC 6979 nonce, DER
# signature.
#
# Fixtures (PEM, inlined below):
#   * _HOST_KEY_PKCS8_PEM: the host's P-256 key, PKCS#8.
#   * _HOST_CSR_PEM: the enroller's request for that key, built the way
#     x509-cert 0.3's RequestBuilder and p256 0.14's SigningKey build it, as
#     the enroller calls them; `openssl req -verify` accepts it.
#   * _OTHER_KEY_PKCS8_PEM, _NO_CN_CSR_PEM: a second P-256 key, and an
#     OpenSSL request of it whose subject is O=Example, OU=Hosts.
#   * _P384_CSR_PEM: an OpenSSL request of a P-384 key, CN=host:pending.
#   * _SHA384_CSR_PEM: an OpenSSL request of the host key signed with
#     ECDSA and SHA-384.
#   * _ED25519_CSR_PEM: an OpenSSL request of an Ed25519 key.
#   * _BIT_STRING_CN_CSR_PEM: a request of the host key, built like the
#     enroller's, whose commonName is a BIT STRING; its signature verifies.
#   * _WRONG_SIGNER_CSR_PEM: the enroller's request of the host key, signed
#     by the other key.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from encoding.pem import PEM_LABEL_PRIVATE_KEY, pem_decode

from crypto.cert import CertificateRequest, P256PrivateKey, csr_build, csr_parse

comptime _HOST_KEY_PKCS8_PEM = """-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgFufcaGd06xlbwLmE
q5NZ1B4Y7KDHMomGlFDzZzqUY3mhRANCAAQAJfACpAQZ1HsBJd1GurIrq3fLDbFn
ww31x3yatTdlg6C6pyfEm5wNs4o5nBRWTkY3/toYVTTtjHo9WxSOr/3Z
-----END PRIVATE KEY-----
"""

comptime _HOST_CSR_PEM = """-----BEGIN CERTIFICATE REQUEST-----
MIHjMIGKAgEAMBcxFTATBgNVBAMMDGhvc3Q6cGVuZGluZzBZMBMGByqGSM49AgEG
CCqGSM49AwEHA0IABAAl8AKkBBnUewEl3Ua6siurd8sNsWfDDfXHfJq1N2WDoLqn
J8SbnA2zijmcFFZORjf+2hhVNO2Mej1bFI6v/dmgETAPBgkqhkiG9w0BCQ4xAjAA
MAoGCCqGSM49BAMCA0gAMEUCIEwn6EiiIu4su3ktFPEoFFj3umPaqaxJ+GRAz7DM
7ZJzAiEA2fv6PruhJ+mJipXcKdCYAQchuk6sGa6mmudnbV9rMTU=
-----END CERTIFICATE REQUEST-----
"""

comptime _P384_CSR_PEM = """-----BEGIN CERTIFICATE REQUEST-----
MIIBDzCBlgIBADAXMRUwEwYDVQQDDAxob3N0OnBlbmRpbmcwdjAQBgcqhkjOPQIB
BgUrgQQAIgNiAAR3QbJcPol82hrwzpuXkq+H3xHKryqT80VsGvuHeA3HRuwBawuT
uqo/kDXYc8Ixha7AcJ2Rntiw0Oy+q0ltJ5npMFDMtvnsTpGqerExTtI9PDuc0grh
Rql+Lk91RuyGE+CgADAKBggqhkjOPQQDAgNoADBlAjEAhtFZLmIfCY1qfs5vNznq
JqmDrHOv+s6qpqoIDr6KzVAP7DHzVWoylTCg7MH/1BbeAjA9YsovGjkZUS0pMykq
2BYb2M4g1MXDfr6hHDTeyuYId803wGTRtp0yaiVXNzpRass=
-----END CERTIFICATE REQUEST-----
"""

comptime _SHA384_CSR_PEM = """-----BEGIN CERTIFICATE REQUEST-----
MIHRMHkCAQAwFzEVMBMGA1UEAwwMaG9zdDpwZW5kaW5nMFkwEwYHKoZIzj0CAQYI
KoZIzj0DAQcDQgAEACXwAqQEGdR7ASXdRrqyK6t3yw2xZ8MN9cd8mrU3ZYOguqcn
xJucDbOKOZwUVk5GN/7aGFU07Yx6PVsUjq/92aAAMAoGCCqGSM49BAMDA0gAMEUC
IHPC51xDGlc3xsYd9WEGvmR0pJOxaQxobWAGRT+gwuGHAiEAnJtOg9bzwwgQFXRj
4Zj5TRA89rvBXQ/Skcp6dWT+ev4=
-----END CERTIFICATE REQUEST-----
"""

comptime _NO_CN_CSR_PEM = """-----BEGIN CERTIFICATE REQUEST-----
MIHdMIGEAgEAMCIxEDAOBgNVBAoMB0V4YW1wbGUxDjAMBgNVBAsMBUhvc3RzMFkw
EwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEfw6BH5uGUFvycarX6tdmYZtgpRMhIAfd
beATccMXB1W24vhDRdOnmUir+kovJtShAR7EQmmEIEcOtWNCNMAfHqAAMAoGCCqG
SM49BAMCA0gAMEUCIQCm7CBzC4RRi1728Xz/oJqLutZjl04iuJBg7mu0n0jiNwIg
Oq4LvHqIaemI7QY5xEIEmp4R9kElM+EiKyPZ31opGzw=
-----END CERTIFICATE REQUEST-----
"""

comptime _OTHER_KEY_PKCS8_PEM = """-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgzQCy88CR+RduQpCC
onbdx4C0AiLlTQGG0IHLsFOk/9yhRANCAAR/DoEfm4ZQW/Jxqtfq12Zhm2ClEyEg
B91t4BNxwxcHVbbi+ENF06eZSKv6Si8m1KEBHsRCaYQgRw61Y0I0wB8e
-----END PRIVATE KEY-----
"""

comptime _BIT_STRING_CN_CSR_PEM = """-----BEGIN CERTIFICATE REQUEST-----
MIHbMIGDAgEAMBAxDjAMBgNVBAMDBQBob3N0MFkwEwYHKoZIzj0CAQYIKoZIzj0D
AQcDQgAEACXwAqQEGdR7ASXdRrqyK6t3yw2xZ8MN9cd8mrU3ZYOguqcnxJucDbOK
OZwUVk5GN/7aGFU07Yx6PVsUjq/92aARMA8GCSqGSIb3DQEJDjECMAAwCgYIKoZI
zj0EAwIDRwAwRAIgQ1hJQY5BUkGVM2dRRf0qJIMHQFXuHmuJmPqcsiutRW4CIGwy
u9zKklVeVl8w9ceGMnRnjgC8/edJ746xDD4kPkz2
-----END CERTIFICATE REQUEST-----
"""

comptime _ED25519_CSR_PEM = """-----BEGIN CERTIFICATE REQUEST-----
MIGWMEoCAQAwFzEVMBMGA1UEAwwMaG9zdDpwZW5kaW5nMCowBQYDK2VwAyEA2ixb
sJsPCow0dUZy5qIS+HhZ+HCsw056OIs65ir7h+WgADAFBgMrZXADQQCIiIrOSdvC
RZgu7lQSprqB74ZvbDlTVWCSc4YH2PI+2zh6LN9732z4mTpNXwaea75VLxOjh218
5pwu7tzng2EO
-----END CERTIFICATE REQUEST-----
"""

comptime _WRONG_SIGNER_CSR_PEM = """-----BEGIN CERTIFICATE REQUEST-----
MIHjMIGKAgEAMBcxFTATBgNVBAMMDGhvc3Q6cGVuZGluZzBZMBMGByqGSM49AgEG
CCqGSM49AwEHA0IABAAl8AKkBBnUewEl3Ua6siurd8sNsWfDDfXHfJq1N2WDoLqn
J8SbnA2zijmcFFZORjf+2hhVNO2Mej1bFI6v/dmgETAPBgkqhkiG9w0BCQ4xAjAA
MAoGCCqGSM49BAMCA0gAMEUCIF4a5cLBoiMouGfBfDDaOdumaGupGPQxYaidoY0d
yye4AiEAleIeTb0WzCll/38+p5E80S2/nHuyKshEY7TP/dEkbkk=
-----END CERTIFICATE REQUEST-----
"""


comptime _CSR_LABEL = "CERTIFICATE REQUEST"


def _csr_der(pem: String) raises -> List[UInt8]:
    return pem_decode(pem, _CSR_LABEL)


def _csr_error(der: List[UInt8]) -> String:
    try:
        _ = csr_parse(Span(der))
    except e:
        return String(e)
    return String("no error")


def _same(a: List[UInt8], b: List[UInt8]) -> Bool:
    if len(a) != len(b):
        return False
    for i in range(len(a)):
        if a[i] != b[i]:
            return False
    return True


# -----------------------------------------------------------------------------
# The Rust enroller's request
# -----------------------------------------------------------------------------


def test_rust_enroller_csr_parses_and_its_signature_checks() raises:
    var der = _csr_der(_HOST_CSR_PEM)
    var request = csr_parse(Span(der))
    assert_equal(request.subject_attribute_count, 1)
    assert_true(Bool(request.subject_common_name))
    assert_equal(request.subject_common_name.value(), "host:pending")
    var key = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    assert_true(_same(request.public_key_der, key.public_key_der()))
    assert_true(_same(request.der, der))


def test_csr_build_is_the_rust_enroller_request_byte_for_byte() raises:
    var key = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    var built = csr_build(key, "host:pending")
    assert_true(_same(built, _csr_der(_HOST_CSR_PEM)))


def test_csr_build_of_another_key_and_name_parses_back() raises:
    var key = P256PrivateKey.from_pem(_OTHER_KEY_PKCS8_PEM)
    var built = csr_build(key, "host:h-0007")
    assert_true(_same(built, csr_build(key, "host:h-0007")))
    var request = csr_parse(Span(built))
    assert_equal(request.subject_attribute_count, 1)
    assert_equal(request.subject_common_name.value(), "host:h-0007")
    assert_true(_same(request.public_key_der, key.public_key_der()))
    assert_false(_same(built, csr_build(key, "host:h-0008")))


def test_csr_build_with_an_empty_name_parses_back() raises:
    var key = P256PrivateKey.from_pem(_OTHER_KEY_PKCS8_PEM)
    var request = csr_parse(Span(csr_build(key, "")))
    assert_equal(request.subject_attribute_count, 1)
    assert_equal(request.subject_common_name.value(), "")


def test_csr_without_a_common_name() raises:
    var request = csr_parse(Span(_csr_der(_NO_CN_CSR_PEM)))
    assert_equal(request.subject_attribute_count, 2)
    assert_false(Bool(request.subject_common_name))


# -----------------------------------------------------------------------------
# Refusals
# -----------------------------------------------------------------------------


def test_a_changed_signature_byte_is_refused() raises:
    var der = _csr_der(_HOST_CSR_PEM)
    der[len(der) - 1] ^= 0x01
    assert_equal(
        _csr_error(der),
        "BadSignature: csr_parse: the self-signature does not verify",
    )


def test_a_changed_subject_byte_is_refused() raises:
    var der = _csr_der(_HOST_CSR_PEM)
    # The last byte of "host:pending" in the subject: the signature no longer
    # covers these bytes.
    var at = -1
    for i in range(len(der) - 2):
        if der[i] == 0x69 and der[i + 1] == 0x6E and der[i + 2] == 0x67:
            at = i + 2
            break
    assert_true(at > 0)
    der[at] = 0x47
    assert_equal(
        _csr_error(der),
        "BadSignature: csr_parse: the self-signature does not verify",
    )


def test_a_request_signed_by_another_key_is_refused() raises:
    assert_equal(
        _csr_error(_csr_der(_WRONG_SIGNER_CSR_PEM)),
        "BadSignature: csr_parse: the self-signature does not verify",
    )


def test_a_common_name_that_is_not_text_is_refused() raises:
    assert_equal(
        _csr_error(_csr_der(_BIT_STRING_CN_CSR_PEM)),
        "NotDer: csr_parse: the commonName is not a text string",
    )


def test_bytes_after_the_request_are_refused() raises:
    var der = _csr_der(_HOST_CSR_PEM)
    der.append(0x00)
    assert_equal(_csr_error(der), "NotDer: csr_parse: bytes follow the request")


def test_a_truncated_or_empty_request_is_refused() raises:
    var der = _csr_der(_HOST_CSR_PEM)
    _ = der.pop()
    assert_equal(
        _csr_error(der), "NotDer: csr_parse: not one DER PKCS#10 request"
    )
    assert_equal(
        _csr_error(List[UInt8]()),
        "NotDer: csr_parse: not one DER PKCS#10 request",
    )


def test_a_p384_key_is_refused() raises:
    assert_equal(
        _csr_error(_csr_der(_P384_CSR_PEM)),
        "NotP256: csr_parse: the key is not an ECDSA P-256 key",
    )


def test_an_ed25519_key_is_refused() raises:
    assert_equal(
        _csr_error(_csr_der(_ED25519_CSR_PEM)),
        "NotP256: csr_parse: the key is not an ECDSA P-256 key",
    )


def test_a_key_of_an_unknown_curve_is_refused() raises:
    # The curve OID of the request's key, prime256v1 (1.2.840.10045.3.1.7),
    # with its last arc changed to 8: aws-lc reads the request but has no key
    # for it.
    var der = _csr_der(_HOST_CSR_PEM)
    var at = -1
    for i in range(len(der) - 9):
        if (
            der[i] == 0x06
            and der[i + 1] == 0x08
            and der[i + 2] == 0x2A
            and der[i + 8] == 0x01
            and der[i + 9] == 0x07
        ):
            at = i + 9
            break
    assert_true(at > 0)
    der[at] = 0x08
    assert_equal(
        _csr_error(der), "NotP256: csr_parse: the key is not an ECDSA P-256 key"
    )


def test_a_sha384_signature_is_refused() raises:
    assert_equal(
        _csr_error(_csr_der(_SHA384_CSR_PEM)),
        "BadSignature: csr_parse: the self-signature is not ECDSA with SHA-256",
    )


def main() raises:
    test_rust_enroller_csr_parses_and_its_signature_checks()
    test_csr_build_is_the_rust_enroller_request_byte_for_byte()
    test_csr_build_of_another_key_and_name_parses_back()
    test_csr_build_with_an_empty_name_parses_back()
    test_csr_without_a_common_name()
    test_a_changed_signature_byte_is_refused()
    test_a_changed_subject_byte_is_refused()
    test_a_request_signed_by_another_key_is_refused()
    test_a_common_name_that_is_not_text_is_refused()
    test_bytes_after_the_request_are_refused()
    test_a_truncated_or_empty_request_is_refused()
    test_a_p384_key_is_refused()
    test_an_ed25519_key_is_refused()
    test_a_key_of_an_unknown_curve_is_refused()
    test_a_sha384_signature_is_refused()
