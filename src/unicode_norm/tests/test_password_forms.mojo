# =============================================================================
# unicode_norm/tests/test_password_forms.mojo -- one password typed different
# ways normalises to the same bytes.
# =============================================================================
#
# A login hashes nfkc(password), so every way of typing one password must give
# the same bytes, and those bytes are fixed: a hash stored by the Rust
# coordinator was taken over the crate's NFKC, so a different but consistent
# form would lock its users out. Each case pins the UTF-8 bytes.
#
#   * test_composed_and_decomposed_accents: precomposed letters and a letter
#     followed by its combining accent give the composed bytes.
#   * test_one_letter_three_ways: U+212B ANGSTROM SIGN, U+00C5 and A + U+030A
#     give the bytes of U+00C5.
#   * test_compatibility_forms: fullwidth letters and digits, the fi ligature,
#     a vulgar fraction and a circled digit give their plain forms.
#   * test_hangul_syllables_and_jamo: Hangul syllables and the jamo they are
#     made of give the syllables.
#   * test_marks_in_either_order: two marks of different classes, typed in
#     either order, give one order.
#   * test_different_passwords_stay_different: NFKC does not remove accents or
#     fold case, so a password and a near miss stay apart.
# =============================================================================

from std.testing import assert_equal, assert_not_equal

from unicode_norm import nfkc


def _text(cps: List[Int]) -> String:
    """The text of the code points `cps`."""
    var out = List[UInt8]()
    for i in range(len(cps)):
        var cp = cps[i]
        if cp < 0x80:
            out.append(UInt8(cp))
        elif cp < 0x800:
            out.append(UInt8(0xC0 | (cp >> 6)))
            out.append(UInt8(0x80 | (cp & 0x3F)))
        elif cp < 0x10000:
            out.append(UInt8(0xE0 | (cp >> 12)))
            out.append(UInt8(0x80 | ((cp >> 6) & 0x3F)))
            out.append(UInt8(0x80 | (cp & 0x3F)))
        else:
            out.append(UInt8(0xF0 | (cp >> 18)))
            out.append(UInt8(0x80 | ((cp >> 12) & 0x3F)))
            out.append(UInt8(0x80 | ((cp >> 6) & 0x3F)))
            out.append(UInt8(0x80 | (cp & 0x3F)))
    return String(unsafe_from_utf8=Span(out))


def _hex(s: String) -> String:
    """The bytes of `s` as lowercase hexadecimal."""
    var out = String("")
    var b = s.as_bytes()
    for i in range(len(b)):
        out += _nibble(Int(b[i]) >> 4) + _nibble(Int(b[i]) & 0xF)
    return out


def _nibble(v: Int) -> String:
    return chr(v + 48) if v < 10 else chr(v + 87)


def _same_bytes(want_hex: String, *forms: String) raises:
    """Every one of `forms` normalises to the bytes `want_hex`."""
    var i = 0
    for form in forms:
        assert_equal(_hex(nfkc(form)), want_hex, "form " + String(i))
        i += 1


def test_composed_and_decomposed_accents() raises:
    # "Crème brûlée": e grave, u circumflex, e acute.
    var composed = _text(
        [0x43, 0x72, 0xE8, 0x6D, 0x65, 0x20, 0x62, 0x72, 0xFB, 0x6C, 0xE9, 0x65]
    )
    var decomposed = _text(
        [
            0x43, 0x72, 0x65, 0x300, 0x6D, 0x65, 0x20, 0x62, 0x72, 0x75, 0x302,
            0x6C, 0x65, 0x301, 0x65,
        ]
    )
    _same_bytes("4372c3a86d65206272c3bb6cc3a965", composed, decomposed)


def test_one_letter_three_ways() raises:
    _same_bytes("c385", _text([0x212B]), _text([0xC5]), _text([0x41, 0x30A]))


def test_compatibility_forms() raises:
    # Fullwidth "ｐａｓｓ１２３" and plain "pass123".
    _same_bytes(
        "70617373313233",
        _text([0xFF50, 0xFF41, 0xFF53, 0xFF53, 0xFF11, 0xFF12, 0xFF13]),
        "pass123",
    )
    # U+FB01 LATIN SMALL LIGATURE FI.
    _same_bytes("6669", _text([0xFB01]), "fi")
    # U+00BD VULGAR FRACTION ONE HALF: 1, U+2044 FRACTION SLASH, 2.
    _same_bytes("31e2818432", _text([0xBD]), _text([0x31, 0x2044, 0x32]))
    # U+2460 CIRCLED DIGIT ONE.
    _same_bytes("31", _text([0x2460]), "1")


def test_hangul_syllables_and_jamo() raises:
    # Three syllables (LVT, LVT, LV) and their eight jamo.
    _same_bytes(
        "ed959ceab5adec96b4",
        _text([0xD55C, 0xAD6D, 0xC5B4]),
        _text([0x1112, 0x1161, 0x11AB, 0x1100, 0x116E, 0x11A8, 0x110B, 0x1165]),
    )


def test_marks_in_either_order() raises:
    # U+0323 (class 220) and U+0307 (class 230) after q, which composes with
    # neither: the lower class comes first.
    _same_bytes(
        "71cca3cc87", _text([0x71, 0x307, 0x323]), _text([0x71, 0x323, 0x307])
    )


def test_different_passwords_stay_different() raises:
    assert_not_equal(nfkc(_text([0xC5])), nfkc("A"))
    assert_not_equal(nfkc("Password"), nfkc("password"))
    assert_not_equal(nfkc(_text([0xE9])), nfkc(_text([0xE8])))


def main() raises:
    test_composed_and_decomposed_accents()
    test_one_letter_three_ways()
    test_compatibility_forms()
    test_hangul_syllables_and_jamo()
    test_marks_in_either_order()
    test_different_passwords_stay_different()
    print("test_password_forms: OK")
