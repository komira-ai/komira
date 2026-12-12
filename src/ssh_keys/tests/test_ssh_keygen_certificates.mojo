# =============================================================================
# ssh_keys/tests/test_ssh_keygen_certificates.mojo — certificates signed here
# equal the ones OpenSSH's `ssh-keygen -s` wrote.
# =============================================================================
#
# The fixtures (tests/fixtures/README.md) are a CA key, a user key and a host
# key made by `ssh-keygen`, and the user and the host certificate
# `ssh-keygen -s` signed for them. Holds, byte for byte, that the package
# signs the same certificate for the same CA key, key, nonce, serial, key id,
# principals, validity and options, for each kind; that the certificates
# `ssh-keygen` wrote read back field by field; and that what the package
# signs reads back as the spec it was given.
# =============================================================================

from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_true

from encoding import base64_decode, hex_decode, hex_encode
from ssh_keys import (
    CERTIFICATE_TYPE,
    CertOption,
    Certificate,
    CertificateKind,
    CertificateSpec,
    parse_certificate,
    parse_private_key,
    parse_public_key,
    sign_certificate,
)

comptime _DIR = "src/ssh_keys/tests/fixtures/"

# The nonces `ssh-keygen -s` drew for the two certificates of the fixtures.
comptime USER_NONCE = "b4a42cd801aee1a9afd7d024c0fa10675dfdbdba2e212dbf7bbcf7f95f903fb4"
comptime HOST_NONCE = "f0b197332c420131031465a6fae7ad2eef4b8255b2a051e3b1dec42c9dbb3c31"

# 2027-01-01T00:00:00Z, eight hours later, and a year later.
comptime VALID_AFTER: UInt64 = 1798761600
comptime USER_VALID_BEFORE: UInt64 = 1798790400
comptime HOST_VALID_BEFORE: UInt64 = 1830297600


def _fixture(name: String) raises -> String:
    return String(Path(String(_DIR, name)).read_text().strip())


def _bytes(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    for b in text.as_bytes():
        out.append(b)
    return out^


def _user_spec() -> CertificateSpec:
    var principals = List[String]()
    principals.append("hk-host-0001")
    principals.append("maintenance")
    var extensions = List[CertOption]()
    extensions.append(CertOption("permit-pty"))
    return CertificateSpec(
        kind=CertificateKind.USER,
        serial=42,
        key_id="operator-1 for host-0001",
        principals=principals^,
        valid_after=VALID_AFTER,
        valid_before=USER_VALID_BEFORE,
        critical_options=List[CertOption](),
        extensions=extensions^,
    )


def _host_spec() -> CertificateSpec:
    var principals = List[String]()
    principals.append("host-0001.example.org")
    return CertificateSpec(
        kind=CertificateKind.HOST,
        serial=7,
        key_id="host-0001",
        principals=principals^,
        valid_after=VALID_AFTER,
        valid_before=HOST_VALID_BEFORE,
        critical_options=List[CertOption](),
        extensions=List[CertOption](),
    )


def _assert_spec(got: CertificateSpec, want: CertificateSpec) raises:
    assert_equal(String(got.kind), String(want.kind))
    assert_equal(got.serial, want.serial)
    assert_equal(got.key_id, want.key_id)
    assert_equal(len(got.principals), len(want.principals))
    for i in range(len(want.principals)):
        assert_equal(got.principals[i], want.principals[i])
    assert_equal(got.valid_after, want.valid_after)
    assert_equal(got.valid_before, want.valid_before)
    assert_equal(len(got.critical_options), len(want.critical_options))
    assert_equal(len(got.extensions), len(want.extensions))
    for i in range(len(want.extensions)):
        assert_equal(got.extensions[i].name, want.extensions[i].name)
        assert_equal(len(got.extensions[i].data), len(want.extensions[i].data))
    assert_true(got == want)


def test_a_user_certificate_signed_here_equals_the_one_ssh_keygen_wrote() raises:
    var ca = parse_private_key(_fixture("ca_ed25519"))
    var key = parse_public_key(_fixture("user_ed25519.pub"))
    var nonce = hex_decode(USER_NONCE)
    var cert = sign_certificate(ca, key, _user_spec(), Span(nonce))
    var keygen = base64_decode(_fixture("user_cert.b64"))
    assert_equal(hex_encode(Span(cert.blob())), hex_encode(Span(keygen)))
    assert_equal(
        cert.line(), String(CERTIFICATE_TYPE, " ", _fixture("user_cert.b64"))
    )


def test_a_host_certificate_signed_here_equals_the_one_ssh_keygen_wrote() raises:
    var ca = parse_private_key(_fixture("ca_ed25519"))
    var key = parse_public_key(_fixture("host_ed25519.pub"))
    var nonce = hex_decode(HOST_NONCE)
    var cert = sign_certificate(ca, key, _host_spec(), Span(nonce))
    var keygen = base64_decode(_fixture("host_cert.b64"))
    assert_equal(hex_encode(Span(cert.blob())), hex_encode(Span(keygen)))
    assert_equal(
        cert.line(), String(CERTIFICATE_TYPE, " ", _fixture("host_cert.b64"))
    )


def test_the_user_certificate_ssh_keygen_wrote_reads_back_field_by_field() raises:
    var line = String(
        CERTIFICATE_TYPE,
        " ",
        _fixture("user_cert.b64"),
        " ssh-keys-fixture-user",
    )
    var cert = parse_certificate(line)
    _assert_spec(cert.spec(), _user_spec())
    assert_equal(hex_encode(Span(cert.nonce())), USER_NONCE)
    assert_true(cert.key() == parse_public_key(_fixture("user_ed25519.pub")))
    assert_true(
        cert.signature_key() == parse_public_key(_fixture("ca_ed25519.pub"))
    )
    assert_equal(cert.line(), String(CERTIFICATE_TYPE, " ", _fixture("user_cert.b64")))


def test_the_host_certificate_ssh_keygen_wrote_reads_back_field_by_field() raises:
    var cert = parse_certificate(
        String(CERTIFICATE_TYPE, " ", _fixture("host_cert.b64"))
    )
    _assert_spec(cert.spec(), _host_spec())
    assert_equal(hex_encode(Span(cert.nonce())), HOST_NONCE)
    assert_true(cert.key() == parse_public_key(_fixture("host_ed25519.pub")))
    assert_true(
        cert.signature_key() == parse_public_key(_fixture("ca_ed25519.pub"))
    )


def test_a_certificate_signed_here_reads_back_as_its_spec() raises:
    var ca = parse_private_key(_fixture("ca_ed25519"))
    var key = parse_public_key(_fixture("user_ed25519.pub"))
    var nonce = hex_decode(USER_NONCE)
    var spec = _user_spec()
    spec.critical_options.append(
        CertOption("force-command", _bytes("uptime"))
    )
    spec.critical_options.append(
        CertOption("source-address", _bytes("192.0.2.0/24"))
    )
    spec.extensions.append(CertOption("permit-user-rc"))
    var signed = sign_certificate(ca, key, spec, Span(nonce))
    var read = parse_certificate(signed.line())
    _assert_spec(read.spec(), spec)
    assert_equal(read.spec().critical_options[0].name, "force-command")
    assert_equal(
        hex_encode(Span(read.spec().critical_options[0].data)),
        hex_encode("uptime".as_bytes()),
    )
    assert_true(read.signature_key() == ca.public_key())
    assert_equal(hex_encode(Span(read.blob())), hex_encode(Span(signed.blob())))


def test_the_same_inputs_with_another_nonce_sign_another_certificate() raises:
    var ca = parse_private_key(_fixture("ca_ed25519"))
    var key = parse_public_key(_fixture("user_ed25519.pub"))
    var nonce = hex_decode(USER_NONCE)
    var first = sign_certificate(ca, key, _user_spec(), Span(nonce))
    nonce[0] ^= 1
    var second = sign_certificate(ca, key, _user_spec(), Span(nonce))
    assert_true(first.line() != second.line())
    _assert_spec(parse_certificate(second.line()).spec(), _user_spec())


def test_specs_that_differ_in_any_field_are_not_equal() raises:
    var base = _user_spec()
    assert_true(base == _user_spec())
    var other = _user_spec()
    other.kind = CertificateKind.HOST
    assert_true(not (other == base))
    other = _user_spec()
    other.serial = 43
    assert_true(not (other == base))
    other = _user_spec()
    other.key_id = "operator-2 for host-0001"
    assert_true(not (other == base))
    other = _user_spec()
    other.valid_after = VALID_AFTER + 1
    assert_true(not (other == base))
    other = _user_spec()
    other.valid_before = USER_VALID_BEFORE + 1
    assert_true(not (other == base))
    other = _user_spec()
    _ = other.principals.pop()
    assert_true(not (other == base))
    other = _user_spec()
    other.principals[1] = "maintenanc"
    assert_true(not (other == base))
    other = _user_spec()
    other.critical_options.append(CertOption("force-command"))
    assert_true(not (other == base))
    other = _user_spec()
    other.extensions.append(CertOption("permit-user-rc"))
    assert_true(not (other == base))
    other = _user_spec()
    other.extensions[0] = CertOption("permit-pty", _bytes("x"))
    assert_true(not (other == base))
    other = _user_spec()
    other.extensions[0] = CertOption("permit-ptx")
    assert_true(not (other == base))
    var with_option = _user_spec()
    with_option.critical_options.append(CertOption("force-command", _bytes("a")))
    other = with_option.copy()
    other.critical_options[0] = CertOption("force-command", _bytes("b"))
    assert_true(not (other == with_option))
    assert_true(with_option.copy() == with_option)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
