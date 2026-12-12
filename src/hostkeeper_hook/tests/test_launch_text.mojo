# Tests of how `LaunchUnits` reads the text `launchctl print` prints: which
# characters are whitespace (a line that starts with one after its tab is a
# level deeper) and how a number is read, both as the Rust crate reads them.

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from hostkeeper_hook.launch_units import _parse_magnitude, _starts_with_whitespace
from hostkeeper_hook.step import _debug_quoted


def test_whitespace_is_the_set_rusts_char_is_whitespace_has() raises:
    var spaces = List[String]()
    for cp in [
        0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000,
        0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000,
    ]:
        spaces.append(chr(cp) + "x")
    for text in spaces:
        assert_true(_starts_with_whitespace(text), _debug_quoted(text))
    var others = List[String]()
    for cp in [
        0x01, 0x08, 0x0E, 0x21, 0x84, 0x86, 0xE9, 0x1FFF, 0x200B, 0x2030,
        0x2F00, 0x1F600,
    ]:
        others.append(chr(cp) + " ")
    others.append("")
    for text in others:
        assert_false(_starts_with_whitespace(text), _debug_quoted(text))


def _magnitude(text: String, signed: Bool) -> String:
    var got = _parse_magnitude(text, signed)
    return String(got.value()) if got else String("none")


def test_a_number_is_read_as_rusts_parse_reads_it() raises:
    assert_equal(_magnitude("", True), "none")
    assert_equal(_magnitude("", False), "none")
    assert_equal(_magnitude("+", False), "none")
    assert_equal(_magnitude("-", True), "none")
    assert_equal(_magnitude("-5", False), "none")
    assert_equal(_magnitude("-5", True), "5")
    assert_equal(_magnitude("+7", False), "7")
    assert_equal(_magnitude("/", False), "none")
    assert_equal(_magnitude(":", False), "none")
    assert_equal(_magnitude("1x", True), "none")
    assert_equal(_magnitude("-9223372036854775808", True), "9223372036854775808")
    assert_equal(_magnitude("9223372036854775808", True), "none")
    assert_equal(_magnitude("9223372036854775807", True), "9223372036854775807")
    assert_equal(_magnitude("18446744073709551615", False), "18446744073709551615")
    assert_equal(_magnitude("18446744073709551616", False), "none")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
