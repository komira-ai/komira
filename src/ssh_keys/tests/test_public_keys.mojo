# =============================================================================
# ssh_keys/tests/test_public_keys.mojo — public key lines and `SHA256:`
# fingerprints.
# =============================================================================
#
# Holds that the public key lines `ssh-keygen` wrote read, each with the
# fingerprint `ssh-keygen -l` printed for it (tests/fixtures/README.md); that
# a comment or none is the same key; that a key writes back as the line
# `ssh-keygen` wrote, without its comment; and that every line that is not one
# well formed `ssh-ed25519` key is refused with its exact message, which never
# holds a byte of the line. A line of exactly `MAX_PUBLIC_KEY_LINE` bytes
# reads and one byte more is refused.
# =============================================================================

from std.pathlib import Path
from std.testing import TestSuite, assert_equal, assert_true

from encoding import base64_decode, base64_encode
from ssh_keys import (
    MAX_PUBLIC_KEY_LINE,
    Ed25519PublicKey,
    SshKeyError,
    SshKeyRefusal,
    fingerprint,
    parse_public_key,
)

comptime _DIR = "src/ssh_keys/tests/fixtures/"

comptime CA_FINGERPRINT = "SHA256:gIUYduY7pIGAWzxHD1u+WESHnGCP80xHeTo7QH2/W6Y"
comptime HOST_FINGERPRINT = "SHA256:hx/5yBFfjz9vwZGpmeADLN+SOy9xj+/aHgZUOeCpYnA"
comptime USER_FINGERPRINT = "SHA256:aPYHzj7M6KnV3vjFkExun3T2LSntZAtccmx2Rq86xJI"

# A P-256 key `ssh-keygen -t ecdsa` wrote: a key type the package does not read.
comptime ECDSA_LINE = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBIxDRVUpYIQcnn9ftOiOAHXISGi88wD22sk/cIm8Vxm1B77X3Dv0MRx/iCtlGnf7YUjuUz4lFJ4MebtEwLeS4QA= ssh-keys-fixture-ecdsa"


def _fixture(name: String) raises -> String:
    return String(Path(String(_DIR, name)).read_text().strip())


def _put_u32(mut out: List[UInt8], n: Int):
    out.append(UInt8((n >> 24) & 0xFF))
    out.append(UInt8((n >> 16) & 0xFF))
    out.append(UInt8((n >> 8) & 0xFF))
    out.append(UInt8(n & 0xFF))


def _put_string(mut out: List[UInt8], bytes: List[UInt8]):
    _put_u32(out, len(bytes))
    for b in bytes:
        out.append(b)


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


def _blob(kind: String, key: List[UInt8]) -> List[UInt8]:
    var out = List[UInt8]()
    _put_string(out, _text(kind))
    _put_string(out, key)
    return out^


def _line(field: String, blob: List[UInt8]) -> String:
    return String(field, " ", base64_encode(Span(blob)))


def _refusal(line: String) raises -> SshKeyError:
    try:
        _ = parse_public_key(line)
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


def test_the_keys_ssh_keygen_made_read_with_its_fingerprints() raises:
    assert_equal(
        parse_public_key(_fixture("ca_ed25519.pub")).fingerprint(),
        CA_FINGERPRINT,
    )
    assert_equal(
        parse_public_key(_fixture("host_ed25519.pub")).fingerprint(),
        HOST_FINGERPRINT,
    )
    assert_equal(
        parse_public_key(_fixture("user_ed25519.pub")).fingerprint(),
        USER_FINGERPRINT,
    )


def test_the_fingerprint_of_a_blob_is_sha256_in_unpadded_base64() raises:
    var key = parse_public_key(_fixture("user_ed25519.pub"))
    assert_equal(fingerprint(Span(key.blob())), USER_FINGERPRINT)
    # 43 characters: 32 bytes of SHA-256 in base64 without its one `=`.
    assert_equal(USER_FINGERPRINT.byte_length(), 7 + 43)
    var line = _fixture("user_ed25519.pub")
    var parts = line.split(" ")
    var blob = base64_decode(String(parts[1]))
    assert_equal(fingerprint(Span(blob)), USER_FINGERPRINT)


def test_a_key_is_the_same_with_a_comment_or_none() raises:
    var line = _fixture("user_ed25519.pub")
    var parts = line.split(" ")
    var bare = String(parts[0], " ", parts[1])
    var with_comment = parse_public_key(line)
    var without = parse_public_key(bare)
    assert_true(with_comment == without)
    assert_equal(with_comment.line(), bare)
    assert_equal(without.line(), bare)
    # Tabs and runs of spaces separate the fields as they do for sshd.
    assert_true(
        parse_public_key(String(parts[0], "\t  ", parts[1], "   a  comment"))
        == without
    )
    var other = parse_public_key(_fixture("host_ed25519.pub"))
    assert_true(not (other == without))


def test_a_key_made_from_its_32_bytes_is_the_key_of_its_line() raises:
    var read = parse_public_key(_fixture("ca_ed25519.pub"))
    var made = Ed25519PublicKey(read.bytes())
    assert_true(made == read)
    assert_equal(made.fingerprint(), CA_FINGERPRINT)
    var line = _fixture("ca_ed25519.pub")
    var parts = line.split(" ")
    assert_equal(made.line(), String(parts[0], " ", parts[1]))


def test_a_line_of_the_longest_length_reads_and_one_byte_more_is_refused() raises:
    var bare = parse_public_key(_fixture("user_ed25519.pub")).line()
    var comment = String(" ")
    while bare.byte_length() + comment.byte_length() < MAX_PUBLIC_KEY_LINE:
        comment += "c"
    var longest = bare + comment
    assert_equal(longest.byte_length(), MAX_PUBLIC_KEY_LINE)
    assert_equal(parse_public_key(longest).fingerprint(), USER_FINGERPRINT)
    _assert_refused(
        longest + "c",
        SshKeyRefusal.BAD_PUBLIC_KEY,
        "a public key line longer than 4096 bytes",
    )


def test_a_line_that_is_not_one_ed25519_key_is_refused() raises:
    var bare = parse_public_key(_fixture("user_ed25519.pub")).line()
    var key = _filled(32, 7)
    _assert_refused(
        bare + "\n",
        SshKeyRefusal.BAD_PUBLIC_KEY,
        "a public key line holding a line break or NUL",
    )
    _assert_refused(
        String("ssh-ed25519\r", bare),
        SshKeyRefusal.BAD_PUBLIC_KEY,
        "a public key line holding a line break or NUL",
    )
    _assert_refused(
        bare + "\x00",
        SshKeyRefusal.BAD_PUBLIC_KEY,
        "a public key line holding a line break or NUL",
    )
    _assert_refused(
        "", SshKeyRefusal.BAD_PUBLIC_KEY, "a public key line with no key field"
    )
    _assert_refused(
        "ssh-ed25519",
        SshKeyRefusal.BAD_PUBLIC_KEY,
        "a public key line with no key field",
    )
    _assert_refused(
        "ssh-ed25519 AAAA!AAA",
        SshKeyRefusal.BAD_PUBLIC_KEY,
        "a public key that is not base64",
    )
    _assert_refused(
        ECDSA_LINE,
        SshKeyRefusal.BAD_PUBLIC_KEY,
        "a key type other than ssh-ed25519",
    )
    _assert_refused(
        _line("ssh-rsa", _blob("ssh-rsa", key)),
        SshKeyRefusal.BAD_PUBLIC_KEY,
        "a key type other than ssh-ed25519",
    )
    _assert_refused(
        _line("ssh-ed25519", _blob("ssh-rsa", key)),
        SshKeyRefusal.BAD_PUBLIC_KEY,
        "a key type field that differs from the key's own type",
    )
    _assert_refused(
        _line("ssh-rsa", _blob("ssh-ed25519", key)),
        SshKeyRefusal.BAD_PUBLIC_KEY,
        "a key type field that differs from the key's own type",
    )
    _assert_refused(
        _line("ssh-ed25519", _blob("ssh-ed25519", _filled(31, 7))),
        SshKeyRefusal.BAD_PUBLIC_KEY,
        "an ssh-ed25519 key that is not 32 bytes",
    )
    _assert_refused(
        _line("ssh-ed25519", _blob("ssh-ed25519", _filled(33, 7))),
        SshKeyRefusal.BAD_PUBLIC_KEY,
        "an ssh-ed25519 key that is not 32 bytes",
    )
    var trailing = _blob("ssh-ed25519", key)
    trailing.append(0)
    _assert_refused(
        _line("ssh-ed25519", trailing),
        SshKeyRefusal.BAD_PUBLIC_KEY,
        "bytes after the end of the key",
    )


def test_a_key_cut_anywhere_is_refused_as_truncated() raises:
    var line = _fixture("user_ed25519.pub")
    var parts = line.split(" ")
    var blob = base64_decode(String(parts[1]))
    for n in range(1, len(blob)):
        var cut = List[UInt8]()
        for i in range(n):
            cut.append(blob[i])
        # Cut inside the type string's length, inside the type, inside the
        # key's length or inside the key: each is the same refusal.
        _assert_refused(
            _line("ssh-ed25519", cut),
            SshKeyRefusal.TRUNCATED,
            "the key ends inside a field",
        )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
