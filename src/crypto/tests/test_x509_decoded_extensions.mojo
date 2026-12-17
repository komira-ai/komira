# =============================================================================
# crypto/tests/test_x509_decoded_extensions.mojo
#
# The decoded accessors of three X.509 extensions: x509_subject_alt_names,
# x509_extended_key_usage and x509_basic_constraints.
#
#   * Two fixture certificates (the DER of the PEM files under
#     http_core/tests/fixtures/tls, inlined below):
#       - client_cert.pem, an end-entity certificate: SAN DNS:host-a.example,
#         URI:urn:example:role:agent, IP:192.0.2.7; extended key usage
#         clientAuth; basicConstraints cA FALSE (critical, no pathLen);
#       - other_ca.pem, a CA certificate: no SAN, no extended key usage;
#         basicConstraints cA TRUE, pathLen 0.
#   * Extension values assembled here byte by byte, set on a parsed
#     certificate in place of its own extensions: the accepted shapes the
#     fixtures do not carry and every refusal, matched on its message.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from crypto.cert.asn1 import der_oid_eq
from crypto.cert.x509 import (
    BasicConstraints,
    ExtendedKeyUsage,
    Extension,
    SubjectAltNames,
    X509Certificate,
    x509_basic_constraints,
    x509_extended_key_usage,
    x509_oid_kp_client_auth,
    x509_oid_kp_server_auth,
    x509_parse_certificate,
    x509_subject_alt_names,
)


# -----------------------------------------------------------------------------
# Fixtures
# -----------------------------------------------------------------------------


def _client_cert_hex() -> String:
    return (
        "3082029e30820186a00302010202034b3201300d06092a864886f70d01010b050030233121301f06035504030c186b6f"
        "6d6972615f68747470205465737420526f6f74204341301e170d3236303931353030303030305a170d33363039313230"
        "30303030305a30193117301506035504030c0e686f73742d612e6578616d706c653059301306072a8648ce3d02010608"
        "2a8648ce3d030107034200047d527f8d7edc99a4a68b66848bc2b205bfac997ec45a16642c7892a5e73db3eb9511325a"
        "a760f90edc88e113f12f52d832856fe7df04cf3dd44e27296e55e5cba381af3081ac300c0603551d130101ff04023000"
        "300e0603551d0f0101ff04040302078030130603551d25040c300a06082b0601050507030230370603551d110430302e"
        "820e686f73742d612e6578616d706c65861675726e3a6578616d706c653a726f6c653a6167656e748704c0000207301d"
        "0603551d0e04160414a0393c2eae4466b58d1f03bea82c4a5d28c84657301f0603551d23041830168014336337e77a9c"
        "8643c87000dfecc1aabc653359b5300d06092a864886f70d01010b050003820101004d50eb8bf9b6a010e2b6ce8e8bca"
        "2fb97b05f4841d9758eebaac5a51a593fafa6798a608898a9667c65e81db82ec7cce335e9ecb3fe811161f01385c7a27"
        "b4f3c6e58c2ed30bb2c6b38c9041bc7a2de18a41939e07e569ca1c8264931df08597534cae8e3153a537dbe0a0e712ce"
        "0598564a72abffe8198b0332c5af0fa9ed3b409be1e7441074dbf2fb436b499bb9be50a74e5fa62e2255acdd0bf3060c"
        "49ab8dd88773ccd00d0fe70bd3d6972499ed0ae1fbedd86647e47b5b6a6c6dc91994960db95ca54f2c384caaa0b1beec"
        "da04e3879516a3294135b01ed7476cd56628ecc8abc7b117af6e87d784ee841043efa58e361f32997b4b790e82864cb1"
        "c702"
    )


def _other_ca_hex() -> String:
    return (
        "3082017e30820124a00302010202034b3202300a06082a8648ce3d04030230243122302006035504030c196b6f6d6972"
        "615f68747470204f746865722054657374204341301e170d3236303931353030303030305a170d333630393132303030"
        "3030305a30243122302006035504030c196b6f6d6972615f68747470204f746865722054657374204341305930130607"
        "2a8648ce3d020106082a8648ce3d03010703420004f5877b1e853f6f9b1161f0cfb863576113dbb6f5bfebfadce7ec87"
        "91882c3886f6e25be4590f516b2ac6e951609eb3cd48946b56dd2c58beccd82ec07bb0211ea345304330120603551d13"
        "0101ff040830060101ff020100300e0603551d0f0101ff040403020106301d0603551d0e041604141694dd8f62f1d40f"
        "51a973b70374098f3109e823300a06082a8648ce3d0403020348003045022100a77f7460e802030f443e4ec3d037cf67"
        "06733fe1aea06dee931acf930909e469022011efba8834e140f9e983d17d56cb3029a1b5d272cce2876d0fd60bbaf9b5"
        "5f61"
    )


def _nibble(c: UInt8) raises -> UInt8:
    if c >= UInt8(ord("0")) and c <= UInt8(ord("9")):
        return c - UInt8(ord("0"))
    if c >= UInt8(ord("a")) and c <= UInt8(ord("f")):
        return c - UInt8(ord("a")) + 10
    raise Error("not a lowercase hex digit")


def _unhex(text: String) raises -> List[UInt8]:
    var bytes = text.as_bytes()
    var out = List[UInt8]()
    var i = 0
    while i + 1 < len(bytes):
        out.append((_nibble(bytes[i]) << 4) | _nibble(bytes[i + 1]))
        i += 2
    return out^


def _client_cert() raises -> X509Certificate:
    var der = _unhex(_client_cert_hex())
    return x509_parse_certificate(Span(der))


def _ca_cert() raises -> X509Certificate:
    var der = _unhex(_other_ca_hex())
    return x509_parse_certificate(Span(der))


# -----------------------------------------------------------------------------
# DER and extension builders
# -----------------------------------------------------------------------------


def _b(*vals: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(len(vals)):
        out.append(UInt8(vals[i]))
    return out^


def _cat(*parts: List[UInt8]) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(len(parts)):
        for j in range(len(parts[i])):
            out.append(parts[i][j])
    return out^


def _tlv(tag: Int, content: List[UInt8]) -> List[UInt8]:
    """Short-form length only: every value built here is under 128 bytes."""
    var out = List[UInt8]()
    out.append(UInt8(tag))
    out.append(UInt8(len(content)))
    for j in range(len(content)):
        out.append(content[j])
    return out^


def _text(tag: Int, text: String) -> List[UInt8]:
    var v = List[UInt8]()
    for c in text.as_bytes():
        v.append(c)
    return _tlv(tag, v)


def _seq(content: List[UInt8]) -> List[UInt8]:
    return _tlv(0x30, content)


def _oid(*arcs: Int) -> List[UInt32]:
    var out = List[UInt32]()
    for i in range(len(arcs)):
        out.append(UInt32(arcs[i]))
    return out^


def _san_oid() -> List[UInt32]:
    return _oid(2, 5, 29, 17)


def _eku_oid() -> List[UInt32]:
    return _oid(2, 5, 29, 37)


def _bc_oid() -> List[UInt32]:
    return _oid(2, 5, 29, 19)


def _with(oid: List[UInt32], value: List[UInt8]) raises -> X509Certificate:
    """The CA fixture with `oid` = `value` as its only extension."""
    var cert = _ca_cert()
    cert.extensions = List[Extension]()
    cert.extensions.append(Extension(oid.copy(), False, value.copy()))
    return cert^


def _with_twice(oid: List[UInt32], value: List[UInt8]) raises -> X509Certificate:
    """The CA fixture with `oid` = `value` as its extensions, twice."""
    var cert = _with(oid, value)
    cert.extensions.append(Extension(oid.copy(), False, value.copy()))
    return cert^


def _san_error(cert: X509Certificate) -> String:
    try:
        _ = x509_subject_alt_names(cert)
    except e:
        return String(e)
    return String("no error")


def _eku_error(cert: X509Certificate) -> String:
    try:
        _ = x509_extended_key_usage(cert)
    except e:
        return String(e)
    return String("no error")


def _bc_error(cert: X509Certificate) -> String:
    try:
        _ = x509_basic_constraints(cert)
    except e:
        return String(e)
    return String("no error")


# -----------------------------------------------------------------------------
# The fixture certificates
# -----------------------------------------------------------------------------


def test_client_cert_subject_alt_names() raises:
    var found = x509_subject_alt_names(_client_cert())
    assert_true(Bool(found))
    var names = found.value().copy()
    assert_equal(len(names.dns_names), 1)
    assert_equal(names.dns_names[0], "host-a.example")
    assert_equal(len(names.uris), 1)
    assert_equal(names.uris[0], "urn:example:role:agent")
    assert_equal(len(names.ip_addresses), 1)
    assert_equal(len(names.ip_addresses[0]), 4)
    assert_equal(names.ip_addresses[0][0], UInt8(192))
    assert_equal(names.ip_addresses[0][1], UInt8(0))
    assert_equal(names.ip_addresses[0][2], UInt8(2))
    assert_equal(names.ip_addresses[0][3], UInt8(7))
    assert_equal(names.other_names, 0)


def test_client_cert_extended_key_usage() raises:
    var found = x509_extended_key_usage(_client_cert())
    assert_true(Bool(found))
    var usage = found.value().copy()
    assert_equal(len(usage.purposes), 1)
    assert_true(der_oid_eq(usage.purposes[0], _oid(1, 3, 6, 1, 5, 5, 7, 3, 2)))
    assert_true(usage.has(x509_oid_kp_client_auth()))
    assert_false(usage.has(x509_oid_kp_server_auth()))


def test_client_cert_basic_constraints() raises:
    var found = x509_basic_constraints(_client_cert())
    assert_true(Bool(found))
    var constraints = found.value().copy()
    assert_false(constraints.ca)
    assert_false(Bool(constraints.path_len))


def test_ca_cert_has_no_san_and_no_extended_key_usage() raises:
    var cert = _ca_cert()
    assert_false(Bool(x509_subject_alt_names(cert)))
    assert_false(Bool(x509_extended_key_usage(cert)))


def test_ca_cert_basic_constraints() raises:
    var found = x509_basic_constraints(_ca_cert())
    assert_true(Bool(found))
    var constraints = found.value().copy()
    assert_true(constraints.ca)
    assert_true(Bool(constraints.path_len))
    assert_equal(constraints.path_len.value(), 0)


def test_key_purpose_oids() raises:
    assert_true(der_oid_eq(x509_oid_kp_server_auth(), _oid(1, 3, 6, 1, 5, 5, 7, 3, 1)))
    assert_true(der_oid_eq(x509_oid_kp_client_auth(), _oid(1, 3, 6, 1, 5, 5, 7, 3, 2)))


# -----------------------------------------------------------------------------
# subjectAltName: accepted shapes and refusals
# -----------------------------------------------------------------------------


def test_san_other_forms_are_counted_in_order() raises:
    # rfc822Name [1], dNSName [2] twice, directoryName [4] (constructed),
    # registeredID [8], iPAddress [7] of 16 octets.
    var v6 = List[UInt8]()
    for i in range(16):
        v6.append(UInt8(i))
    var value = _seq(
        _cat(
            _text(0x81, "ops@example.com"),
            _text(0x82, "a.example"),
            _tlv(0xA4, _seq(List[UInt8]())),
            _text(0x82, "b.example"),
            _b(0x88, 0x03, 0x2A, 0x03, 0x04),
            _tlv(0x87, v6),
        )
    )
    var names = x509_subject_alt_names(_with(_san_oid(), value)).value().copy()
    assert_equal(len(names.dns_names), 2)
    assert_equal(names.dns_names[0], "a.example")
    assert_equal(names.dns_names[1], "b.example")
    assert_equal(len(names.uris), 0)
    assert_equal(len(names.ip_addresses), 1)
    assert_equal(len(names.ip_addresses[0]), 16)
    assert_equal(names.ip_addresses[0][15], UInt8(15))
    assert_equal(names.other_names, 3)


def test_san_empty_sequence_has_no_names() raises:
    var names = x509_subject_alt_names(_with(_san_oid(), _seq(List[UInt8]()))).value().copy()
    assert_equal(len(names.dns_names), 0)
    assert_equal(len(names.uris), 0)
    assert_equal(len(names.ip_addresses), 0)
    assert_equal(names.other_names, 0)


def test_san_refusals() raises:
    var one = _seq(_text(0x82, "a.example"))
    assert_equal(
        _san_error(_with_twice(_san_oid(), one)),
        "subjectAltName: the extension appears more than once",
    )
    assert_equal(
        _san_error(_with(_san_oid(), _text(0x82, "a.example"))),
        "subjectAltName: not a SEQUENCE",
    )
    assert_equal(
        _san_error(_with(_san_oid(), _cat(one, _b(0x00)))),
        "subjectAltName: bytes after the SEQUENCE",
    )
    assert_equal(
        _san_error(_with(_san_oid(), _seq(_text(0x16, "a.example")))),
        "subjectAltName: a GeneralName is not context-tagged",
    )
    assert_equal(
        _san_error(_with(_san_oid(), _seq(_text(0x89, "a.example")))),
        "subjectAltName: a GeneralName tag is not one of [0] to [8]",
    )
    assert_equal(
        _san_error(_with(_san_oid(), _seq(_tlv(0x82, _b(0x61, 0xC3, 0xA9))))),
        "der_parse_ia5_string: byte > 0x7F (not IA5)",
    )
    assert_equal(
        _san_error(_with(_san_oid(), _seq(_tlv(0x86, _b(0xFF))))),
        "der_parse_ia5_string: byte > 0x7F (not IA5)",
    )


# -----------------------------------------------------------------------------
# extKeyUsage: accepted shapes and refusals
# -----------------------------------------------------------------------------


def test_eku_purposes_keep_their_order() raises:
    # serverAuth, then clientAuth, then a private purpose 1.2.3.4.
    var value = _seq(
        _cat(
            _b(0x06, 0x08, 0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01),
            _b(0x06, 0x08, 0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x02),
            _b(0x06, 0x03, 0x2A, 0x03, 0x04),
        )
    )
    var usage = x509_extended_key_usage(_with(_eku_oid(), value)).value().copy()
    assert_equal(len(usage.purposes), 3)
    assert_true(der_oid_eq(usage.purposes[0], x509_oid_kp_server_auth()))
    assert_true(der_oid_eq(usage.purposes[1], x509_oid_kp_client_auth()))
    assert_true(der_oid_eq(usage.purposes[2], _oid(1, 2, 3, 4)))
    assert_true(usage.has(_oid(1, 2, 3, 4)))
    assert_false(usage.has(_oid(1, 2, 3, 5)))


def test_eku_refusals() raises:
    var one = _seq(_b(0x06, 0x08, 0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x02))
    assert_equal(
        _eku_error(_with_twice(_eku_oid(), one)),
        "extKeyUsage: the extension appears more than once",
    )
    assert_equal(
        _eku_error(_with(_eku_oid(), _b(0x06, 0x03, 0x2A, 0x03, 0x04))),
        "extKeyUsage: not a SEQUENCE",
    )
    assert_equal(
        _eku_error(_with(_eku_oid(), _cat(one, _b(0x00)))),
        "extKeyUsage: bytes after the SEQUENCE",
    )
    assert_equal(
        _eku_error(_with(_eku_oid(), _seq(List[UInt8]()))),
        "extKeyUsage: no key purpose",
    )
    assert_equal(
        _eku_error(_with(_eku_oid(), _seq(_b(0x04, 0x01, 0x00)))),
        "extKeyUsage: a key purpose is not an OBJECT IDENTIFIER",
    )


# -----------------------------------------------------------------------------
# basicConstraints: accepted shapes and refusals
# -----------------------------------------------------------------------------


def test_bc_empty_sequence_is_not_a_ca() raises:
    var constraints = x509_basic_constraints(_with(_bc_oid(), _seq(List[UInt8]()))).value().copy()
    assert_false(constraints.ca)
    assert_false(Bool(constraints.path_len))


def test_bc_path_len_without_ca_member() raises:
    var constraints = x509_basic_constraints(_with(_bc_oid(), _seq(_b(0x02, 0x01, 0x03)))).value().copy()
    assert_false(constraints.ca)
    assert_equal(constraints.path_len.value(), 3)


def test_bc_ca_true_without_path_len() raises:
    var constraints = x509_basic_constraints(_with(_bc_oid(), _seq(_b(0x01, 0x01, 0xFF)))).value().copy()
    assert_true(constraints.ca)
    assert_false(Bool(constraints.path_len))


def test_bc_absent() raises:
    var cert = _ca_cert()
    cert.extensions = List[Extension]()
    assert_false(Bool(x509_basic_constraints(cert)))


def test_bc_refusals() raises:
    var ca = _seq(_b(0x01, 0x01, 0xFF))
    assert_equal(
        _bc_error(_with_twice(_bc_oid(), ca)),
        "basicConstraints: the extension appears more than once",
    )
    assert_equal(
        _bc_error(_with(_bc_oid(), _b(0x01, 0x01, 0xFF))),
        "basicConstraints: not a SEQUENCE",
    )
    assert_equal(
        _bc_error(_with(_bc_oid(), _cat(ca, _b(0x00)))),
        "basicConstraints: bytes after the SEQUENCE",
    )
    assert_equal(
        _bc_error(_with(_bc_oid(), _seq(_b(0x04, 0x01, 0x00)))),
        "basicConstraints: a member is neither cA nor pathLenConstraint",
    )
    assert_equal(
        _bc_error(_with(_bc_oid(), _seq(_b(0x01, 0x01, 0xFF, 0x01, 0x01, 0xFF)))),
        "basicConstraints: a member is neither cA nor pathLenConstraint",
    )
    assert_equal(
        _bc_error(_with(_bc_oid(), _seq(_b(0x01, 0x01, 0xFF, 0x02, 0x01, 0xFF)))),
        "basicConstraints: pathLenConstraint is negative",
    )
    assert_equal(
        _bc_error(_with(_bc_oid(), _seq(_b(0x02, 0x09, 0x01, 0, 0, 0, 0, 0, 0, 0, 0)))),
        "der_parse_integer_to_int64: value > Int64 range",
    )
    assert_equal(
        _bc_error(_with(_bc_oid(), _seq(_b(0x02, 0x01, 0x01, 0x02, 0x01, 0x01)))),
        "basicConstraints: a member follows pathLenConstraint",
    )


def main() raises:
    test_client_cert_subject_alt_names()
    test_client_cert_extended_key_usage()
    test_client_cert_basic_constraints()
    test_ca_cert_has_no_san_and_no_extended_key_usage()
    test_ca_cert_basic_constraints()
    test_key_purpose_oids()
    test_san_other_forms_are_counted_in_order()
    test_san_empty_sequence_has_no_names()
    test_san_refusals()
    test_eku_purposes_keep_their_order()
    test_eku_refusals()
    test_bc_empty_sequence_is_not_a_ca()
    test_bc_path_len_without_ca_member()
    test_bc_ca_true_without_path_len()
    test_bc_absent()
    test_bc_refusals()
