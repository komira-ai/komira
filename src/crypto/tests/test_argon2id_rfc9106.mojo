# =============================================================================
# crypto/tests/test_argon2id_rfc9106.mojo: Argon2id (RFC 9106) over
# libsodium's Argon2, against the RFC's vector and tags another
# implementation wrote.
# =============================================================================
#
# What each case holds:
# - the Argon2id vector of RFC 9106 section 5.3 (t 3, m 32 KiB, p 4, a
#   secret key and associated data) gives the RFC's tag, so every input of
#   section 3.1 reaches the computation in the RFC's order;
# - with no secret and no associated data, the tags of two PHC strings the
#   Rust coordinator wrote (the `argon2` crate 0.6.0: m 64, t 3, p 2, and
#   m 32, t 1, p 4) are computed from their salts and passwords, so lanes
#   above one compute as another implementation computes them;
# - changing any one input (password, salt, secret, associated data,
#   passes, memory, lanes, tag length) changes the tag;
# - the smallest tag (16 bytes) and salt (8 bytes) libsodium takes are
#   taken, and 8 KiB a lane is taken;
# - each refusal names libsodium's ARGON2_* code, exactly: a salt of 7 bytes
#   (-6), a tag of 15 bytes (-2), no pass (-12), less than 8 KiB a lane
#   (-14), no lane (-16); a number outside 32 bits is refused before the
#   call, by name.
# =============================================================================

from std.testing import assert_equal, assert_not_equal

from crypto import argon2id, hex_lower
from encoding import hex_decode


# RFC 9106 section 5.3: Argon2id, version 0x13.
comptime _RFC_PASSWORD = "0101010101010101010101010101010101010101010101010101010101010101"
comptime _RFC_SALT = "02020202020202020202020202020202"
comptime _RFC_SECRET = "0303030303030303"
comptime _RFC_AD = "040404040404040404040404"
comptime _RFC_TAG = "0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659"

# $argon2id$v=19$m=64,t=3,p=2$Ns9JtxZ0JjtiK4yYXzqqmg$FW0F1UjRCCycEpItbpRBiPhuLwlLGIgZTKAsYLQmQFw,
# written by the Rust coordinator for "tangerine-lamp-44".
comptime _P2_SALT = "36cf49b71674263b622b8c985f3aaa9a"
comptime _P2_TAG = "156d05d548d1082c9c12922d6e944188f86e2f094b1888194ca02c60b426405c"

# $argon2id$v=19$m=32,t=1,p=4$+q9v0vpFDPL4zKJrUo3u2A$AoODdHPcrNMx2Nnj+eSfF1rqx1ZaF7UGZVVRq6t49FE,
# written by the Rust coordinator for "Zebra crossing at 9pm!".
comptime _P4_SALT = "faaf6fd2fa450cf2f8cca26b528deed8"
comptime _P4_TAG = "0283837473dcacd331d8d9e3f9e49f175aeac7565a17b506655551abab78f451"


def _bytes(hex: String) raises -> List[UInt8]:
    return hex_decode(hex)


def _rfc(
    password: String = _RFC_PASSWORD,
    salt: String = _RFC_SALT,
    secret: String = _RFC_SECRET,
    ad: String = _RFC_AD,
    iterations: Int = 3,
    memory_kib: Int = 32,
    parallelism: Int = 4,
    tag_bytes: Int = 32,
) raises -> String:
    """The hex tag of the RFC inputs with the named ones replaced."""
    var p = _bytes(password)
    var s = _bytes(salt)
    var k = _bytes(secret)
    var x = _bytes(ad)
    var tag = argon2id(
        Span[UInt8](p),
        Span[UInt8](s),
        iterations=iterations,
        memory_kib=memory_kib,
        parallelism=parallelism,
        tag_bytes=tag_bytes,
        secret=Span[UInt8](k),
        associated_data=Span[UInt8](x),
    )
    return hex_lower(Span[UInt8](tag))


def _plain(
    password: String,
    salt_hex: String,
    iterations: Int,
    memory_kib: Int,
    parallelism: Int,
) raises -> String:
    """The hex 32-byte tag with no secret and no associated data."""
    var s = _bytes(salt_hex)
    # Two lists: one value may not be passed to two mutable spans.
    var no_secret = List[UInt8]()
    var no_ad = List[UInt8]()
    var tag = argon2id(
        password.as_bytes(),
        Span[UInt8](s),
        iterations=iterations,
        memory_kib=memory_kib,
        parallelism=parallelism,
        tag_bytes=32,
        secret=Span[UInt8](no_secret),
        associated_data=Span[UInt8](no_ad),
    )
    return hex_lower(Span[UInt8](tag))


def _refusal(
    salt: String = _RFC_SALT,
    iterations: Int = 3,
    memory_kib: Int = 32,
    parallelism: Int = 4,
    tag_bytes: Int = 32,
) -> String:
    """The message `argon2id` raises for the RFC inputs with the named ones
    replaced, or "no error"."""
    try:
        _ = _rfc(
            salt=salt,
            iterations=iterations,
            memory_kib=memory_kib,
            parallelism=parallelism,
            tag_bytes=tag_bytes,
        )
    except e:
        return String(e)
    return String("no error")


def test_rfc9106_section_5_3() raises:
    assert_equal(_rfc(), _RFC_TAG)


def test_rust_coordinator_tag_two_lanes() raises:
    assert_equal(_plain("tangerine-lamp-44", _P2_SALT, 3, 64, 2), _P2_TAG)


def test_rust_coordinator_tag_four_lanes() raises:
    assert_equal(_plain("Zebra crossing at 9pm!", _P4_SALT, 1, 32, 4), _P4_TAG)


def test_each_input_changes_the_tag() raises:
    # Each changed input is the RFC's with its last byte 0x00.
    assert_not_equal(
        _rfc(
            password="0101010101010101010101010101010101010101010101010101010101010100"
        ),
        _RFC_TAG,
    )
    assert_not_equal(_rfc(salt="02020202020202020202020202020200"), _RFC_TAG)
    assert_not_equal(_rfc(secret="0303030303030300"), _RFC_TAG)
    assert_not_equal(_rfc(ad="040404040404040404040400"), _RFC_TAG)
    # An empty secret and empty associated data are inputs too.
    assert_not_equal(_rfc(secret=""), _RFC_TAG)
    assert_not_equal(_rfc(ad=""), _RFC_TAG)
    assert_not_equal(_rfc(iterations=4), _RFC_TAG)
    # 36 KiB in 4 lanes uses the same 32 blocks, but m is hashed into H0.
    assert_not_equal(_rfc(memory_kib=36), _RFC_TAG)
    assert_not_equal(_rfc(parallelism=2), _RFC_TAG)
    # The tag length is hashed into H0: 31 bytes are not a prefix of 32.
    var t31 = _rfc(tag_bytes=31)
    assert_equal(t31.byte_length(), 62)
    assert_not_equal(
        t31, "0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e6"
    )


def test_smallest_accepted_inputs() raises:
    # A 16-byte tag, the least libsodium writes.
    assert_equal(_rfc(tag_bytes=16).byte_length(), 32)
    # An 8-byte salt, the least libsodium reads.
    assert_equal(_rfc(salt="0202020202020202").byte_length(), 64)
    # 8 KiB a lane: 32 KiB in 4 lanes is the RFC vector itself; 8 in 1.
    assert_equal(_rfc(memory_kib=8, parallelism=1).byte_length(), 64)
    # One pass.
    assert_equal(_rfc(iterations=1).byte_length(), 64)


def test_libsodium_refusals_are_named() raises:
    assert_equal(
        _refusal(salt="02020202020202"),
        "argon2id: libsodium refused the input (ARGON2 error -6)",
    )
    assert_equal(
        _refusal(tag_bytes=15),
        "argon2id: libsodium refused the input (ARGON2 error -2)",
    )
    assert_equal(
        _refusal(iterations=0),
        "argon2id: libsodium refused the input (ARGON2 error -12)",
    )
    assert_equal(
        _refusal(memory_kib=31),
        "argon2id: libsodium refused the input (ARGON2 error -14)",
    )
    assert_equal(
        _refusal(memory_kib=7, parallelism=1),
        "argon2id: libsodium refused the input (ARGON2 error -14)",
    )
    assert_equal(
        _refusal(parallelism=0),
        "argon2id: libsodium refused the input (ARGON2 error -16)",
    )


def test_numbers_outside_32_bits_are_refused_by_name() raises:
    assert_equal(
        _refusal(iterations=-1),
        "argon2id: iterations is -1, outside 0 to 4294967295",
    )
    assert_equal(
        _refusal(memory_kib=4294967296),
        "argon2id: memory_kib is 4294967296, outside 0 to 4294967295",
    )
    assert_equal(
        _refusal(parallelism=4294967296),
        "argon2id: parallelism is 4294967296, outside 0 to 4294967295",
    )
    assert_equal(
        _refusal(tag_bytes=-5),
        "argon2id: tag_bytes is -5, outside 0 to 4294967295",
    )


def main() raises:
    test_rfc9106_section_5_3()
    test_rust_coordinator_tag_two_lanes()
    test_rust_coordinator_tag_four_lanes()
    test_each_input_changes_the_tag()
    test_smallest_accepted_inputs()
    test_libsodium_refusals_are_named()
    test_numbers_outside_32_bits_are_refused_by_name()
    print("test_argon2id_rfc9106: PASS")
