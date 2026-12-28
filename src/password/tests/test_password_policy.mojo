# check_password: the length floor in code points and the twenty common
# passwords. What each case holds:
# - 9 ASCII characters are refused with the too-short message and 10 pass;
#   the empty password is too short;
# - 256 characters pass and 257 are refused with the too-long message; 256
#   four-byte characters (1024 bytes) pass, so every accepted password fits
#   the hash's byte cap;
# - the length is code points, not UTF-8 bytes: 5 CJK characters (15 bytes),
#   3 emoji (12 bytes) and 9 accented Latin letters (18 bytes) are refused, 10
#   CJK characters pass, and a combining mark counts as one code point;
# - each of the twenty is refused with the too-common message, as written, in
#   upper case and in mixed case;
# - only equality is refused: each of the twenty with a character appended or
#   prepended passes, and so does a space-padded copy (nothing is trimmed);
# - case is folded for ASCII only: the full-width spelling of a common
#   password passes;
# - the length is checked first: a 9-character prefix of a common password
#   is too short, not too common.

from std.testing import assert_equal, assert_false, assert_true

from password import (
    MAX_PASSWORD_BYTES,
    MAX_PASSWORD_LEN,
    MIN_PASSWORD_LEN,
    PasswordCheck,
    check_password,
)


comptime _TOO_SHORT = "password must be at least 10 characters"
comptime _TOO_LONG = "password must be at most 256 characters"
comptime _TOO_COMMON = "password is too common — choose a less-guessable password"


def _the_twenty() -> List[String]:
    var out = List[String]()
    out.append(String("password12"))
    out.append(String("password123"))
    out.append(String("password1234"))
    out.append(String("1234567890"))
    out.append(String("12345678901"))
    out.append(String("123456789012"))
    out.append(String("qwerty1234"))
    out.append(String("qwertyuiop"))
    out.append(String("1q2w3e4r5t"))
    out.append(String("passw0rd12"))
    out.append(String("iloveyou12"))
    out.append(String("letmein123"))
    out.append(String("welcome123"))
    out.append(String("admin12345"))
    out.append(String("abc123abc1"))
    out.append(String("password!1"))
    out.append(String("monkey1234"))
    out.append(String("trustno123"))
    out.append(String("changeme12"))
    out.append(String("0123456789"))
    return out^


def _refused(c: PasswordCheck, message: String, what: String) raises:
    assert_false(c.ok, what)
    assert_equal(c.message, message, what)


def _passes(c: PasswordCheck, what: String) raises:
    assert_true(c.ok, what)
    assert_equal(c.message, "", what)


def _repeat(s: String, n: Int) -> String:
    var out = String("")
    for _ in range(n):
        out += s
    return out^


def _alternate_case(s: String) -> String:
    """Upper-case every other ASCII letter."""
    var out = String("")
    var i = 0
    for c in s.codepoint_slices():
        var piece = String(c)
        if i % 2 == 0:
            piece = piece.upper()
        out += piece
        i += 1
    return out^


def test_ascii_length_floor() raises:
    assert_equal(MIN_PASSWORD_LEN, 10)
    _refused(check_password(""), _TOO_SHORT, "empty")
    _refused(check_password("abcdefgh1"), _TOO_SHORT, "9 characters")
    _passes(check_password("abcdefgh12"), "10 characters")
    _passes(check_password("abcdefgh123"), "11 characters")


def test_length_ceiling() raises:
    assert_equal(MAX_PASSWORD_LEN, 256)
    _passes(check_password(_repeat("a", 256)), "256 characters")
    _refused(check_password(_repeat("a", 257)), _TOO_LONG, "257 characters")
    _refused(check_password(_repeat("a", 4096)), _TOO_LONG, "4096 characters")
    var widest = _repeat("🔒", 256)
    assert_equal(widest.byte_length(), MAX_PASSWORD_BYTES)
    _passes(check_password(widest), "256 four-byte characters fit the hash cap")
    _refused(check_password(_repeat("🔒", 257)), _TOO_LONG, "257 four-byte characters")


def test_length_counts_code_points() raises:
    var five_cjk = _repeat("字", 5)
    assert_equal(five_cjk.byte_length(), 15)
    _refused(check_password(five_cjk), _TOO_SHORT, "5 CJK characters in 15 bytes")
    var three_emoji = _repeat("🔒", 3)
    assert_equal(three_emoji.byte_length(), 12)
    _refused(check_password(three_emoji), _TOO_SHORT, "3 emoji in 12 bytes")
    var nine_accented = String("éèêëàâäîï")
    assert_equal(nine_accented.byte_length(), 18)
    _refused(check_password(nine_accented), _TOO_SHORT, "9 accented letters in 18 bytes")
    _refused(check_password(_repeat("字", 9)), _TOO_SHORT, "9 CJK characters")
    _passes(check_password(_repeat("字", 10)), "10 CJK characters in 30 bytes")
    # 9 letters and a combining acute accent: 10 code points.
    _passes(check_password(String("abcdefghi") + chr(0x301)), "a combining mark is a code point")


def test_each_common_password_refused() raises:
    var twenty = _the_twenty()
    assert_equal(len(twenty), 20)
    for i in range(len(twenty)):
        var p = twenty[i]
        _refused(check_password(p), _TOO_COMMON, p)
        _refused(check_password(p.upper()), _TOO_COMMON, p.upper())
        _refused(check_password(_alternate_case(p)), _TOO_COMMON, _alternate_case(p))


def test_only_equality_is_refused() raises:
    var twenty = _the_twenty()
    for i in range(len(twenty)):
        var p = twenty[i]
        _passes(check_password(p + "x"), p + "x")
        _passes(check_password(String("x") + p), String("x") + p)
        _passes(check_password(String(" ") + p + " "), "padded " + p)


def test_case_folds_ascii_only() raises:
    # "password12" in full-width forms (U+FF50 ... U+FF12): 10 code points.
    var wide = String("ｐａｓｓｗｏｒｄ１２")
    assert_equal(wide.count_codepoints(), 10)
    _passes(check_password(wide), "full-width is not ASCII")
    _passes(check_password(String("pässword12")), "a non-ASCII letter is not its ASCII base")


def test_length_checked_first() raises:
    _refused(check_password("password1"), _TOO_SHORT, "a 9-character prefix of a common one")
    _refused(check_password("PASSWORD1"), _TOO_SHORT, "and in upper case")


def main() raises:
    test_ascii_length_floor()
    test_length_ceiling()
    test_length_counts_code_points()
    test_each_common_password_refused()
    test_only_equality_is_refused()
    test_case_folds_ascii_only()
    test_length_checked_first()
    print("test_password_policy: OK")
