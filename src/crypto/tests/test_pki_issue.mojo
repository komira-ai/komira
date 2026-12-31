# =============================================================================
# crypto/tests/test_pki_issue.mojo
#
# crypto.cert.certificate_sign and certificate_self_sign. Each certificate
# made here is read back by crypto's own X.509 parser (x509_parse_certificate
# and its decoded extensions), which shares no code with aws-lc's encoder, and
# its signature is checked with crypto.ecdsa_p256_verify under the issuer's
# key, or by chain_verify (RFC 5280 path validation) for a server
# certificate.
#
# Fixtures (PEM, inlined below):
#   * _CA_KEY_PKCS8_PEM, _CA_CERT_PEM: an OpenSSL CA, CN=Example CA,
#     basicConstraints CA:TRUE pathlen:0, keyUsage keyCertSign cRLSign,
#     valid 2026-12-01 to 2046-12-01, serial 1.
#   * _HOST_KEY_PKCS8_PEM, _HOST_CSR_PEM: the host key and the request
#     hostkeeper's Rust enroller makes for it (test_pki_rust_csr.mojo).
#   * _OTHER_KEY_PKCS8_PEM: a P-256 key that is not the CA's.
#   * _P384_SPKI_HEX: a P-384 public key (SubjectPublicKeyInfo).
#   * _SERVER_TBS_HEX: the TBSCertificate a DNS-only server template gave
#     before templates took IP addresses (the regression guard).
#
# IP addresses are the documentation ones: 192.0.2.7 (RFC 5737) and
# 2001:db8::7 (RFC 3849).
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from encoding.pem import PEM_LABEL_CERTIFICATE, pem_decode

from crypto.cert import (
    CertificateTemplate,
    KeyUsage,
    P256PrivateKey,
    certificate_self_sign,
    certificate_sign,
    chain_verify,
    csr_parse,
    match_hostname,
    x509_basic_constraints,
    x509_extended_key_usage,
    x509_find_extension,
    x509_oid_kp_client_auth,
    x509_oid_kp_server_auth,
    x509_parse_certificate,
    x509_subject_alt_names,
)
from crypto.cert.asn1 import der_parse_integer_to_bytes, der_parse_tlv
from crypto.cert.x509 import X509Certificate
from crypto.ecdsa_p256 import ecdsa_p256_verify
from crypto.hex import hex_lower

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

comptime _OTHER_KEY_PKCS8_PEM = """-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgzQCy88CR+RduQpCC
onbdx4C0AiLlTQGG0IHLsFOk/9yhRANCAAR/DoEfm4ZQW/Jxqtfq12Zhm2ClEyEg
B91t4BNxwxcHVbbi+ENF06eZSKv6Si8m1KEBHsRCaYQgRw61Y0I0wB8e
-----END PRIVATE KEY-----
"""

comptime _P384_SPKI_HEX = (
    "3076301006072a8648ce3d020106052b81040022036200047741b25c3e897cda1af0ce9b"
    "9792af87df11caaf2a93f3456c1afb87780dc746ec016b0b93baaa3f9035d873c23185ae"
    "c0709d919ed8b0d0ecbeab496d2799e93050ccb6f9ec4e91aa7ab1314ed23d3c3b9cd20a"
    "e146a97e2e4f7546ec8613e0"
)

# The TBSCertificate of `_server_template()` for the host key (DNS names
# only), as certificate_sign wrote it before a template could name an IP
# address.
comptime _SERVER_TBS_HEX = (
    "30820122a003020102020103300a06082a8648ce3d04030230153113301106035504030c"
    "0a4578616d706c65204341301e170d3236313230313030303030305a170d323631323038"
    "3030303030305a30163114301206035504030c0b636f6f7264696e61746f723059301306"
    "072a8648ce3d020106082a8648ce3d030107034200040025f002a40419d47b0125dd46ba"
    "b22bab77cb0db167c30df5c77c9ab5376583a0baa727c49b9c0db38a399c14564e4637fe"
    "da185534ed8c7a3d5b148eaffdd9a3623060300c0603551d130101ff04023000300e0603"
    "551d0f0101ff04040302078030130603551d25040c300a06082b06010505070301302b06"
    "03551d11042430228213636f6f7264696e61746f722e6578616d706c65820b616c742e65"
    "78616d706c65"
)

# Unix seconds.
comptime _DEC_01_2026 = Int64(1796083200)
comptime _DEC_08_2026 = Int64(1796688000)
comptime _JAN_01_2050 = Int64(2524608000)
comptime _LAST_SECOND_OF_9999 = Int64(253402300799)

comptime _HOST_ROLE_URI = "urn:example:host-role:host"


# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------


def _cert_der(pem: String) raises -> List[UInt8]:
    return pem_decode(pem, PEM_LABEL_CERTIFICATE)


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


def _r_s(signature_der: List[UInt8]) raises -> List[UInt8]:
    """The ECDSA-Sig-Value `signature_der` as r || s, 32 bytes each."""
    var sequence = der_parse_tlv(Span(signature_der), 0)
    var out = List[UInt8]()
    var at = sequence.value_pos
    for _ in range(2):
        var integer = der_parse_tlv(Span(signature_der), at)
        var magnitude = der_parse_integer_to_bytes(
            Span(signature_der)[
                integer.value_pos : integer.value_pos + integer.value_len
            ]
        )
        for _ in range(32 - len(magnitude)):
            out.append(0)
        out.extend(magnitude^)
        at = integer.end_pos
    return out^


def _verifies_under(cert: X509Certificate, issuer: X509Certificate) raises -> Bool:
    """Whether `cert`'s signature verifies under `issuer`'s P-256 key."""
    var point = List[UInt8]()
    for i in range(1, len(issuer.subject_pubkey)):
        point.append(issuer.subject_pubkey[i])
    return ecdsa_p256_verify(
        Span(point), Span(cert.tbs_raw), Span(_r_s(cert.signature_value))
    )


def _extension(cert: X509Certificate, var oid: List[UInt32]) -> Int:
    return x509_find_extension(cert, oid)


def _expect_extension(
    cert: X509Certificate, var oid: List[UInt32], critical: Bool, var value: List[UInt8]
) raises:
    var at = x509_find_extension(cert, oid)
    assert_true(at >= 0)
    assert_equal(cert.extensions[at].critical, critical)
    assert_equal(hex_lower(Span(cert.extensions[at].value)), hex_lower(Span(value)))



def _tbs_element(cert: X509Certificate, index: Int) raises -> List[UInt8]:
    """The DER of element `index` of `cert`'s TBSCertificate (0 the version,
    3 the issuer, 5 the subject)."""
    var tbs = Span(cert.tbs_raw)
    var at = der_parse_tlv(tbs, 0).value_pos
    for _ in range(index):
        at = der_parse_tlv(tbs, at).end_pos
    var element = der_parse_tlv(tbs, at)
    var out = List[UInt8]()
    for i in range(at, element.end_pos):
        out.append(tbs[i])
    return out^


def _same_name(cert: X509Certificate, issuer: X509Certificate) raises -> Bool:
    """Whether `cert`'s issuer Name is `issuer`'s subject Name, byte for
    byte."""
    return _same(_tbs_element(cert, 3), _tbs_element(issuer, 5))


def _chain_error(
    leaf: List[UInt8],
    anchor: List[UInt8],
    now: Tuple[UInt16, UInt8, UInt8, UInt8, UInt8, UInt8],
) -> String:
    try:
        var chain = List[X509Certificate]()
        chain.append(x509_parse_certificate(Span(leaf)))
        var anchors = List[X509Certificate]()
        anchors.append(x509_parse_certificate(Span(anchor)))
        _ = chain_verify(chain, anchors, now)
    except e:
        return String(e)
    return String("no error")


def _host_template() -> CertificateTemplate:
    var t = CertificateTemplate(2, _DEC_01_2026, _DEC_08_2026, "host:h-0001")
    t.uri_names.append(_HOST_ROLE_URI)
    t.dns_names.append("h-0001")
    t.key_usage = KeyUsage(True, False, False)
    t.client_auth = True
    return t^


def _server_template() -> CertificateTemplate:
    var t = CertificateTemplate(3, _DEC_01_2026, _DEC_08_2026, "coordinator")
    t.dns_names.append("coordinator.example")
    t.dns_names.append("alt.example")
    t.key_usage = KeyUsage(True, False, False)
    t.server_auth = True
    return t^


def _ca_template() -> CertificateTemplate:
    var t = CertificateTemplate(1, _DEC_01_2026, _JAN_01_2050, "Second CA")
    t.is_ca = True
    t.path_len = 0
    t.key_usage = KeyUsage(False, True, True)
    return t^


def _issue(t: CertificateTemplate, subject: List[UInt8]) raises -> List[UInt8]:
    var ca_key = P256PrivateKey.from_pem(_CA_KEY_PKCS8_PEM)
    return certificate_sign(t, Span(subject), ca_key, Span(_cert_der(_CA_CERT_PEM)))


def _issue_error(t: CertificateTemplate) -> String:
    try:
        var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
        _ = _issue(t, host.public_key_der())
    except e:
        return String(e)
    return String("no error")


def _sign_error(
    subject: List[UInt8], issuer_key_pem: String, issuer: List[UInt8]
) -> String:
    try:
        var key = P256PrivateKey.from_pem(issuer_key_pem)
        _ = certificate_sign(_host_template(), Span(subject), key, Span(issuer))
    except e:
        return String(e)
    return String("no error")


def _now() -> Tuple[UInt16, UInt8, UInt8, UInt8, UInt8, UInt8]:
    return (UInt16(2026), UInt8(12), UInt8(4), UInt8(12), UInt8(0), UInt8(0))


# -----------------------------------------------------------------------------
# A host certificate issued from the Rust enroller's request
# -----------------------------------------------------------------------------


def test_certificate_issued_from_the_rust_csr_verifies_under_the_ca() raises:
    var request = csr_parse(Span(pem_decode(_HOST_CSR_PEM, "CERTIFICATE REQUEST")))
    var der = _issue(_host_template(), request.public_key_der)
    var cert = x509_parse_certificate(Span(der))
    var ca = x509_parse_certificate(Span(_cert_der(_CA_CERT_PEM)))
    assert_true(_verifies_under(cert, ca))
    assert_true(_same_name(cert, ca))
    assert_equal(cert.version, 2)
    assert_true(_same(cert.serial_number, [0x02]))
    assert_equal(len(cert.subject), 1)
    assert_equal(cert.subject[0].value, "host:h-0001")
    assert_equal(cert.not_before.year, 2026)
    assert_equal(cert.not_before.month, 12)
    assert_equal(cert.not_before.day, 1)
    assert_equal(cert.not_after.day, 8)
    assert_equal(cert.not_after.hour, 0)
    # The certified key is the request's.
    var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    assert_true(host.matches_certificate(Span(der)))
    var ca_key = P256PrivateKey.from_pem(_CA_KEY_PKCS8_PEM)
    assert_false(ca_key.matches_certificate(Span(der)))


def test_issued_host_certificate_carries_the_san_and_eku() raises:
    var request = csr_parse(Span(pem_decode(_HOST_CSR_PEM, "CERTIFICATE REQUEST")))
    var cert = x509_parse_certificate(
        Span(_issue(_host_template(), request.public_key_der))
    )
    var names = x509_subject_alt_names(cert).value().copy()
    assert_equal(len(names.uris), 1)
    assert_equal(names.uris[0], _HOST_ROLE_URI)
    assert_equal(len(names.dns_names), 1)
    assert_equal(names.dns_names[0], "h-0001")
    assert_equal(len(names.ip_addresses), 0)
    assert_equal(names.other_names, 0)
    var eku = x509_extended_key_usage(cert).value().copy()
    assert_equal(len(eku.purposes), 1)
    assert_true(eku.has(x509_oid_kp_client_auth()))
    assert_false(eku.has(x509_oid_kp_server_auth()))
    var bc = x509_basic_constraints(cert).value().copy()
    assert_false(bc.ca)
    assert_false(Bool(bc.path_len))
    # basicConstraints CA:FALSE (an empty SEQUENCE), critical; keyUsage
    # digitalSignature, critical; the other two non-critical.
    _expect_extension(cert, [2, 5, 29, 19], True, [0x30, 0x00])
    _expect_extension(cert, [2, 5, 29, 15], True, [0x03, 0x02, 0x07, 0x80])
    assert_false(cert.extensions[_extension(cert, [2, 5, 29, 17])].critical)
    assert_false(cert.extensions[_extension(cert, [2, 5, 29, 37])].critical)
    assert_equal(len(cert.extensions), 4)


def test_server_certificate_passes_chain_validation_under_the_ca() raises:
    var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    var leaf = x509_parse_certificate(
        Span(_issue(_server_template(), host.public_key_der()))
    )
    var names = x509_subject_alt_names(leaf).value().copy()
    assert_equal(len(names.uris), 0)
    assert_equal(len(names.dns_names), 2)
    assert_equal(names.dns_names[0], "coordinator.example")
    assert_equal(names.dns_names[1], "alt.example")
    var chain = List[X509Certificate]()
    chain.append(leaf^)
    var anchors = List[X509Certificate]()
    anchors.append(x509_parse_certificate(Span(_cert_der(_CA_CERT_PEM))))
    assert_true(chain_verify(chain, anchors, _now()))


def test_both_purposes_and_no_key_usage() raises:
    var t = CertificateTemplate(4, _DEC_01_2026, _DEC_01_2026 + 1, "both")
    t.client_auth = True
    t.server_auth = True
    var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    var cert = x509_parse_certificate(Span(_issue(t, host.public_key_der())))
    var eku = x509_extended_key_usage(cert).value().copy()
    assert_equal(len(eku.purposes), 2)
    assert_true(eku.has(x509_oid_kp_client_auth()))
    assert_true(eku.has(x509_oid_kp_server_auth()))
    assert_equal(_extension(cert, [2, 5, 29, 15]), -1)
    assert_equal(_extension(cert, [2, 5, 29, 17]), -1)
    # One second of validity.
    assert_equal(cert.not_before.second, 0)
    assert_equal(cert.not_after.second, 1)
    assert_equal(cert.not_before.day, cert.not_after.day)
    # Non-critical, clientAuth (1.3.6.1.5.5.7.3.2) then serverAuth (.1): the
    # order the template's fields name them.
    _expect_extension(
        cert,
        [2, 5, 29, 37],
        False,
        [
            0x30, 0x14,
            0x06, 0x08, 0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x02,
            0x06, 0x08, 0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01,
        ],
    )


def test_a_validity_of_one_instant_is_accepted() raises:
    var t = CertificateTemplate(4, _DEC_01_2026, _DEC_01_2026, "instant")
    var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    var cert = x509_parse_certificate(Span(_issue(t, host.public_key_der())))
    assert_equal(cert.not_before.second, cert.not_after.second)
    assert_equal(cert.not_before.day, cert.not_after.day)


def test_serials_with_the_top_bit_set() raises:
    var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    var t = _host_template()
    t.serial = 0x8000000000000000
    var cert = x509_parse_certificate(Span(_issue(t, host.public_key_der())))
    assert_true(_same(cert.serial_number, [0x80, 0, 0, 0, 0, 0, 0, 0]))
    t.serial = 0xFFFFFFFFFFFFFFFF
    cert = x509_parse_certificate(Span(_issue(t, host.public_key_der())))
    assert_true(
        _same(
            cert.serial_number,
            [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF],
        )
    )
    t.serial = 1
    cert = x509_parse_certificate(Span(_issue(t, host.public_key_der())))
    assert_true(_same(cert.serial_number, [0x01]))


def test_a_validity_from_2050_is_written_as_generalized_time() raises:
    var t = CertificateTemplate(5, _JAN_01_2050, _LAST_SECOND_OF_9999, "late")
    var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    var cert = x509_parse_certificate(Span(_issue(t, host.public_key_der())))
    assert_equal(cert.not_before.year, 2050)
    assert_equal(cert.not_after.year, 9999)
    assert_equal(cert.not_after.second, 59)


# -----------------------------------------------------------------------------
# A self-signed CA, and a certificate issued under it
# -----------------------------------------------------------------------------


def test_self_signed_ca_certificate() raises:
    var key = P256PrivateKey.from_pem(_OTHER_KEY_PKCS8_PEM)
    var der = certificate_self_sign(_ca_template(), key)
    var ca = x509_parse_certificate(Span(der))
    assert_true(_verifies_under(ca, ca))
    assert_true(_same_name(ca, ca))
    assert_equal(ca.subject[0].value, "Second CA")
    assert_true(key.matches_certificate(Span(der)))
    # basicConstraints CA:TRUE pathlen:0 and keyUsage keyCertSign cRLSign,
    # both critical; no subjectAltName and no extKeyUsage.
    _expect_extension(
        ca, [2, 5, 29, 19], True, [0x30, 0x06, 0x01, 0x01, 0xFF, 0x02, 0x01, 0x00]
    )
    _expect_extension(ca, [2, 5, 29, 15], True, [0x03, 0x02, 0x01, 0x06])
    assert_equal(len(ca.extensions), 2)
    # A server certificate under it validates against it.
    var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    var leaf = certificate_sign(_server_template(), Span(host.public_key_der()), key, Span(der))
    var chain = List[X509Certificate]()
    chain.append(x509_parse_certificate(Span(leaf)))
    var anchors = List[X509Certificate]()
    anchors.append(ca^)
    assert_true(chain_verify(chain, anchors, _now()))


def test_ca_with_a_path_length_of_2() raises:
    var t = _ca_template()
    t.path_len = 2
    var key = P256PrivateKey.from_pem(_OTHER_KEY_PKCS8_PEM)
    var ca = x509_parse_certificate(Span(certificate_self_sign(t, key)))
    _expect_extension(
        ca, [2, 5, 29, 19], True, [0x30, 0x06, 0x01, 0x01, 0xFF, 0x02, 0x01, 0x02]
    )
    assert_equal(x509_basic_constraints(ca).value().path_len.value(), 2)


def test_ca_without_a_path_length() raises:
    var t = _ca_template()
    t.path_len = None
    var key = P256PrivateKey.from_pem(_OTHER_KEY_PKCS8_PEM)
    var ca = x509_parse_certificate(Span(certificate_self_sign(t, key)))
    _expect_extension(ca, [2, 5, 29, 19], True, [0x30, 0x03, 0x01, 0x01, 0xFF])
    var bc = x509_basic_constraints(ca).value().copy()
    assert_true(bc.ca)
    assert_false(Bool(bc.path_len))


# -----------------------------------------------------------------------------
# What chain validation refuses in an issued certificate
# -----------------------------------------------------------------------------


def test_an_issued_certificate_is_expired_after_its_validity() raises:
    var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    var leaf = _issue(_server_template(), host.public_key_der())
    var after = (
        UInt16(2026), UInt8(12), UInt8(8), UInt8(0), UInt8(0), UInt8(1)
    )
    assert_equal(
        _chain_error(leaf, _cert_der(_CA_CERT_PEM), after),
        "Cert chain: cert 0 not currently valid (validity period violated)",
    )
    var before = (
        UInt16(2026), UInt8(11), UInt8(30), UInt8(23), UInt8(59), UInt8(59)
    )
    assert_equal(
        _chain_error(leaf, _cert_der(_CA_CERT_PEM), before),
        "Cert chain: cert 0 not currently valid (validity period violated)",
    )


def test_a_ca_of_the_same_name_and_another_key_is_not_the_issuer() raises:
    # A self-signed "Example CA" of the other key: same subject as the CA
    # that signed the leaf, so only the signature tells them apart.
    var impostor = CertificateTemplate(1, _DEC_01_2026, _JAN_01_2050, "Example CA")
    impostor.is_ca = True
    impostor.path_len = 0
    impostor.key_usage = KeyUsage(False, True, True)
    var other = P256PrivateKey.from_pem(_OTHER_KEY_PKCS8_PEM)
    var impostor_der = certificate_self_sign(impostor, other)
    var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    var leaf = _issue(_server_template(), host.public_key_der())
    assert_true(
        _same_name(
            x509_parse_certificate(Span(leaf)),
            x509_parse_certificate(Span(impostor_der)),
        )
    )
    assert_equal(
        _chain_error(leaf, impostor_der, _now()),
        "Cert chain: terminal cert does not chain to any trust anchor",
    )


# -----------------------------------------------------------------------------
# Refusals
# -----------------------------------------------------------------------------


def test_an_issuer_key_that_is_not_the_ca_key_is_refused() raises:
    var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    assert_equal(
        _sign_error(host.public_key_der(), _OTHER_KEY_PKCS8_PEM, _cert_der(_CA_CERT_PEM)),
        "KeyMismatch: certificate_sign: the issuer key is not the key of the"
        " issuer certificate",
    )


def test_fields_out_of_range_are_refused() raises:
    var t = _host_template()
    t.serial = 0
    assert_equal(_issue_error(t), "BadField: certificate_sign: the serial number is 0")
    t = _host_template()
    t.not_after = t.not_before - 1
    assert_equal(
        _issue_error(t),
        "BadField: certificate_sign: the validity ends before it starts",
    )
    t = _host_template()
    t.path_len = 0
    assert_equal(
        _issue_error(t),
        "BadField: certificate_sign: a path length is set on a certificate"
        " that is not a CA",
    )
    t = _ca_template()
    t.path_len = -1
    assert_equal(
        _issue_error(t), "BadField: certificate_sign: the path length is negative"
    )
    t = _host_template()
    t.uri_names.append("urn:example:rôle")
    assert_equal(_issue_error(t), "BadField: certificate_sign: a URI name is not ASCII")
    t = _host_template()
    t.dns_names.append("héte.example")
    assert_equal(_issue_error(t), "BadField: certificate_sign: a DNS name is not ASCII")
    t = _host_template()
    t.not_after = _LAST_SECOND_OF_9999 + 1
    assert_equal(
        _issue_error(t),
        "BadField: certificate_sign: the validity is outside the years 0 to 9999",
    )


def test_a_self_signed_template_out_of_range_is_refused() raises:
    var t = _ca_template()
    t.serial = 0
    var key = P256PrivateKey.from_pem(_OTHER_KEY_PKCS8_PEM)
    var message = String("no error")
    try:
        _ = certificate_self_sign(t, key)
    except e:
        message = String(e)
    assert_equal(message, "BadField: certificate_self_sign: the serial number is 0")


def test_a_subject_key_that_is_not_p256_or_not_der_is_refused() raises:
    var ca = _cert_der(_CA_CERT_PEM)
    assert_equal(
        _sign_error(_bytes_of_hex(_P384_SPKI_HEX), _CA_KEY_PKCS8_PEM, ca),
        "NotP256: certificate_sign: the key is not an ECDSA P-256 key",
    )
    assert_equal(
        _sign_error([0x30, 0x00], _CA_KEY_PKCS8_PEM, ca),
        "NotDer: certificate_sign: not one DER SubjectPublicKeyInfo",
    )
    var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    var spki = host.public_key_der()
    spki.append(0x00)
    assert_equal(
        _sign_error(spki, _CA_KEY_PKCS8_PEM, ca),
        "NotDer: certificate_sign: bytes follow the SubjectPublicKeyInfo",
    )


def test_an_issuer_certificate_that_is_not_der_is_refused() raises:
    var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    var ca = _cert_der(_CA_CERT_PEM)
    _ = ca.pop()
    assert_equal(
        _sign_error(host.public_key_der(), _CA_KEY_PKCS8_PEM, ca),
        "NotDer: certificate_sign: not one DER X.509 certificate",
    )
    ca = _cert_der(_CA_CERT_PEM)
    ca.append(0x00)
    assert_equal(
        _sign_error(host.public_key_der(), _CA_KEY_PKCS8_PEM, ca),
        "NotDer: certificate_sign: bytes follow the certificate",
    )


# -----------------------------------------------------------------------------
# IP addresses in the subjectAltName
# -----------------------------------------------------------------------------


def _ipv4() -> List[UInt8]:
    """192.0.2.7 (RFC 5737 documentation range)."""
    return [192, 0, 2, 7]


def _ipv6() -> List[UInt8]:
    """2001:db8::7 (RFC 3849 documentation range)."""
    return [0x20, 0x01, 0x0D, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x07]


def _ip_server_template() -> CertificateTemplate:
    var t = _server_template()
    t.ip_addresses.append(_ipv4())
    t.ip_addresses.append(_ipv6())
    return t^


def _ip_server_certificate() raises -> X509Certificate:
    var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    return x509_parse_certificate(
        Span(_issue(_ip_server_template(), host.public_key_der()))
    )


def _bytes_of(text: String) -> List[UInt8]:
    var bytes = text.as_bytes()
    var out = List[UInt8]()
    for i in range(len(bytes)):
        out.append(bytes[i])
    return out^


def _alt_names_value(cert: X509Certificate) raises -> List[UInt8]:
    var at = _extension(cert, [2, 5, 29, 17])
    assert_true(at >= 0)
    assert_false(cert.extensions[at].critical)
    return cert.extensions[at].value.copy()


def _bytes_error(t: CertificateTemplate) -> String:
    try:
        var key = P256PrivateKey.from_pem(_OTHER_KEY_PKCS8_PEM)
        _ = certificate_self_sign(t, key)
    except e:
        return String(e)
    return String("no error")


def test_ip_addresses_parse_back_after_the_dns_names_in_order() raises:
    var cert = _ip_server_certificate()
    var names = x509_subject_alt_names(cert).value().copy()
    assert_equal(len(names.uris), 0)
    assert_equal(len(names.dns_names), 2)
    assert_equal(names.dns_names[0], "coordinator.example")
    assert_equal(names.dns_names[1], "alt.example")
    assert_equal(len(names.ip_addresses), 2)
    assert_equal(hex_lower(Span(names.ip_addresses[0])), "c0000207")
    assert_equal(
        hex_lower(Span(names.ip_addresses[1])), "20010db8000000000000000000000007"
    )
    assert_equal(names.other_names, 0)
    var chain = List[X509Certificate]()
    chain.append(cert^)
    var anchors = List[X509Certificate]()
    anchors.append(x509_parse_certificate(Span(_cert_der(_CA_CERT_PEM))))
    assert_true(chain_verify(chain, anchors, _now()))


def test_the_name_matcher_takes_each_ip_address_and_no_other() raises:
    var cert = _ip_server_certificate()
    assert_true(match_hostname(cert, "192.0.2.7"))
    assert_true(match_hostname(cert, "2001:db8::7"))
    assert_true(match_hostname(cert, "2001:DB8:0:0:0:0:0:7"))
    assert_true(match_hostname(cert, "coordinator.example"))
    assert_false(match_hostname(cert, "192.0.2.8"))
    assert_false(match_hostname(cert, "2001:db8::8"))
    # The IPv4-mapped form of 192.0.2.7 is another (16-byte) address.
    assert_false(match_hostname(cert, "::ffff:192.0.2.7"))
    # Text with a ':' that is not an IPv6 literal names no address.
    assert_false(match_hostname(cert, "2001:db8::7%eth0"))
    assert_false(match_hostname(cert, "[2001:db8::7]"))
    assert_false(match_hostname(cert, "other.example"))


def test_the_alt_names_are_the_uris_then_the_dns_names_then_the_ip_addresses() raises:
    var t = _host_template()  # one URI and one DNS name
    t.ip_addresses.append(_ipv4())
    var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    var cert = x509_parse_certificate(Span(_issue(t, host.public_key_der())))
    # GeneralNames: [6] the URI, [2] the DNS name, [7] the IPv4 address.
    var want: List[UInt8] = [0x30, 0x2A, 0x86, 0x1A]
    want.extend(_bytes_of(_HOST_ROLE_URI))
    want.append(0x82)
    want.append(0x06)
    want.extend(_bytes_of("h-0001"))
    want.append(0x87)
    want.append(0x04)
    want.extend(_ipv4())
    assert_equal(hex_lower(Span(_alt_names_value(cert))), hex_lower(Span(want)))


def test_a_template_with_ip_addresses_only_writes_them_alone() raises:
    var t = CertificateTemplate(5, _DEC_01_2026, _DEC_08_2026, "address only")
    t.ip_addresses.append(_ipv6())
    var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    var cert = x509_parse_certificate(Span(_issue(t, host.public_key_der())))
    var want: List[UInt8] = [0x30, 0x12, 0x87, 0x10]
    want.extend(_ipv6())
    assert_equal(hex_lower(Span(_alt_names_value(cert))), hex_lower(Span(want)))
    assert_true(match_hostname(cert, "2001:db8::7"))
    assert_false(match_hostname(cert, "192.0.2.7"))


def test_a_template_with_no_names_writes_no_alt_names() raises:
    var t = CertificateTemplate(6, _DEC_01_2026, _DEC_08_2026, "no names")
    var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    var cert = x509_parse_certificate(Span(_issue(t, host.public_key_der())))
    assert_equal(_extension(cert, [2, 5, 29, 17]), -1)
    assert_false(Bool(x509_subject_alt_names(cert)))


def test_an_ip_address_of_another_length_is_refused_before_signing() raises:
    var lengths: List[Int] = [0, 3, 5, 15, 17]
    for i in range(len(lengths)):
        var n = lengths[i]
        var t = _ip_server_template()
        t.ip_addresses.append(List[UInt8](length=n, fill=7))
        assert_equal(
            _issue_error(t),
            "BadField: certificate_sign: an IP address is "
            + String(n)
            + " bytes, not 4 (IPv4) or 16 (IPv6)",
        )
    # The first address out of range is refused, wherever it is in the list.
    var t = CertificateTemplate(7, _DEC_01_2026, _DEC_08_2026, "five bytes")
    t.ip_addresses.append(List[UInt8](length=5, fill=7))
    t.ip_addresses.append(_ipv4())
    assert_equal(
        _bytes_error(t),
        "BadField: certificate_self_sign: an IP address is 5 bytes, not 4"
        " (IPv4) or 16 (IPv6)",
    )


def test_a_template_with_dns_names_only_is_the_certificate_main_issues() raises:
    # The TBSCertificate of `_server_template()` for the host key, as this
    # library wrote it before templates took IP addresses. The signature is
    # not compared: an ECDSA signature takes a fresh nonce each time.
    var host = P256PrivateKey.from_pem(_HOST_KEY_PKCS8_PEM)
    var cert = x509_parse_certificate(
        Span(_issue(_server_template(), host.public_key_der()))
    )
    assert_equal(hex_lower(Span(cert.tbs_raw)), _SERVER_TBS_HEX)
    var ca = x509_parse_certificate(Span(_cert_der(_CA_CERT_PEM)))
    assert_true(_verifies_under(cert, ca))


def main() raises:
    test_certificate_issued_from_the_rust_csr_verifies_under_the_ca()
    test_issued_host_certificate_carries_the_san_and_eku()
    test_server_certificate_passes_chain_validation_under_the_ca()
    test_both_purposes_and_no_key_usage()
    test_a_validity_of_one_instant_is_accepted()
    test_serials_with_the_top_bit_set()
    test_a_validity_from_2050_is_written_as_generalized_time()
    test_self_signed_ca_certificate()
    test_ca_with_a_path_length_of_2()
    test_ca_without_a_path_length()
    test_an_issued_certificate_is_expired_after_its_validity()
    test_a_ca_of_the_same_name_and_another_key_is_not_the_issuer()
    test_an_issuer_key_that_is_not_the_ca_key_is_refused()
    test_fields_out_of_range_are_refused()
    test_a_self_signed_template_out_of_range_is_refused()
    test_a_subject_key_that_is_not_p256_or_not_der_is_refused()
    test_an_issuer_certificate_that_is_not_der_is_refused()
    test_ip_addresses_parse_back_after_the_dns_names_in_order()
    test_the_name_matcher_takes_each_ip_address_and_no_other()
    test_the_alt_names_are_the_uris_then_the_dns_names_then_the_ip_addresses()
    test_a_template_with_ip_addresses_only_writes_them_alone()
    test_a_template_with_no_names_writes_no_alt_names()
    test_an_ip_address_of_another_length_is_refused_before_signing()
    test_a_template_with_dns_names_only_is_the_certificate_main_issues()
