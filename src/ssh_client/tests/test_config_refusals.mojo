# =============================================================================
# ssh_client/tests/test_config_refusals.mojo — what the client refuses before
# it reads a byte of a server: the software name, the pins, the login (its
# user, its certificate's kind, a certificate of another key), and the
# `crypto` calls refused with a short seed or buffer. Then what it writes
# first: `SSH-2.0-<software>` CR LF and a KEXINIT that offers exactly the
# one key exchange, host key type, cipher and compression, and `draw`'s
# fresh random bytes. Every refusal is held by its exact message.
# =============================================================================

from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from crypto import AesGcm256
from ssh_keys import (
    CERTIFICATE_TYPE,
    CertOption,
    Certificate,
    CertificateKind,
    CertificateSpec,
    Ed25519PrivateKey,
    parse_certificate,
    sign_certificate,
)

from ssh_client import (
    CIPHER,
    HOST_KEY_TYPE,
    KEY_EXCHANGE,
    MAX_USER,
    ClientRandom,
    ShellLogin,
    SshClient,
    SshClientError,
    SshClientRefusal,
)
from ssh_client.login import _public_key_of, _sign_with
from ssh_client.packet import _seal
from ssh_client.wire import _put_mpint

comptime _DIR = "src/ssh_client/tests/fixtures/"
comptime PIN = "SHA256:Zi9FqXH/V7dUEwWNTUIDR6/lpXyMZAs4WfnwOPff9pY"


def _fixture(name: String) raises -> String:
    return String(Path(String(_DIR, name)).read_text().strip())


def _seed(byte: UInt8) -> Array[UInt8, 32]:
    return Array[UInt8, 32](fill=byte)


def _certificate_line() raises -> String:
    return String(CERTIFICATE_TYPE, " ", _fixture("user_cert.b64"))


def _login() raises -> ShellLogin:
    return ShellLogin("operator", _seed(0x5A), parse_certificate(_certificate_line()))


def _random() -> ClientRandom:
    return ClientRandom(Array[UInt8, 16](fill=UInt8(9)), _seed(0x77))


def _pins() -> List[String]:
    var pins = List[String]()
    pins.append(PIN)
    return pins^


def _client_refusal(software: String, var pins: List[String]) raises -> SshClientError:
    var login = _login()
    try:
        _ = SshClient(software, pins^, login^, 80, 24, _random())
    except e:
        return e^
    raise Error("accepted")


def _assert_bad_config(e: SshClientError, message: String) raises:
    assert_true(e.refusal == SshClientRefusal.BAD_CONFIG)
    assert_equal(String(e.refusal), "BAD_CONFIG")
    assert_equal(String(e), message)


def test_a_software_name_that_is_empty_or_too_long_is_refused() raises:
    comptime message = "a software name that is empty or longer than 245 bytes"
    _assert_bad_config(_client_refusal("", _pins()), message)
    _assert_bad_config(_client_refusal(String("a") * 246, _pins()), message)


def test_a_software_name_of_245_bytes_is_taken() raises:
    var client = SshClient(String("a") * 245, _pins(), _login(), 80, 24, _random())
    var sent = client.outgoing()
    # `SSH-2.0-`, 245 bytes, CR LF: the longest line RFC 4253 allows.
    assert_equal(sent[253], 0x0D)
    assert_equal(sent[254], 0x0A)


def test_a_software_name_with_a_space_or_a_control_byte_is_refused() raises:
    comptime message = "a software name with a byte that is not visible US-ASCII"
    _assert_bad_config(_client_refusal("komira client", _pins()), message)
    _assert_bad_config(_client_refusal("komira\r\n", _pins()), message)
    _assert_bad_config(_client_refusal("komira\x7f", _pins()), message)


def test_no_pin_is_refused() raises:
    _assert_bad_config(
        _client_refusal("komira", List[String]()), "no pinned host key"
    )


def test_a_pin_that_is_not_a_sha256_fingerprint_is_refused() raises:
    comptime message = "a pin that is not a SHA256: fingerprint"
    var short = List[String]()
    short.append("SHA256:Zi9FqXH/V7dUEwWNTUIDR6/lpXyMZAs4WfnwOPff9p")
    _assert_bad_config(_client_refusal("komira", short^), message)
    var md5 = List[String]()
    md5.append("MD5:Zi9FqXH/V7dUEwWNTUIDR6/lpXyMZAs4WfnwOPff9pY0000")
    _assert_bad_config(_client_refusal("komira", md5^), message)
    # One good pin does not make a bad one beside it acceptable.
    var mixed = _pins()
    mixed.append("sha256:Zi9FqXH/V7dUEwWNTUIDR6/lpXyMZAs4WfnwOPff9pY")
    _assert_bad_config(_client_refusal("komira", mixed^), message)


def _login_refusal(user: String, seed: Array[UInt8, 32], line: String) raises -> SshClientError:
    var certificate = parse_certificate(line)
    try:
        _ = ShellLogin(user, seed, certificate)
    except e:
        return e^
    raise Error("accepted")


def test_a_login_user_that_is_empty_too_long_or_holds_a_nul_is_refused() raises:
    comptime long = "a login user that is empty or longer than 255 bytes"
    _assert_bad_config(_login_refusal("", _seed(0x5A), _certificate_line()), long)
    _assert_bad_config(
        _login_refusal(String("u") * (MAX_USER + 1), _seed(0x5A), _certificate_line()),
        long,
    )
    _assert_bad_config(
        _login_refusal("oper\x00ator", _seed(0x5A), _certificate_line()),
        "a login user that holds a NUL byte",
    )
    var longest = ShellLogin(
        String("u") * MAX_USER, _seed(0x5A), parse_certificate(_certificate_line())
    )
    assert_equal(longest.user().byte_length(), MAX_USER)


def test_a_certificate_of_another_key_is_refused() raises:
    _assert_bad_config(
        _login_refusal("operator", _seed(0x11), _certificate_line()),
        "a certificate that is not for the key of the seed",
    )


def test_a_host_certificate_is_refused() raises:
    var ca = Ed25519PrivateKey(_seed(0x21))
    var key = Ed25519PrivateKey(_seed(0x5A)).public_key()
    var principals = List[String]()
    principals.append("operator")
    var spec = CertificateSpec(
        CertificateKind.HOST,
        1,
        "host-1",
        principals^,
        0,
        0xFFFFFFFFFFFFFFFF,
        List[CertOption](),
        List[CertOption](),
    )
    var nonce = List[UInt8](length=32, fill=UInt8(3))
    var certificate = sign_certificate(ca, key, spec, Span(nonce))
    _assert_bad_config(
        _host_login_refusal(certificate),
        "a certificate that is not a user certificate",
    )


def _host_login_refusal(certificate: Certificate) raises -> SshClientError:
    try:
        _ = ShellLogin("operator", _seed(0x5A), certificate)
    except e:
        return e^
    raise Error("accepted")


def _key_refusal(seed: List[UInt8]) raises -> SshClientError:
    try:
        _ = _public_key_of(Span(seed))
    except e:
        return e^
    raise Error("accepted")


def _sign_refusal(seed: List[UInt8]) raises -> SshClientError:
    var message = List[UInt8](length=4, fill=UInt8(1))
    try:
        _ = _sign_with(Span(seed), Span(message))
    except e:
        return e^
    raise Error("accepted")


def test_crypto_refusing_a_short_seed_is_a_named_refusal() raises:
    var short = List[UInt8](length=31, fill=UInt8(0x5A))
    _assert_bad_config(
        _key_refusal(short), "the public key of the seed could not be made"
    )
    _assert_bad_config(_sign_refusal(short), "the Ed25519 signer failed")


def _seal_refusal(mut buffer: List[UInt8]) raises -> SshClientError:
    var cipher = AesGcm256(Array[UInt8, 32](fill=UInt8(1)))
    var aad = List[UInt8](length=4, fill=UInt8(0))
    try:
        _seal(cipher, Array[UInt8, 12](fill=UInt8(0)), Span(aad), Span[UInt8](buffer))
    except e:
        return e^
    raise Error("accepted")


def test_crypto_refusing_a_buffer_shorter_than_the_tag_is_a_named_refusal() raises:
    var buffer = List[UInt8](length=15, fill=UInt8(0))
    var e = _seal_refusal(buffer)
    assert_equal(String(e.refusal), "BAD_TAG")
    assert_equal(String(e), "the AES-256-GCM sealer failed")


def _u32(bytes: List[UInt8], at: Int) -> Int:
    return (
        (Int(bytes[at]) << 24)
        | (Int(bytes[at + 1]) << 16)
        | (Int(bytes[at + 2]) << 8)
        | Int(bytes[at + 3])
    )


def _name_lists(sent: List[UInt8], start: Int) -> List[String]:
    """The ten name-lists of the KEXINIT packet at `start`."""
    var lists = List[String]()
    var at = start + 4 + 1 + 1 + 16
    for _ in range(10):
        var n = _u32(sent, at)
        lists.append(String(unsafe_from_utf8=Span(sent)[at + 4 : at + 4 + n]))
        at += 4 + n
    return lists^


def test_the_client_writes_its_identification_and_kexinit_at_once() raises:
    var client = SshClient("komira", _pins(), _login(), 80, 24, _random())
    var sent = client.outgoing()
    var identification = "SSH-2.0-komira\r\n"
    assert_equal(String(unsafe_from_utf8=Span(sent)[0:16]), identification)
    var start = 16
    var length = _u32(sent, start)
    # One clear packet, a whole number of 8-byte blocks, and nothing after.
    assert_equal(len(sent), start + 4 + length)
    assert_equal((4 + length) % 8, 0)
    assert_equal(sent[start + 5], 20)
    for i in range(16):
        assert_equal(sent[start + 6 + i], 9)
    var lists = _name_lists(sent, start)
    assert_equal(lists[0], KEY_EXCHANGE)
    assert_equal(lists[1], HOST_KEY_TYPE)
    assert_equal(lists[2], CIPHER)
    assert_equal(lists[3], CIPHER)
    assert_equal(lists[4], "")
    assert_equal(lists[5], "")
    assert_equal(lists[6], "none")
    assert_equal(lists[7], "none")
    assert_equal(lists[8], "")
    assert_equal(lists[9], "")
    # Then nothing until the server speaks.
    assert_equal(len(client.outgoing()), 0)
    assert_false(client.is_open())
    assert_false(client.shell_ended())


def test_the_names_are_the_ones_the_design_allows() raises:
    assert_equal(KEY_EXCHANGE, "curve25519-sha256")
    assert_equal(HOST_KEY_TYPE, "ssh-ed25519")
    assert_equal(CIPHER, "aes256-gcm" + "@openssh.com")


def _mpint(magnitude: List[UInt8]) -> List[UInt8]:
    var out = List[UInt8]()
    _put_mpint(out, Span(magnitude))
    return out^


def _assert_bytes(got: List[UInt8], want: List[UInt8]) raises:
    assert_equal(len(got), len(want))
    for i in range(len(want)):
        assert_equal(got[i], want[i])


def test_the_shared_secret_is_written_as_rfc_4251_writes_an_mpint() raises:
    # RFC 4251 section 5's examples: 0; 0x9a378f9b2e332a7; 0x80. A leading
    # zero byte of the 32-byte secret is dropped.
    _assert_bytes(_mpint([0, 0, 0]), [0, 0, 0, 0])
    _assert_bytes(
        _mpint([0, 0x09, 0xA3, 0x78, 0xF9, 0xB2, 0xE3, 0x32, 0xA7]),
        [0, 0, 0, 8, 0x09, 0xA3, 0x78, 0xF9, 0xB2, 0xE3, 0x32, 0xA7],
    )
    _assert_bytes(_mpint([0, 0x80]), [0, 0, 0, 2, 0, 0x80])


def test_draw_gives_fresh_bytes_each_time() raises:
    var a = ClientRandom.draw()
    var b = ClientRandom.draw()
    var same = True
    for i in range(16):
        if a.cookie()[i] != b.cookie()[i]:
            same = False
    assert_false(same)
    var pins = _pins()
    var client = SshClient("komira", pins^, _login(), 80, 24, a^)
    assert_equal(len(client.outgoing()) > 16, True)


def test_input_before_the_shell_is_open_is_not_taken() raises:
    var client = SshClient("komira", _pins(), _login(), 80, 24, _random())
    var data = List[UInt8](length=3, fill=UInt8(0x61))
    _ = client.outgoing()
    assert_equal(client.send(Span(data)), 0)
    client.resize(120, 40)
    assert_equal(len(client.output()), 0)
    # Neither input nor a size change is written before the pty exists.
    assert_equal(len(client.outgoing()), 0)


def test_close_before_the_key_exchange_sends_a_clear_disconnect() raises:
    var client = SshClient("komira", _pins(), _login(), 80, 24, _random())
    _ = client.outgoing()
    client.close()
    var sent = client.outgoing()
    # Length 20, padding length 6, then the 13-byte payload (1, reason 11,
    # two empty strings) and six zero bytes of padding.
    var expected = List[UInt8]()
    for b in [0, 0, 0, 20, 6, 1, 0, 0, 0, 11, 0, 0, 0, 0, 0, 0, 0, 0]:
        expected.append(UInt8(b))
    for _ in range(6):
        expected.append(0)
    assert_equal(len(sent), len(expected))
    for i in range(len(expected)):
        assert_equal(sent[i], expected[i])
    client.close()
    assert_equal(len(client.outgoing()), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
