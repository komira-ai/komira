# =============================================================================
# ssh_keys/tests/test_private_keys.mojo — the `openssh-key-v1` private key
# file `ssh-keygen -t ed25519` writes, read part by part.
# =============================================================================
#
# Holds that the CA key file `ssh-keygen` wrote reads to the key of its public
# line; that a key made from a seed has the public key aws-lc derives (through
# `crypto`); and that every file that is not one unencrypted Ed25519 key whose
# parts agree is refused with its exact message, which never holds a byte of
# the file: an encrypted file, a file of no key or two, check numbers that
# differ, another key type, a secret of the wrong length, public halves that
# differ, a seed that does not make the stated public key, wrong padding,
# bytes after the end, a wrong magic, text outside the armor, a body that is
# not base64, and the file cut at every length. The secret the reader copies
# out of the file holds only zeros once the key is made or refused.
# =============================================================================

from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_true

from crypto import ed25519_pubkey_from_seed
from encoding import base64_decode, base64_encode
from ssh_keys import (
    Ed25519PrivateKey,
    Ed25519PublicKey,
    SshKeyError,
    SshKeyRefusal,
    parse_private_key,
    parse_public_key,
)
from ssh_keys.private_key import _crypto_public, _crypto_sign, _private_section

comptime _DIR = "src/ssh_keys/tests/fixtures/"
comptime BEGIN = "-----BEGIN OPENSSH PRIVATE KEY-----"
comptime END = "-----END OPENSSH PRIVATE KEY-----"
comptime MAGIC_LEN = 15  # "openssh-key-v1" and its NUL


def _fixture(name: String) raises -> String:
    return String(Path(String(_DIR, name)).read_text().strip())


def _put_u32(mut out: List[UInt8], n: Int):
    out.append(UInt8((n >> 24) & 0xFF))
    out.append(UInt8((n >> 16) & 0xFF))
    out.append(UInt8((n >> 8) & 0xFF))
    out.append(UInt8(n & 0xFF))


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


def _seed(start: Int) -> Array[UInt8, 32]:
    var seed = Array[UInt8, 32](fill=UInt8(0))
    for i in range(32):
        seed[i] = UInt8((start + i) & 0xFF)
    return seed^


def _list(seed: Array[UInt8, 32]) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(32):
        out.append(seed[i])
    return out^


def _public(seed: Array[UInt8, 32]) raises -> List[UInt8]:
    return _list(ed25519_pubkey_from_seed(Span(_list(seed))))


struct _Parts(Copyable, Movable):
    """The parts of an `openssh-key-v1` file, each of which a test may
    change before `bytes()` writes the file."""

    var magic: List[UInt8]
    var cipher: String
    var kdf: String
    var kdf_options: List[UInt8]
    var count: Int
    var outer_type: String
    var outer_public: List[UInt8]
    var check_one: Int
    var check_two: Int
    var key_type: String
    var inner_public: List[UInt8]
    var secret: List[UInt8]
    var comment: String
    var padding: List[UInt8]
    var auto_padding: Bool
    var outer_trailing: List[UInt8]
    var outer_cut: Int
    var private_cut: Int
    var trailing: List[UInt8]

    def __init__(out self, seed: Array[UInt8, 32]) raises:
        var public = _public(seed)
        self.magic = _text("openssh-key-v1")
        self.magic.append(0)
        self.cipher = "none"
        self.kdf = "none"
        self.kdf_options = List[UInt8]()
        self.count = 1
        self.outer_type = "ssh-ed25519"
        self.outer_public = public.copy()
        self.check_one = 0x01020304
        self.check_two = 0x01020304
        self.key_type = "ssh-ed25519"
        self.inner_public = public.copy()
        self.secret = _list(seed)
        _put_bytes(self.secret, public)
        self.comment = "a test key"
        self.padding = List[UInt8]()
        self.auto_padding = True
        self.outer_trailing = List[UInt8]()
        self.outer_cut = 0
        self.private_cut = 0
        self.trailing = List[UInt8]()

    def section(self) -> List[UInt8]:
        """The private section, as the file holds it."""
        var private = List[UInt8]()
        _put_u32(private, self.check_one)
        _put_u32(private, self.check_two)
        _put_string(private, _text(self.key_type))
        _put_string(private, self.inner_public)
        _put_string(private, self.secret)
        _put_string(private, _text(self.comment))
        if self.auto_padding:
            var pad = 1
            while len(private) % 8 != 0:
                private.append(UInt8(pad))
                pad += 1
        else:
            _put_bytes(private, self.padding)
        for _ in range(self.private_cut):
            _ = private.pop()
        return private^

    def blob(self) -> List[UInt8]:
        """The public key blob, as the file holds it."""
        var blob = List[UInt8]()
        _put_string(blob, _text(self.outer_type))
        _put_string(blob, self.outer_public)
        _put_bytes(blob, self.outer_trailing)
        for _ in range(self.outer_cut):
            _ = blob.pop()
        return blob^

    def bytes(self) -> List[UInt8]:
        var private = self.section()
        var blob = self.blob()
        var file = self.magic.copy()
        _put_string(file, _text(self.cipher))
        _put_string(file, _text(self.kdf))
        _put_string(file, self.kdf_options)
        _put_u32(file, self.count)
        _put_string(file, blob)
        _put_string(file, private)
        _put_bytes(file, self.trailing)
        return file^

    def armored(self) raises -> String:
        return _armor(self.bytes())


def _armor(file: List[UInt8]) raises -> String:
    """The file in the armor `ssh-keygen` writes: lines of 70 characters."""
    var encoded = base64_encode(Span(file))
    var body = encoded.as_bytes()
    var text = List[UInt8]()
    for i in range(len(body)):
        text.append(body[i])
        if i % 70 == 69 or i == len(body) - 1:
            text.append(0x0A)
    return String(BEGIN, "\n", String(from_utf8=Span(text)), END, "\n")


def _refusal(text: String) raises -> SshKeyError:
    try:
        _ = parse_private_key(text)
    except e:
        return e^
    raise Error("accepted")


def _assert_refused(
    text: String, refusal: SshKeyRefusal, message: String
) raises:
    var e = _refusal(text)
    assert_true(e.refusal == refusal)
    assert_equal(String(e.refusal), String(refusal))
    assert_equal(String(e), message)


def _bad(parts: _Parts, message: String) raises:
    _assert_refused(parts.armored(), SshKeyRefusal.BAD_PRIVATE_KEY, message)


def test_the_ca_key_ssh_keygen_wrote_reads_to_the_key_of_its_public_line() raises:
    var ca = parse_private_key(_fixture("ca_ed25519"))
    var public = parse_public_key(_fixture("ca_ed25519.pub"))
    assert_true(ca.public_key() == public)
    assert_equal(
        ca.public_key().fingerprint(),
        "SHA256:gIUYduY7pIGAWzxHD1u+WESHnGCP80xHeTo7QH2/W6Y",
    )


def test_a_file_built_from_a_seed_reads_to_the_key_aws_lc_derives() raises:
    var seed = _seed(1)
    var parts = _Parts(seed)
    var read = parse_private_key(parts.armored())
    var want = Ed25519PublicKey(ed25519_pubkey_from_seed(Span(_list(seed))))
    assert_true(read.public_key() == want)
    var made = Ed25519PrivateKey(seed)
    assert_true(made.public_key() == want)
    # Blank lines, spaces and tabs around the armor are not text outside
    # it, and its lines may end in CR LF.
    assert_true(
        parse_private_key(String("\n  ", parts.armored(), "\n\n")).public_key()
        == want
    )
    var crlf = parts.armored().replace("\n", "\r\n")
    assert_true(
        parse_private_key(String("\t\r\n", crlf, " \t")).public_key() == want
    )


def test_an_encrypted_file_is_refused() raises:
    var parts = _Parts(_seed(2))
    parts.cipher = "aes256-ctr"
    _bad(parts, "an encrypted private key file")
    parts = _Parts(_seed(2))
    parts.kdf = "bcrypt"
    _bad(parts, "an encrypted private key file")
    parts = _Parts(_seed(2))
    parts.kdf_options.append(0)
    _bad(parts, "an encrypted private key file")


def test_a_file_of_no_key_or_two_is_refused() raises:
    var parts = _Parts(_seed(3))
    parts.count = 0
    _bad(parts, "a private key file that does not hold exactly one key")
    parts.count = 2
    _bad(parts, "a private key file that does not hold exactly one key")
    var one = _Parts(_seed(3)).armored()
    _assert_refused(
        String(one, one),
        SshKeyRefusal.BAD_PRIVATE_KEY,
        "a private key file with text outside its BEGIN and END lines",
    )


def test_parts_that_do_not_agree_are_refused() raises:
    var parts = _Parts(_seed(4))
    parts.check_two = 0x01020305
    _bad(parts, "a private key file whose check numbers differ")
    parts = _Parts(_seed(4))
    parts.key_type = "ssh-rsa"
    _bad(parts, "a private key of a type other than ssh-ed25519")
    parts = _Parts(_seed(4))
    parts.outer_type = "ssh-rsa"
    _bad(parts, "a private key of a type other than ssh-ed25519")
    parts = _Parts(_seed(4))
    _ = parts.secret.pop()
    _bad(parts, "a private key whose secret is not 64 bytes")
    parts = _Parts(_seed(4))
    parts.inner_public[0] ^= 1
    _bad(parts, "a private key whose public halves differ")
    parts = _Parts(_seed(4))
    parts.outer_public[31] ^= 1
    _bad(parts, "a private key whose public halves differ")
    parts = _Parts(_seed(4))
    parts.secret[63] ^= 1
    _bad(parts, "a private key whose public halves differ")
    parts = _Parts(_seed(4))
    _ = parts.outer_public.pop()
    _bad(parts, "a private key whose public halves differ")
    parts = _Parts(_seed(4))
    parts.outer_trailing.append(0)
    _bad(parts, "a private key whose public halves differ")
    parts = _Parts(_seed(4))
    _ = parts.inner_public.pop()
    _bad(parts, "a private key whose public halves differ")
    # Every public half says the key of seed 5, and the seed is seed 4's.
    parts = _Parts(_seed(4))
    var other = _Parts(_seed(5))
    parts.outer_public = other.outer_public.copy()
    parts.inner_public = other.inner_public.copy()
    for i in range(32):
        parts.secret[32 + i] = other.inner_public[i]
    _bad(parts, "a private key whose seed does not make its public key")


def test_padding_that_is_not_1_2_3_and_so_on_is_refused() raises:
    var parts = _Parts(_seed(6))
    var auto = parts.bytes()
    parts.auto_padding = False
    # The comment `a test key` leaves the private section 3 bytes short of
    # a multiple of 8, so the padding `ssh-keygen` writes is 1, 2, 3.
    parts.padding.append(1)
    parts.padding.append(2)
    parts.padding.append(3)
    assert_equal(len(parts.bytes()), len(auto))
    var want = Ed25519PublicKey(ed25519_pubkey_from_seed(Span(_list(_seed(6)))))
    assert_true(parse_private_key(parts.armored()).public_key() == want)
    parts.padding[2] = 4
    _bad(parts, "a private key file whose padding is not 1, 2, 3 and so on")
    parts.padding = List[UInt8]()
    for i in range(8):
        parts.padding.append(UInt8(i + 1))
    _bad(parts, "a private key file whose padding is not 1, 2, 3 and so on")


def test_bytes_after_the_end_and_a_wrong_magic_are_refused() raises:
    var parts = _Parts(_seed(7))
    parts.trailing.append(0)
    _bad(parts, "bytes after the end of the private key file")
    parts = _Parts(_seed(7))
    parts.magic[0] = UInt8(ord("O"))
    _bad(parts, "not an openssh-key-v1 private key file")
    # The magic's NUL is part of it.
    parts = _Parts(_seed(7))
    parts.magic[14] = UInt8(ord("x"))
    _bad(parts, "not an openssh-key-v1 private key file")


def test_text_outside_the_armor_and_a_body_not_base64_are_refused() raises:
    var armored = _Parts(_seed(8)).armored()
    var outside = "a private key file with text outside its BEGIN and END lines"
    _assert_refused(
        "x\n" + armored, SshKeyRefusal.BAD_PRIVATE_KEY, outside
    )
    _assert_refused(
        armored + "x\n", SshKeyRefusal.BAD_PRIVATE_KEY, outside
    )
    _assert_refused(
        String(BEGIN, "\nAAAA\n"), SshKeyRefusal.BAD_PRIVATE_KEY, outside
    )
    _assert_refused("", SshKeyRefusal.BAD_PRIVATE_KEY, outside)
    _assert_refused(
        String(BEGIN, "\nAA!A\n", END, "\n"),
        SshKeyRefusal.BAD_PRIVATE_KEY,
        "a private key file whose body is not base64",
    )


def test_the_private_section_or_the_key_blob_cut_inside_is_refused() raises:
    # Each string's length holds, and the bytes inside it end early: the
    # private section, then the public key blob, cut at every length.
    var whole = _Parts(_seed(10))
    var want = parse_private_key(whole.armored()).public_key()
    # Before the private section: the magic (15), `none` twice (8 each), the
    # empty options (4), the count (4), the key blob (4 + 51), its length (4).
    var private_len = len(whole.bytes()) - 98
    assert_equal(private_len, 144)
    for cut in range(1, private_len + 1):
        var parts = _Parts(_seed(10))
        parts.private_cut = cut
        if cut <= 3:
            # Only padding is gone: 1, 2, then 1, then none is still padding
            # `ssh-keygen` could write.
            assert_true(parse_private_key(parts.armored()).public_key() == want)
        else:
            _assert_refused(
                parts.armored(),
                SshKeyRefusal.TRUNCATED,
                "the private key file ends inside a field",
            )
    for cut in range(1, 52):
        var parts = _Parts(_seed(10))
        parts.outer_cut = cut
        _assert_refused(
            parts.armored(),
            SshKeyRefusal.TRUNCATED,
            "the private key file ends inside a field",
        )


def test_the_file_cut_at_every_length_is_refused() raises:
    var text = _fixture("ca_ed25519")
    var lines = text.split("\n")
    var body = String()
    for i in range(1, len(lines) - 1):
        body += String(lines[i])
    var file = base64_decode(body)
    for n in range(0, len(file)):
        var cut = List[UInt8]()
        for i in range(n):
            cut.append(file[i])
        if n < MAGIC_LEN:
            _assert_refused(
                _armor(cut),
                SshKeyRefusal.BAD_PRIVATE_KEY,
                "not an openssh-key-v1 private key file",
            )
        else:
            _assert_refused(
                _armor(cut),
                SshKeyRefusal.TRUNCATED,
                "the private key file ends inside a field",
            )


def _public_refusal(seed: List[UInt8]) raises -> SshKeyError:
    try:
        _ = _crypto_public(Span(seed))
    except e:
        return e^
    raise Error("accepted")


def _sign_refusal(seed: List[UInt8]) raises -> SshKeyError:
    var message = _text("a message")
    try:
        _ = _crypto_sign(Span(seed), Span(message))
    except e:
        return e^
    raise Error("accepted")


def test_a_seed_crypto_refuses_is_a_crypto_refusal() raises:
    # `crypto` refuses a seed shorter than 32 bytes; a 32-byte seed in an
    # `Ed25519PrivateKey` never reaches it short.
    var short = _list(_seed(9))
    _ = short.pop()
    var e = _public_refusal(short)
    assert_true(e.refusal == SshKeyRefusal.CRYPTO)
    assert_equal(String(e.refusal), "CRYPTO")
    assert_equal(String(e), "the Ed25519 public key of a seed could not be made")
    e = _sign_refusal(short)
    assert_true(e.refusal == SshKeyRefusal.CRYPTO)
    assert_equal(String(e), "the Ed25519 signer failed")
    # The same calls with the whole seed answer.
    var whole = _list(_seed(9))
    var public = _crypto_public(Span(whole))
    assert_true(Ed25519PublicKey(public) == Ed25519PrivateKey(_seed(9)).public_key())
    var message = _text("a message")
    assert_equal(len(_crypto_sign(Span(whole), Span(message))), 64)



def _assert_only_zeros(secret: List[UInt8]) raises:
    assert_equal(len(secret), 64)
    for i in range(64):
        assert_equal(Int(secret[i]), 0)


def _refused_section(
    parts: _Parts, mut secret: List[UInt8], message: String
) raises:
    try:
        _ = _private_section(parts.section(), parts.blob(), secret)
    except e:
        assert_true(e.refusal == SshKeyRefusal.BAD_PRIVATE_KEY)
        assert_equal(String(e), message)
        return
    raise Error("accepted")


def test_the_secret_read_from_the_file_is_zeroed_when_read_or_refused() raises:
    # The 64-byte secret the section's reader copies out holds only zeros
    # after the key is made, and after each refusal that comes once the
    # secret is read: wrong padding, public halves that differ.
    var parts = _Parts(_seed(30))
    var secret = List[UInt8]()
    var key = _private_section(parts.section(), parts.blob(), secret)
    assert_true(key.public_key().bytes()[0] == _public(_seed(30))[0])
    _assert_only_zeros(secret)

    var padded = _Parts(_seed(30))
    padded.auto_padding = False
    padded.padding.append(1)
    padded.padding.append(2)
    padded.padding.append(4)
    var after_padding = List[UInt8]()
    _refused_section(
        padded,
        after_padding,
        "a private key file whose padding is not 1, 2, 3 and so on",
    )
    _assert_only_zeros(after_padding)

    var halves = _Parts(_seed(30))
    halves.outer_public = _public(_seed(31))
    var after_halves = List[UInt8]()
    _refused_section(halves, after_halves, "a private key whose public halves differ")
    _assert_only_zeros(after_halves)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
