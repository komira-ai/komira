# =============================================================================
# test_purpose_and_hash.mojo -- the purposes and the keyed hash of a code,
#   with no database.
# =============================================================================
#
#   test_purpose_ordinals_and_names
#       verify is 0 and sign-in 1 (the stored and hashed values), each equal
#       to itself and not to the other, with distinct names
#   test_hash_vectors
#       the hash is HMAC-SHA-256 hex of `<email>|<ordinal>|<code>` under the
#       key, pinned for a verify and a sign-in code and for leading zeros
#   test_hash_binds_key_email_and_purpose
#       the same digits under another key, another purpose or another email
#       hash apart; an email differing only in case or surrounding whitespace
#       hashes the same; the hash is never the code, the material, or the
#       unkeyed SHA-256 of the material
#   test_short_key_refused
#       a key of 31 bytes (or none) is refused with ERR_SHORT_KEY; 32 and 64
#       bytes are accepted
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from email_code import (
    CODE_HASH_KEY_MIN_BYTES,
    CodeHashKey,
    ERR_SHORT_KEY,
    EmailCodePurpose,
    email_code_hash,
)

# HMAC-SHA-256 under the key 0x00..0x1f.
comptime ANN_VERIFY_042317 = "f6f578a23104ae141c78e55d476f2be0145ac14c34dda1f99a73f78b845b264d"
comptime ANN_SIGN_IN_042317 = "fdc639c4c6fef820a27d423d7498d0970e8d195269f1789c8d3853b9ef6ff836"
comptime ANN_VERIFY_000000 = "30de56c60b00e8e3fb2ef31850514236e8e3af6e9fc934f1d3faea4502f52b8a"
# The same material under the key of 32 bytes 0x07.
comptime ANN_VERIFY_042317_SEVENS = "9ca9a14a6e7836e5692e24b0c7bf0ef7b356085d6f20e996d9c59ab59a3b1848"
# The plain SHA-256 of "ann@example.com|0|042317", which a keyed hash must not be.
comptime ANN_VERIFY_042317_UNKEYED = "5ae1e19ceac7a88cf5949258e68b048c663cd7de17e8b334a1891efe5cac01b6"


def _bytes(n: Int, first: Int, step: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(n):
        out.append(UInt8(first + i * step))
    return out^


def _key() raises -> CodeHashKey:
    return CodeHashKey(_bytes(32, 0, 1))


def test_purpose_ordinals_and_names() raises:
    assert_equal(EmailCodePurpose.verify().ordinal(), 0)
    assert_equal(EmailCodePurpose.sign_in().ordinal(), 1)
    assert_true(EmailCodePurpose.verify() == EmailCodePurpose.verify())
    assert_true(EmailCodePurpose.sign_in() == EmailCodePurpose.sign_in())
    assert_false(EmailCodePurpose.verify() == EmailCodePurpose.sign_in())
    assert_true(EmailCodePurpose.verify() != EmailCodePurpose.sign_in())
    assert_false(EmailCodePurpose.verify() != EmailCodePurpose.verify())
    assert_equal(EmailCodePurpose.verify().name(), "verify")
    assert_equal(EmailCodePurpose.sign_in().name(), "sign_in")
    assert_equal(String(EmailCodePurpose.sign_in()), "sign_in", "a purpose writes its name")


def test_hash_vectors() raises:
    var key = _key()
    assert_equal(email_code_hash(key, "ann@example.com", EmailCodePurpose.verify(), "042317"), ANN_VERIFY_042317)
    assert_equal(email_code_hash(key, "ann@example.com", EmailCodePurpose.sign_in(), "042317"), ANN_SIGN_IN_042317)
    assert_equal(email_code_hash(key, "ann@example.com", EmailCodePurpose.verify(), "000000"), ANN_VERIFY_000000)
    var sevens = CodeHashKey(_bytes(32, 7, 0))
    assert_equal(
        email_code_hash(sevens, "ann@example.com", EmailCodePurpose.verify(), "042317"), ANN_VERIFY_042317_SEVENS
    )


def test_hash_binds_key_email_and_purpose() raises:
    var key = _key()
    var verify = email_code_hash(key, "ann@example.com", EmailCodePurpose.verify(), "042317")
    var sign_in = email_code_hash(key, "ann@example.com", EmailCodePurpose.sign_in(), "042317")
    var other = email_code_hash(key, "bob@example.com", EmailCodePurpose.verify(), "042317")
    var rekeyed = email_code_hash(CodeHashKey(_bytes(32, 1, 1)), "ann@example.com", EmailCodePurpose.verify(), "042317")
    assert_true(verify != sign_in, "another purpose hashes apart")
    assert_true(verify != other, "another email hashes apart")
    assert_true(verify != rekeyed, "another key hashes apart")
    assert_equal(
        email_code_hash(key, " \tAnn@Example.COM\r\n", EmailCodePurpose.verify(), "042317"),
        verify,
        "case and surrounding whitespace are normalized away",
    )
    assert_true(verify != "042317", "the hash is not the code")
    assert_true(verify != "ann@example.com|0|042317", "the hash is not the material")
    assert_true(verify != ANN_VERIFY_042317_UNKEYED, "the hash is not the unkeyed SHA-256")
    assert_equal(verify.byte_length(), 64)


def test_short_key_refused() raises:
    assert_equal(CODE_HASH_KEY_MIN_BYTES, 32)
    for n in [0, 31]:
        var got = String("ok")
        try:
            _ = CodeHashKey(_bytes(n, 0, 1))
        except e:
            got = String(e)
        assert_equal(got, String(ERR_SHORT_KEY))
    var long = CodeHashKey(_bytes(64, 0, 1))
    assert_equal(email_code_hash(long, "a@example.com", EmailCodePurpose.verify(), "000000").byte_length(), 64)
    _ = CodeHashKey(_bytes(32, 0, 1))


def main() raises:
    test_purpose_ordinals_and_names()
    test_hash_vectors()
    test_hash_binds_key_email_and_purpose()
    test_short_key_refused()
    print("PASS email_code test_purpose_and_hash")
