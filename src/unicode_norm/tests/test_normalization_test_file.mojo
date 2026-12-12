# =============================================================================
# unicode_norm/tests/test_normalization_test_file.mojo -- NFKC against the
# Unicode 18.0.0 conformance file.
# =============================================================================
#
# NormalizationTest.txt of Unicode 18.0.0 (third_party/unicode, pinned by
# sha256 and size), the version of the Rust crate's tables, staged at
# unicode/NormalizationTest.txt. Each data line is five columns c1..c5, and
# UAX #15's conformance clause for NFKC is:
#
#   * test_every_line: c4 == nfkc(c1) == nfkc(c2) == nfkc(c3) == nfkc(c4)
#     == nfkc(c5) on every line of the six parts, byte for byte, and the file
#     read is the 18.0.0 one with all of its data lines;
#   * test_every_other_code_point_is_its_own_form: X == nfkc(X) for every
#     code point X (surrogates excepted, which no text holds) that part 1
#     does not list.
#
# Together they check every code point: the ones the file lists against its
# columns, every other one as its own form. They catch a wrong or missing
# decomposition, combining class or composite the file exercises, a
# decomposition that was not full, marks sorted unstably, a blocked mark
# composed, or a code point given a mapping it does not have.
# =============================================================================

from std.testing import assert_equal, assert_true

from unicode_norm import nfkc

comptime _FILE = "unicode/NormalizationTest.txt"
comptime _FIRST_LINE = "# NormalizationTest-18.0.0.txt"
# The data lines and the parts of the pinned 18.0.0 file (its sha256 fixes
# them): a parser that skipped lines or a part would read fewer.
comptime _DATA_LINES = 20171
comptime _PARTS = 6
comptime _MAX_CODE_POINT = 0x10FFFF
comptime _SURROGATE_FIRST = 0xD800
comptime _SURROGATE_LAST = 0xDFFF
# The failures a test names before it stops listing them.
comptime _NAMED_FAILURES = 20


def _utf8(cps: List[Int]) -> String:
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


def _hex_digit(b: UInt8) raises -> Int:
    var d = Int(b)
    if d >= 48 and d <= 57:
        return d - 48
    if d >= 65 and d <= 70:
        return d - 55
    raise Error("not an uppercase hexadecimal digit: " + String(d))


struct _Line(Copyable, Movable):
    """One data line: its five columns, each a list of code points."""

    var number: Int
    var part: Int
    var columns: List[List[Int]]

    def __init__(out self, number: Int, part: Int):
        self.number = number
        self.part = part
        self.columns = List[List[Int]]()


def _read_file() raises -> List[_Line]:
    """The data lines of the file, after checking its first line."""
    var doc: String
    with open(_FILE, "r") as f:
        doc = f.read()
    var b = doc.as_bytes()
    var n = len(b)
    var lines = List[_Line]()
    var part = -1
    var number = 0
    var at = 0
    while at < n:
        var end = at
        while end < n and b[end] != UInt8(ord("\n")):
            end += 1
        number += 1
        if number == 1:
            assert_equal(
                String(unsafe_from_utf8=b[at:end]), _FIRST_LINE, "first line"
            )
        if end > at and b[at] == UInt8(ord("@")):
            # `@PartN # title`
            part = _hex_digit(b[at + 5])
        elif end > at and b[at] != UInt8(ord("#")):
            var line = _Line(number, part)
            var column = List[Int]()
            var value = -1
            for i in range(at, end):
                var c = b[i]
                if c == UInt8(ord("#")):
                    break
                if c == UInt8(ord(";")) or c == UInt8(ord(" ")):
                    if value >= 0:
                        column.append(value)
                        value = -1
                    if c == UInt8(ord(";")):
                        line.columns.append(column^)
                        column = List[Int]()
                else:
                    value = (0 if value < 0 else value * 16) + _hex_digit(c)
            assert_equal(
                len(line.columns), 5, "columns of line " + String(number)
            )
            lines.append(line^)
        at = end + 1
    assert_equal(part, _PARTS - 1, "the last part")
    return lines^


def test_every_line() raises:
    var lines = _read_file()
    assert_equal(len(lines), _DATA_LINES, "data lines")
    var seen_parts = List[Bool](length=_PARTS, fill=False)
    var failures = 0
    var named = String("")
    for li in range(len(lines)):
        seen_parts[lines[li].part] = True
        var want = _utf8(lines[li].columns[3])
        for ci in range(5):
            var got = nfkc(_utf8(lines[li].columns[ci]))
            if got != want:
                failures += 1
                if failures <= _NAMED_FAILURES:
                    named += (
                        "\n  line "
                        + String(lines[li].number)
                        + " c"
                        + String(ci + 1)
                        + ": got "
                        + repr(got)
                        + ", want "
                        + repr(want)
                    )
    for p in range(_PARTS):
        assert_true(seen_parts[p], "part " + String(p) + " has data lines")
    assert_equal(failures, 0, "columns whose NFKC is not c4:" + named)


def test_every_other_code_point_is_its_own_form() raises:
    var lines = _read_file()
    var listed = List[Bool](length=_MAX_CODE_POINT + 1, fill=False)
    var part1 = 0
    for li in range(len(lines)):
        if lines[li].part == 1:
            var cp = lines[li].columns[0][0]
            if not listed[cp]:
                listed[cp] = True
                part1 += 1
    assert_true(part1 > 0, "part 1 lists code points")
    var failures = 0
    var checked = 0
    var named = String("")
    for cp in range(_MAX_CODE_POINT + 1):
        if (cp >= _SURROGATE_FIRST and cp <= _SURROGATE_LAST) or listed[cp]:
            continue
        var one = List[Int]()
        one.append(cp)
        var text = _utf8(one)
        checked += 1
        if nfkc(text) != text:
            failures += 1
            if failures <= _NAMED_FAILURES:
                named += "\n  " + hex(cp)
    # Every scalar value is either listed in part 1 or checked here.
    assert_equal(
        checked + part1,
        _MAX_CODE_POINT + 1 - (_SURROGATE_LAST - _SURROGATE_FIRST + 1),
        "code points checked",
    )
    assert_equal(
        failures, 0, "code points whose NFKC is not themselves:" + named
    )


def main() raises:
    test_every_line()
    test_every_other_code_point_is_its_own_form()
    print("test_normalization_test_file: OK")
