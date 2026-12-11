# =============================================================================
# ssh_keys/tests/test_certificate_refusals.mojo — what `parse_certificate`
# and `sign_certificate` refuse.
# =============================================================================
#
# Holds that the user certificate `ssh-keygen` wrote, cut at every length, is
# refused as truncated; that a byte after it, a changed byte of its body or of
# its signature, and a line whose type is not the certificate's are refused;
# and, with certificates written field by field here and signed with
# `crypto`'s Ed25519 so that only the field under test is wrong, that each
# structural rule is held: the kind, the key's length, UTF-8 text, the order
# of the options, the CA key's type and length, the signature's type, length
# and end. Then that `sign_certificate` refuses a spec OpenSSH would not
# accept or that no clock could use, and a nonce that is not 32 bytes. Every
# refusal is held by its exact message, which never holds a byte of the input.
# =============================================================================

from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_true

from crypto import ed25519_pubkey_from_seed, ed25519_sign
from encoding import base64_decode, base64_encode
from ssh_keys import (
    CERTIFICATE_TYPE,
    MAX_CERTIFICATE_LINE,
    CertOption,
    CertificateKind,
    CertificateSpec,
    Ed25519PrivateKey,
    Ed25519PublicKey,
    SshKeyError,
    SshKeyRefusal,
    parse_certificate,
    sign_certificate,
)

comptime _DIR = "src/ssh_keys/tests/fixtures/"
comptime VALID_AFTER: UInt64 = 1798761600
comptime VALID_BEFORE: UInt64 = 1798790400


def _fixture(name: String) raises -> String:
    return String(Path(String(_DIR, name)).read_text().strip())


def _put_u32(mut out: List[UInt8], n: Int):
    out.append(UInt8((n >> 24) & 0xFF))
    out.append(UInt8((n >> 16) & 0xFF))
    out.append(UInt8((n >> 8) & 0xFF))
    out.append(UInt8(n & 0xFF))


def _put_u64(mut out: List[UInt8], n: UInt64):
    for shift in range(56, -8, -8):
        out.append(UInt8((n >> UInt64(shift)) & 0xFF))


def _put_bytes(mut out: List[UInt8], bytes: List[UInt8]):
    for b in bytes:
        out.append(b)


def _put_string(mut out: List[UInt8], bytes: List[UInt8]):
    _put_u32(out, len(bytes))
    _put_bytes(out, bytes)


def _text(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    for b in text.as_bytes():
        out.append(b)
    return out^


def _filled(n: Int, byte: UInt8) -> List[UInt8]:
    var out = List[UInt8]()
    for _ in range(n):
        out.append(byte)
    return out^


def _seed(start: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(32):
        out.append(UInt8((start + i) & 0xFF))
    return out^


def _array(bytes: List[UInt8]) -> Array[UInt8, 32]:
    var out = Array[UInt8, 32](fill=UInt8(0))
    for i in range(32):
        out[i] = bytes[i]
    return out^


def _public(seed: List[UInt8]) raises -> List[UInt8]:
    var key = ed25519_pubkey_from_seed(Span(seed))
    var out = List[UInt8]()
    for i in range(32):
        out.append(key[i])
    return out^


def _names(names: List[String]) -> List[UInt8]:
    """Options of the given names with empty data, in the given order."""
    var out = List[UInt8]()
    for name in names:
        _put_string(out, _text(name))
        _put_string(out, List[UInt8]())
    return out^


struct _Cert(Copyable, Movable):
    """A certificate's fields as bytes, each of which a test may change before
    `line()` writes the certificate and signs it with `signer`."""

    var type_name: String
    var nonce: List[UInt8]
    var key: List[UInt8]
    var serial: UInt64
    var kind: Int
    var key_id: List[UInt8]
    var principals: List[UInt8]
    var critical_options: List[UInt8]
    var extensions: List[UInt8]
    var reserved: List[UInt8]
    var ca_key_type: String
    var ca_key: List[UInt8]
    var ca_key_trailing: List[UInt8]
    var signer: List[UInt8]
    var signature_type: String
    var signature_cut: Int
    var signature_trailing: List[UInt8]
    var trailing: List[UInt8]

    def __init__(out self) raises:
        self.type_name = String(CERTIFICATE_TYPE)
        self.nonce = _filled(32, 0x5A)
        self.key = _public(_seed(40))
        self.serial = 9
        self.kind = 1
        self.key_id = _text("a key id")
        self.principals = List[UInt8]()
        _put_string(self.principals, _text("operator"))
        self.critical_options = List[UInt8]()
        var extensions = List[String]()
        extensions.append("permit-agent-forwarding")
        extensions.append("permit-pty")
        self.extensions = _names(extensions)
        self.reserved = List[UInt8]()
        self.ca_key_type = "ssh-ed25519"
        self.signer = _seed(80)
        self.ca_key = _public(self.signer)
        self.ca_key_trailing = List[UInt8]()
        self.signature_type = "ssh-ed25519"
        self.signature_cut = 0
        self.signature_trailing = List[UInt8]()
        self.trailing = List[UInt8]()

    def blob(self) raises -> List[UInt8]:
        var body = List[UInt8]()
        _put_string(body, _text(self.type_name))
        _put_string(body, self.nonce)
        _put_string(body, self.key)
        _put_u64(body, self.serial)
        _put_u32(body, self.kind)
        _put_string(body, self.key_id)
        _put_string(body, self.principals)
        _put_u64(body, VALID_AFTER)
        _put_u64(body, VALID_BEFORE)
        _put_string(body, self.critical_options)
        _put_string(body, self.extensions)
        _put_string(body, self.reserved)
        var ca = List[UInt8]()
        _put_string(ca, _text(self.ca_key_type))
        _put_string(ca, self.ca_key)
        _put_bytes(ca, self.ca_key_trailing)
        _put_string(body, ca)
        var raw = ed25519_sign(Span(self.signer), Span(body))
        var signature = List[UInt8]()
        for i in range(64 - self.signature_cut):
            signature.append(raw[i])
        var signed = List[UInt8]()
        _put_string(signed, _text(self.signature_type))
        _put_string(signed, signature)
        _put_bytes(signed, self.signature_trailing)
        _put_string(body, signed)
        _put_bytes(body, self.trailing)
        return body^

    def line(self) raises -> String:
        return _line(self.blob())


def _line(blob: List[UInt8]) -> String:
    return String(CERTIFICATE_TYPE, " ", base64_encode(Span(blob)))


def _refusal(line: String) raises -> SshKeyError:
    try:
        _ = parse_certificate(line)
    except e:
        return e^
    raise Error("accepted")


def _assert_refused(
    line: String, refusal: SshKeyRefusal, message: String
) raises:
    var e = _refusal(line)
    assert_true(e.refusal == refusal)
    assert_equal(String(e.refusal), String(refusal))
    assert_equal(String(e), message)


def _bad(cert: _Cert, message: String) raises:
    _assert_refused(cert.line(), SshKeyRefusal.BAD_CERTIFICATE, message)


def _user_blob() raises -> List[UInt8]:
    return base64_decode(_fixture("user_cert.b64"))


def test_the_ssh_keygen_certificate_cut_at_every_length_is_refused() raises:
    var blob = _user_blob()
    for n in range(1, len(blob)):
        var cut = List[UInt8]()
        for i in range(n):
            cut.append(blob[i])
        _assert_refused(
            _line(cut),
            SshKeyRefusal.TRUNCATED,
            "the certificate ends inside a field",
        )


def test_a_byte_after_the_certificate_is_refused() raises:
    var blob = _user_blob()
    blob.append(0)
    _assert_refused(
        _line(blob),
        SshKeyRefusal.BAD_CERTIFICATE,
        "bytes after the end of the certificate",
    )


def test_a_changed_byte_of_the_body_or_the_signature_is_refused() raises:
    var verify = "a certificate whose signature does not verify under its CA key"
    # The key id starts at byte 124: the type, the nonce and the key (each a
    # length and 32 bytes) and the serial and the kind before it.
    var blob = _user_blob()
    assert_equal(blob[124], UInt8(ord("o")))
    blob[124] = UInt8(ord("n"))
    _assert_refused(_line(blob), SshKeyRefusal.BAD_SIGNATURE, verify)
    blob = _user_blob()
    blob[len(blob) - 1] ^= 1
    _assert_refused(_line(blob), SshKeyRefusal.BAD_SIGNATURE, verify)
    # Well formed, and signed by a key other than the one it names.
    var cert = _Cert()
    cert.signer = _seed(81)
    _assert_refused(cert.line(), SshKeyRefusal.BAD_SIGNATURE, verify)


def test_a_line_that_is_not_one_ed25519_certificate_is_refused() raises:
    var b64 = _fixture("user_cert.b64")
    var good = String(CERTIFICATE_TYPE, " ", b64)
    _assert_refused(
        String("ssh-ed25519 ", b64),
        SshKeyRefusal.BAD_CERTIFICATE,
        "not an ssh-ed25519 certificate",
    )
    _assert_refused(
        "", SshKeyRefusal.BAD_CERTIFICATE, "a certificate line with no certificate field"
    )
    _assert_refused(
        String(CERTIFICATE_TYPE),
        SshKeyRefusal.BAD_CERTIFICATE,
        "a certificate line with no certificate field",
    )
    _assert_refused(
        String(CERTIFICATE_TYPE, " AA!A"),
        SshKeyRefusal.BAD_CERTIFICATE,
        "a certificate that is not base64",
    )
    _assert_refused(
        good + "\n",
        SshKeyRefusal.BAD_CERTIFICATE,
        "a certificate line holding a line break or NUL",
    )
    var cert = _Cert()
    cert.type_name = "ssh-ed25519"
    _bad(
        cert,
        "a certificate type field that differs from the certificate's own type",
    )


def test_a_line_of_the_longest_length_reads_and_one_byte_more_is_refused() raises:
    var good = String(CERTIFICATE_TYPE, " ", _fixture("user_cert.b64"), " ")
    while good.byte_length() < MAX_CERTIFICATE_LINE:
        good += "c"
    assert_equal(good.byte_length(), MAX_CERTIFICATE_LINE)
    assert_equal(parse_certificate(good).spec().serial, 42)
    _assert_refused(
        good + "c",
        SshKeyRefusal.BAD_CERTIFICATE,
        "a certificate line longer than 16384 bytes",
    )


def test_a_certificate_written_here_reads() raises:
    var cert = parse_certificate(_Cert().line())
    assert_equal(cert.spec().serial, 9)
    assert_equal(String(cert.spec().kind), "user")
    assert_equal(cert.spec().key_id, "a key id")
    assert_equal(len(cert.spec().principals), 1)
    assert_equal(cert.spec().principals[0], "operator")
    assert_equal(len(cert.spec().extensions), 2)
    assert_equal(cert.spec().extensions[0].name, "permit-agent-forwarding")
    assert_true(
        cert.signature_key() == Ed25519PublicKey(_array(_public(_seed(80))))
    )


def test_a_kind_or_a_key_out_of_the_format_is_refused() raises:
    var cert = _Cert()
    cert.kind = 0
    _bad(cert, "a certificate kind other than user (1) or host (2)")
    cert.kind = 3
    _bad(cert, "a certificate kind other than user (1) or host (2)")
    cert = _Cert()
    _ = cert.key.pop()
    _bad(cert, "a certificate key that is not 32 bytes")
    cert = _Cert()
    cert.key.append(0)
    _bad(cert, "a certificate key that is not 32 bytes")


def test_text_that_is_not_utf8_is_refused() raises:
    var cert = _Cert()
    cert.key_id.append(0xFF)
    _bad(cert, "a key id that is not UTF-8")
    cert = _Cert()
    cert.principals = List[UInt8]()
    var principal = _text("op")
    principal.append(0xC0)
    _put_string(cert.principals, principal)
    _bad(cert, "a principal that is not UTF-8")
    cert = _Cert()
    cert.extensions = List[UInt8]()
    var name = _text("permit-")
    name.append(0xFF)
    _put_string(cert.extensions, name)
    _put_string(cert.extensions, List[UInt8]())
    _bad(cert, "an option name that is not UTF-8")


def test_options_out_of_order_or_repeated_are_refused() raises:
    var names = List[String]()
    names.append("permit-pty")
    names.append("permit-agent-forwarding")
    var cert = _Cert()
    cert.extensions = _names(names)
    _bad(cert, "extensions out of order or repeated")
    names = List[String]()
    names.append("permit-pty")
    names.append("permit-pty")
    cert.extensions = _names(names)
    _bad(cert, "extensions out of order or repeated")
    names = List[String]()
    names.append("source-address")
    names.append("force-command")
    cert = _Cert()
    cert.critical_options = _names(names)
    _bad(cert, "critical options out of order or repeated")


def test_a_list_cut_inside_the_certificate_is_refused_as_truncated() raises:
    var truncated = "the certificate ends inside a field"
    var cert = _Cert()
    # A principal whose length says more bytes than its list holds.
    cert.principals = List[UInt8]()
    _put_u32(cert.principals, 9)
    _put_bytes(cert.principals, _text("operator"))
    _assert_refused(cert.line(), SshKeyRefusal.TRUNCATED, truncated)
    # An extension with a name and no data field.
    cert = _Cert()
    cert.extensions = List[UInt8]()
    _put_string(cert.extensions, _text("permit-pty"))
    _assert_refused(cert.line(), SshKeyRefusal.TRUNCATED, truncated)


def test_a_ca_key_or_a_signature_out_of_the_format_is_refused() raises:
    var ca = "a CA key other than a 32-byte ssh-ed25519 key"
    var cert = _Cert()
    cert.ca_key_type = "ssh-rsa"
    _bad(cert, ca)
    cert = _Cert()
    _ = cert.ca_key.pop()
    _bad(cert, ca)
    cert = _Cert()
    cert.ca_key = List[UInt8]()
    _bad(cert, ca)
    cert = _Cert()
    cert.ca_key_trailing.append(0)
    _bad(cert, ca)
    cert = _Cert()
    cert.signature_type = "rsa-sha2-256"
    _bad(cert, "a signature other than ssh-ed25519")
    cert = _Cert()
    cert.signature_cut = 1
    _bad(cert, "an ssh-ed25519 signature that is not 64 bytes")
    cert = _Cert()
    cert.signature_trailing.append(0)
    _bad(cert, "bytes after the end of the signature")


def _spec() -> CertificateSpec:
    var principals = List[String]()
    principals.append("operator")
    var extensions = List[CertOption]()
    extensions.append(CertOption("permit-pty"))
    return CertificateSpec(
        kind=CertificateKind.USER,
        serial=1,
        key_id="a key id",
        principals=principals^,
        valid_after=VALID_AFTER,
        valid_before=VALID_BEFORE,
        critical_options=List[CertOption](),
        extensions=extensions^,
    )


def _sign_refusal(
    spec: CertificateSpec, nonce: List[UInt8]
) raises -> SshKeyError:
    var ca = Ed25519PrivateKey(_array(_seed(80)))
    var key = Ed25519PublicKey(_array(_public(_seed(40))))
    try:
        _ = sign_certificate(ca, key, spec, Span(nonce))
    except e:
        return e^
    raise Error("accepted")


def _assert_spec_refused(
    spec: CertificateSpec, nonce: List[UInt8], message: String
) raises:
    var e = _sign_refusal(spec, nonce)
    assert_equal(String(e.refusal), String(SshKeyRefusal.BAD_SPEC))
    assert_equal(String(e), message)


def test_a_spec_openssh_would_refuse_or_no_clock_could_use_is_refused() raises:
    var nonce = _filled(32, 1)
    var spec = _spec()
    spec.principals = List[String]()
    _assert_spec_refused(spec, nonce, "a certificate spec with no principal")
    var validity = "a certificate spec whose valid_before is not after its valid_after"
    spec = _spec()
    spec.valid_before = spec.valid_after
    _assert_spec_refused(spec, nonce, validity)
    spec.valid_before = spec.valid_after - 1
    _assert_spec_refused(spec, nonce, validity)
    spec = _spec()
    spec.extensions.append(CertOption("permit-agent-forwarding"))
    _assert_spec_refused(
        spec,
        nonce,
        "a certificate spec whose extensions are out of order or repeated",
    )
    spec = _spec()
    spec.extensions.append(CertOption("permit-pty"))
    _assert_spec_refused(
        spec,
        nonce,
        "a certificate spec whose extensions are out of order or repeated",
    )
    spec = _spec()
    spec.critical_options.append(CertOption("source-address"))
    spec.critical_options.append(CertOption("force-command"))
    _assert_spec_refused(
        spec,
        nonce,
        "a certificate spec whose critical options are out of order or repeated",
    )


def test_a_kind_that_is_neither_user_nor_host_is_refused() raises:
    var spec = _spec()
    spec.kind = CertificateKind(3)
    assert_equal(String(spec.kind), "kind 3")
    assert_equal(spec.kind.value(), 3)
    _assert_spec_refused(
        spec,
        _filled(32, 1),
        "a certificate spec whose kind is neither user nor host",
    )
    spec.kind = CertificateKind.HOST
    var ca = Ed25519PrivateKey(_array(_seed(80)))
    var key = Ed25519PublicKey(_array(_public(_seed(40))))
    var nonce = _filled(32, 1)
    var read = parse_certificate(sign_certificate(ca, key, spec, Span(nonce)).line())
    assert_equal(String(read.spec().kind), "host")
    assert_true(read.spec().kind == CertificateKind.HOST)
    assert_true(read.spec().kind != CertificateKind.USER)


def _long(n: Int) -> String:
    var out = String()
    for _ in range(n):
        out += "k"
    return out^


def test_a_spec_whose_certificate_parse_would_refuse_as_too_long_is_refused() raises:
    var too_long = (
        "a certificate spec whose certificate line would be longer than 16384"
        " bytes"
    )
    var nonce = _filled(32, 1)
    # Its text alone is longer than a line may be: refused before writing.
    var spec = _spec()
    spec.key_id = _long(MAX_CERTIFICATE_LINE + 1)
    _assert_spec_refused(spec, nonce, too_long)
    # Its text fits, and its base64 line would not.
    spec = _spec()
    spec.key_id = _long(12500)
    _assert_spec_refused(spec, nonce, too_long)
    spec = _spec()
    spec.critical_options.append(CertOption("force-command", _filled(9000, 0x41)))
    spec.extensions[0] = CertOption("permit-pty", _filled(4000, 0x41))
    _assert_spec_refused(spec, nonce, too_long)
    spec = _spec()
    spec.principals.append(_long(12500))
    _assert_spec_refused(spec, nonce, too_long)
    # A long spec within the line signs, and reads back.
    spec = _spec()
    spec.key_id = _long(11000)
    var ca = Ed25519PrivateKey(_array(_seed(80)))
    var key = Ed25519PublicKey(_array(_public(_seed(40))))
    var line = sign_certificate(ca, key, spec, Span(nonce)).line()
    assert_true(line.byte_length() <= MAX_CERTIFICATE_LINE)
    assert_true(parse_certificate(line).spec() == spec)


def test_a_nonce_that_is_not_32_bytes_is_refused() raises:
    var lengths = List[Int]()
    lengths.append(0)
    lengths.append(31)
    lengths.append(33)
    for n in lengths:
        _assert_spec_refused(
            _spec(), _filled(n, 1), "a certificate nonce that is not 32 bytes"
        )


def test_the_shortest_validity_and_one_principal_sign() raises:
    var spec = _spec()
    spec.valid_before = spec.valid_after + 1
    var ca = Ed25519PrivateKey(_array(_seed(80)))
    var key = Ed25519PublicKey(_array(_public(_seed(40))))
    var nonce = _filled(32, 1)
    var cert = sign_certificate(ca, key, spec, Span(nonce))
    var read = parse_certificate(cert.line())
    assert_equal(read.spec().valid_before, VALID_AFTER + 1)
    assert_true(read.spec() == spec)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
