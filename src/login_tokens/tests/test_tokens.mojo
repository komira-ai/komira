# =============================================================================
# login_tokens/tests/test_tokens.mojo — session, API key and invite tokens and
# the one hash a store keeps of each.
# =============================================================================
#
# Each test pins the entropy, so it asserts exact strings:
#   * a token is its class prefix and the 32 drawn bytes as 64 lowercase hex
#     characters (bytes 0x00 and 0xff included);
#   * `hash_token` is SHA-256 in lowercase hex (the FIPS 180-4 "abc" vector);
#   * the hash is never the plaintext, and a stored hash presented as a bearer
#     looks up a different hash;
#   * the same 32 bytes under the three classes give three different hashes,
#     each over the whole string, prefix included;
#   * `is_api_key` routes by the exact, case-sensitive prefix;
#   * an entropy that returns another length than 32, or fails, is refused and
#     no token is made;
#   * two tokens from the system CSPRNG differ.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_raises, assert_true

from login_tokens import (
    API_KEY_PREFIX,
    INVITE_PREFIX,
    TOKEN_BYTES,
    TOKEN_HEX_CHARS,
    ApiKeyToken,
    InviteToken,
    SessionToken,
    SystemTokenEntropy,
    TokenEntropy,
    hash_token,
    is_api_key,
)


struct _Counting(TokenEntropy):
    """Byte i of a draw is `start + i` (mod 256); with `short`, each draw is
    one byte short; with `fail`, each draw raises."""

    var start: Int
    var short: Bool
    var fail: Bool
    var draws: Int

    def __init__(out self, start: Int, short: Bool = False, fail: Bool = False):
        self.start = start
        self.short = short
        self.fail = fail
        self.draws = 0

    def draw(mut self, count: Int) raises -> List[UInt8]:
        self.draws += 1
        if self.fail:
            raise Error("test entropy: unavailable")
        var n = count - 1 if self.short else count
        var out = List[UInt8]()
        for i in range(n):
            out.append(UInt8((self.start + i) % 256))
        return out^


comptime _BODY_0 = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
"""Bytes 0x00 to 0x1f in hex."""
comptime _BODY_E0 = "e0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbfcfdfeff"
"""Bytes 0xe0 to 0xff in hex."""
comptime _SHA256_SESSION_0 = "6c86c6aac5fb24bcf5d9939cb7d7d5645ce39418f449e03b262dd4fa14b4b92b"
comptime _SHA256_AK_0 = "c4bc36b977fb1a5e680739a21324d172138c7ccad08e3f2addc54cc2ecd62104"
comptime _SHA256_OI_0 = "e51accc343855adc0afc80903d8d453bbe59b0d2267138ac1f1aa920e4c019f6"
comptime _SHA256_OF_SESSION_0_HASH = "6ad11908f3afcea64cd243156045f8ec0e5174b519597633e1ab1c4c18b56a1a"


def _is_lower_hex(s: String) -> Bool:
    for b in s.as_bytes():
        var digit = b >= UInt8(ord("0")) and b <= UInt8(ord("9"))
        var letter = b >= UInt8(ord("a")) and b <= UInt8(ord("f"))
        if not (digit or letter):
            return False
    return True


def test_hash_token_is_sha256_lowercase_hex() raises:
    # FIPS 180-4 appendix B.1.
    assert_equal(
        hash_token("abc"),
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    )
    assert_equal(
        hash_token(""),
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
    )


def test_session_token_is_the_drawn_bytes_in_hex() raises:
    var e = _Counting(0)
    var t = SessionToken.generate(e)
    assert_equal(t.as_str(), _BODY_0)
    assert_equal(e.draws, 1)
    var high = _Counting(0xE0)
    assert_equal(SessionToken.generate(high).as_str(), _BODY_E0)
    assert_equal(TOKEN_BYTES, 32)
    assert_equal(TOKEN_HEX_CHARS, 64)


def test_session_hash_is_never_the_plaintext() raises:
    var e = _Counting(0)
    var t = SessionToken.generate(e)
    assert_equal(t.hashed(), _SHA256_SESSION_0)
    assert_true(t.hashed() != t.as_str())
    # Mint and resolve agree: a presented bearer hashes to the stored value.
    assert_equal(hash_token(t.as_str()), t.hashed())
    assert_equal(SessionToken(plaintext=t.as_str()).hashed(), t.hashed())
    # A stored hash presented as a bearer looks up the hash of the hash, which
    # is not the stored value.
    assert_equal(hash_token(t.hashed()), _SHA256_OF_SESSION_0_HASH)
    assert_true(hash_token(t.hashed()) != t.hashed())


def test_api_key_is_prefix_and_hex_hashed_whole() raises:
    var e = _Counting(0)
    var k = ApiKeyToken.generate(e)
    assert_equal(String(API_KEY_PREFIX), "ak_")
    assert_equal(k.as_str(), "ak_" + _BODY_0)
    assert_equal(k.as_str().byte_length(), 3 + TOKEN_HEX_CHARS)
    assert_equal(k.hashed(), _SHA256_AK_0)
    assert_equal(hash_token(k.as_str()), k.hashed())
    assert_equal(ApiKeyToken(plaintext=k.as_str()).hashed(), k.hashed())
    assert_true(k.hashed() != k.as_str())


def test_invite_is_prefix_and_hex_hashed_whole() raises:
    var e = _Counting(0)
    var i = InviteToken.generate(e)
    assert_equal(String(INVITE_PREFIX), "oi_")
    assert_equal(i.as_str(), "oi_" + _BODY_0)
    assert_equal(i.hashed(), _SHA256_OI_0)
    assert_equal(hash_token(i.as_str()), i.hashed())
    assert_equal(InviteToken(plaintext=i.as_str()).hashed(), i.hashed())
    assert_true(i.hashed() != i.as_str())


def test_prefixes_keep_the_hash_spaces_apart() raises:
    # The same 32 bytes under each class.
    var e1 = _Counting(0)
    var e2 = _Counting(0)
    var e3 = _Counting(0)
    var s = SessionToken.generate(e1).hashed()
    var k = ApiKeyToken.generate(e2).hashed()
    var i = InviteToken.generate(e3).hashed()
    assert_true(s != k)
    assert_true(s != i)
    assert_true(k != i)
    # The prefix is hashed with the body: an API key's hash is not the hash
    # of its body, which is the session token made from the same bytes.
    assert_true(k != hash_token(_BODY_0))
    assert_equal(s, hash_token(_BODY_0))


def test_is_api_key_reads_the_exact_prefix() raises:
    var e = _Counting(7)
    assert_true(is_api_key(ApiKeyToken.generate(e).as_str()))
    assert_true(is_api_key("ak_"))
    var e2 = _Counting(7)
    assert_false(is_api_key(SessionToken.generate(e2).as_str()))
    var e3 = _Counting(7)
    assert_false(is_api_key(InviteToken.generate(e3).as_str()))
    assert_false(is_api_key(""))
    assert_false(is_api_key("ak"))
    assert_false(is_api_key("AK_" + _BODY_0))
    assert_false(is_api_key(" ak_" + _BODY_0))
    assert_false(is_api_key("xak_" + _BODY_0))


def test_a_short_draw_makes_no_token() raises:
    var e = _Counting(0, short=True)
    with assert_raises(contains="LoginTokenError: entropy returned 31 bytes, wanted 32"):
        _ = SessionToken.generate(e)
    var e2 = _Counting(0, short=True)
    with assert_raises(contains="LoginTokenError: entropy returned 31 bytes, wanted 32"):
        _ = ApiKeyToken.generate(e2)
    var e3 = _Counting(0, short=True)
    with assert_raises(contains="LoginTokenError: entropy returned 31 bytes, wanted 32"):
        _ = InviteToken.generate(e3)


def test_a_failed_draw_makes_no_token() raises:
    var e = _Counting(0, fail=True)
    with assert_raises(contains="test entropy: unavailable"):
        _ = SessionToken.generate(e)
    with assert_raises(contains="test entropy: unavailable"):
        _ = ApiKeyToken.generate(e)
    with assert_raises(contains="test entropy: unavailable"):
        _ = InviteToken.generate(e)
    assert_equal(e.draws, 3)


def test_system_entropy_makes_distinct_tokens() raises:
    var sys = SystemTokenEntropy()
    var a = SessionToken.generate(sys)
    var b = SessionToken.generate(sys)
    assert_equal(a.as_str().byte_length(), TOKEN_HEX_CHARS)
    assert_true(_is_lower_hex(a.as_str()))
    assert_true(a.as_str() != b.as_str())
    var k = ApiKeyToken.generate(sys)
    assert_true(is_api_key(k.as_str()))
    assert_true(_is_lower_hex(String(k.as_str()[byte=3:])))
    var i = InviteToken.generate(sys)
    assert_true(i.as_str().startswith("oi_"))
    assert_true(_is_lower_hex(String(i.as_str()[byte=3:])))
    assert_equal(i.as_str().byte_length(), 3 + TOKEN_HEX_CHARS)


def main() raises:
    test_hash_token_is_sha256_lowercase_hex()
    test_session_token_is_the_drawn_bytes_in_hex()
    test_session_hash_is_never_the_plaintext()
    test_api_key_is_prefix_and_hex_hashed_whole()
    test_invite_is_prefix_and_hex_hashed_whole()
    test_prefixes_keep_the_hash_spaces_apart()
    test_is_api_key_reads_the_exact_prefix()
    test_a_short_draw_makes_no_token()
    test_a_failed_draw_makes_no_token()
    test_system_entropy_makes_distinct_tokens()
    print("PASS login_tokens test_tokens")
