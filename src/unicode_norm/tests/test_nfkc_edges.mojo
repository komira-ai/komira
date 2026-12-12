# =============================================================================
# unicode_norm/tests/test_nfkc_edges.mojo -- the boundaries of each step of
# NFKC, one named case each.
# =============================================================================
#
# The conformance file (test_normalization_test_file) holds every table
# entry; these cases name the edges of the algorithm around the tables, each
# pinned to the code points the Rust crate gives:
#
#   * test_empty_and_ascii: the empty text, and ASCII (U+0000 and U+007F
#     included), are their own form.
#   * test_text_before_the_first_starter: marks before any starter are left
#     as they are, also with nothing after them.
#   * test_blocking: a mark is blocked from the starter by a held mark of its
#     class or above, and is not blocked by one of a lower class; a starter
#     after held marks starts a new composition.
#   * test_stable_order_of_one_class: marks of one class keep their typed
#     order, so a + acute + grave and a + grave + acute differ; a long run of
#     alternating classes is sorted with each class in order.
#   * test_hangul_arithmetic: L+V and LV+T compose, up to the last L, V and
#     T; LV + U+11A7 (the T base, not a T), LVT + T, L+L, and a code point
#     just past each range do not; a syllable followed by a letter stays.
#   * test_compositions_beyond_letter_and_mark: two starters that compose
#     (U+0B47 U+0B3E), and a pair of supplementary code points
#     (U+11099 U+110BA).
#   * test_decompositions_that_do_not_recompose: a singleton (U+F900) and a
#     composition exclusion (U+0958) stay decomposed; the longest expansion
#     (U+FDFA, eighteen code points) is written whole.
#   * test_code_points_without_mappings: an unassigned code point, a private
#     use one and U+10FFFF (beside a starter and a mark) are their own form.
#   * test_idempotent: the NFKC of an NFKC form is itself.
# =============================================================================

from std.testing import assert_equal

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


def _code_points(s: String) -> List[Int]:
    var out = List[Int]()
    for c in s.codepoints():
        out.append(Int(c.to_u32()))
    return out^


def _check(given: List[Int], want: List[Int], what: String) raises:
    """nfkc of the code points `given` is exactly the code points `want`."""
    var got = _code_points(nfkc(_text(given)))
    assert_equal(len(got), len(want), what + ": length")
    for i in range(len(want)):
        assert_equal(
            hex(got[i]), hex(want[i]), what + ": code point " + String(i)
        )


def test_empty_and_ascii() raises:
    assert_equal(nfkc(""), "")
    _check([0x0, 0x41, 0x7E, 0x7F], [0x0, 0x41, 0x7E, 0x7F], "ASCII")


def test_text_before_the_first_starter() raises:
    _check([0x301, 0x61], [0x301, 0x61], "mark then starter")
    _check([0x300, 0x300], [0x300, 0x300], "marks only")


def test_blocking() raises:
    # a + U+0301 composes; a second U+0301 has no composite with a-acute.
    _check([0x61, 0x301, 0x301], [0xE1, 0x301], "second acute held")
    # q composes with no mark: U+0307 is held (230), and U+0301 (230) after it
    # is blocked by a held mark of its class.
    _check([0x71, 0x307, 0x301], [0x71, 0x307, 0x301], "blocked by equal class")
    # U+031B (216) is held; U+0301 (230) is above it, so not blocked, and a +
    # U+0301 composes past it.
    _check([0x61, 0x31B, 0x301], [0xE1, 0x31B], "composes past a lower class")
    # Not blocked, but q + U+0301 has no composite: held after U+031B.
    _check(
        [0x71, 0x31B, 0x301], [0x71, 0x31B, 0x301], "unblocked, no composite"
    )
    # A starter after a held mark writes the held mark and starts again.
    _check([0x71, 0x307, 0x62], [0x71, 0x307, 0x62], "starter after held mark")
    # Two starters that do not compose.
    _check([0x62, 0x61, 0x301], [0x62, 0xE1], "starter after starter")


def test_stable_order_of_one_class() raises:
    _check([0x61, 0x301, 0x300], [0xE1, 0x300], "acute then grave")
    _check([0x61, 0x300, 0x301], [0xE0, 0x301], "grave then acute")
    # x, then U+0301 (230) and U+0323 (220) alternating, 200 of each: the
    # 220s come first, then the 230s, each in typed order (all the same code
    # point, so the order of the classes is what shows).
    var given = List[Int]()
    var want = List[Int]()
    given.append(0x78)
    want.append(0x78)
    for _ in range(200):
        given.append(0x301)
        given.append(0x323)
    for _ in range(200):
        want.append(0x323)
    for _ in range(200):
        want.append(0x301)
    _check(given, want, "a long run of two classes")


def test_hangul_arithmetic() raises:
    _check([0x1100, 0x1161], [0xAC00], "L+V")
    _check([0x1100, 0x1161, 0x11A8], [0xAC01], "L+V+T")
    _check([0xAC00, 0x11A8], [0xAC01], "LV+T")
    _check([0xAC00, 0x11A7], [0xAC00, 0x11A7], "LV + the T base")
    _check([0xAC01, 0x11A8], [0xAC01, 0x11A8], "LVT+T")
    _check([0x1100, 0x1100], [0x1100, 0x1100], "L+L")
    _check([0x1112, 0x1175], [0xD788], "the last L + the last V")
    _check([0x1113, 0x1161], [0x1113, 0x1161], "past the last L, + V")
    _check([0x1100, 0x1176], [0x1100, 0x1176], "L + past the last V")
    _check([0xAC00, 0x11C2], [0xAC1B], "LV + the last T")
    _check([0xAC00, 0x11C3], [0xAC00, 0x11C3], "LV + past the last T")
    _check([0xD7A4, 0x11A8], [0xD7A4, 0x11A8], "past the last syllable, + T")
    _check([0xAC00, 0x41], [0xAC00, 0x41], "LV then a letter")
    _check([0xD7A3], [0xD7A3], "the last syllable")


def test_compositions_beyond_letter_and_mark() raises:
    _check([0xB47, 0xB3E], [0xB4B], "two starters")
    _check([0x11099, 0x110BA], [0x1109A], "a supplementary pair")


def test_decompositions_that_do_not_recompose() raises:
    _check([0xF900], [0x8C48], "a singleton")
    _check([0x958], [0x915, 0x93C], "a composition exclusion")
    _check(
        [0xFDFA],
        [
            0x635, 0x644, 0x649, 0x20, 0x627, 0x644, 0x644, 0x647, 0x20,
            0x639, 0x644, 0x64A, 0x647, 0x20, 0x648, 0x633, 0x644, 0x645,
        ],
        "the longest expansion",
    )


def test_code_points_without_mappings() raises:
    _check([0x378, 0xE000], [0x378, 0xE000], "unassigned and private use")
    _check([0x61, 0x10FFFF], [0x61, 0x10FFFF], "U+10FFFF after a starter")
    _check([0x10FFFF, 0x301], [0x10FFFF, 0x301], "a mark after U+10FFFF")


def test_idempotent() raises:
    var once = nfkc(_text([0xFDFA, 0x212B, 0x71, 0x307, 0x323, 0xD55C, 0xFB01]))
    assert_equal(nfkc(once), once)


def main() raises:
    test_empty_and_ascii()
    test_text_before_the_first_starter()
    test_blocking()
    test_stable_order_of_one_class()
    test_hangul_arithmetic()
    test_compositions_beyond_letter_and_mark()
    test_decompositions_that_do_not_recompose()
    test_code_points_without_mappings()
    test_idempotent()
    print("test_nfkc_edges: OK")
