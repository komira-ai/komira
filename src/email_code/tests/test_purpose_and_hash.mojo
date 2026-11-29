# =============================================================================
# test_purpose_and_hash.mojo -- the purposes and the hash of a code, with no
#   database.
# =============================================================================
#
#   test_purpose_ordinals_and_names
#       verify is 0 and sign-in 1 (the stored and hashed values), each equal
#       to itself and not to the other, with distinct names
#   test_hash_vectors
#       the hash is SHA-256 hex of `<email>|<ordinal>|<code>`, pinned for a
#       verify and a sign-in code and for leading zeros
#   test_hash_binds_email_and_purpose
#       the same digits under another purpose or another email hash apart;
#       an email differing only in case or surrounding whitespace hashes the
#       same; the hash is never the code or the material
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from email_code import EmailCodePurpose, email_code_hash

comptime ANN_VERIFY_042317 = "5ae1e19ceac7a88cf5949258e68b048c663cd7de17e8b334a1891efe5cac01b6"
comptime ANN_SIGN_IN_042317 = "1fb1d61c512f181b5ba767867095b726e74dbe4b5b47102ad3f97993884744ba"
comptime ANN_VERIFY_000000 = "8ff666660e0fb838a027d215f4df21aeaddc70bce99b8acc3b6062be6b72448e"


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
    assert_equal(email_code_hash("ann@example.com", EmailCodePurpose.verify(), "042317"), ANN_VERIFY_042317)
    assert_equal(email_code_hash("ann@example.com", EmailCodePurpose.sign_in(), "042317"), ANN_SIGN_IN_042317)
    assert_equal(email_code_hash("ann@example.com", EmailCodePurpose.verify(), "000000"), ANN_VERIFY_000000)


def test_hash_binds_email_and_purpose() raises:
    var verify = email_code_hash("ann@example.com", EmailCodePurpose.verify(), "042317")
    var sign_in = email_code_hash("ann@example.com", EmailCodePurpose.sign_in(), "042317")
    var other = email_code_hash("bob@example.com", EmailCodePurpose.verify(), "042317")
    assert_true(verify != sign_in, "another purpose hashes apart")
    assert_true(verify != other, "another email hashes apart")
    assert_equal(
        email_code_hash(" \tAnn@Example.COM\r\n", EmailCodePurpose.verify(), "042317"),
        verify,
        "case and surrounding whitespace are normalized away",
    )
    assert_true(verify != "042317", "the hash is not the code")
    assert_true(verify != "ann@example.com|0|042317", "the hash is not the material")
    assert_equal(verify.byte_length(), 64)


def main() raises:
    test_purpose_ordinals_and_names()
    test_hash_vectors()
    test_hash_binds_email_and_purpose()
    print("PASS email_code test_purpose_and_hash")
