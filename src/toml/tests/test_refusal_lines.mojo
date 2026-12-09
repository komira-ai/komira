# =============================================================================
# toml/tests/test_refusal_lines.mojo — a duplicate key and a bad escape are
# refused with the line, the column and a message that names them.
# =============================================================================
#
# The two refusals a reader of a configuration file meets most. Each test
# holds the whole text of the error (`line L, column C: <message>`) by exact
# equality, so a wrong line, a wrong column or a message that drops the key or
# the escape fails it. Lines are counted across LF and CRLF line ends and
# inside multi-line strings; columns count characters, not bytes.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from toml import TomlError, TomlRefusal, parse_toml


def _refusal(text: String) raises -> TomlError:
    """The error `parse_toml` raises for `text`; fails if it accepts it."""
    try:
        _ = parse_toml(text.as_bytes())
    except e:
        return e^
    raise Error(String("accepted: ", text))


def test_duplicate_key_names_its_line_and_the_key() raises:
    var e = _refusal(
        'title = "a"\n\n[owner]\nname = "x"\n# a comment\nname = "y"\n'
    )
    assert_true(e.refusal == TomlRefusal.DUPLICATE_KEY)
    assert_equal(e.line, 6)
    assert_equal(e.column, 1)
    assert_equal(String(e), 'line 6, column 1: "name" is defined twice')


def test_duplicate_key_counts_crlf_lines_and_indentation() raises:
    var e = _refusal('a = 1\r\nb = 2\r\n\r\n    a = 3\r\n')
    assert_equal(String(e), 'line 4, column 5: "a" is defined twice')


def test_duplicate_dotted_key_names_every_part() raises:
    var e = _refusal('server.port = 1\nserver."host name" = "h"\nserver.port = 2\n')
    assert_equal(
        String(e), 'line 3, column 1: "server"."port" is defined twice'
    )


def test_duplicate_key_spelled_quoted_and_bare_is_one_key() raises:
    var e = _refusal("key = 1\n'key' = 2\n")
    assert_equal(String(e), 'line 2, column 1: "key" is defined twice')


def test_duplicate_key_inside_an_inline_table() raises:
    var e = _refusal('a = 1\npoint = { x = 1, y = 2, x = 3 }\n')
    assert_equal(String(e), 'line 2, column 25: "x" is defined twice')


def test_duplicate_table_header_names_its_line() raises:
    var e = _refusal('[a]\nx = 1\n[b]\n[a]\n')
    assert_equal(String(e), 'line 4, column 2: "a" is already defined')


def test_duplicate_key_with_special_characters_is_shown_escaped() raises:
    var e = _refusal('"q\\"b\\\\s\\u0001" = 1\n"q\\"b\\\\s\\u0001" = 2\n')
    assert_equal(
        String(e), 'line 2, column 1: "q\\"b\\\\s\\u0001" is defined twice'
    )
    # DEL is a control character too: shown as an escape, never raw.
    var d = _refusal('"\\u007f" = 1\n"\\u007f" = 2\n')
    assert_equal(String(d), 'line 2, column 1: "\\u007F" is defined twice')


def test_duplicate_key_column_counts_characters() raises:
    var e = _refusal('"é" = 1\n"ü" = { "é" = 1, "é" = 2 }\n')
    assert_equal(String(e), 'line 2, column 18: "é" is defined twice')


def test_bad_escape_names_its_line_and_the_escape() raises:
    var e = _refusal('a = 1\nb = "ok"\nc = "bad \\q here"\n')
    assert_true(e.refusal == TomlRefusal.BAD_ESCAPE)
    assert_equal(e.line, 3)
    assert_equal(e.column, 10)
    assert_equal(
        String(e),
        "line 3, column 10: the escape \\q is not defined by TOML 1.0.0",
    )


def test_bad_escape_inside_a_multi_line_string_counts_its_lines() raises:
    var e = _refusal('s = """\none\ntwo\n  three \\x41"""\n')
    assert_equal(
        String(e),
        "line 4, column 9: the escape \\x is not defined by TOML 1.0.0",
    )


def test_bad_escape_column_counts_characters() raises:
    var e = _refusal('k = "日本語 \\z"\n')
    assert_equal(
        String(e),
        "line 1, column 10: the escape \\z is not defined by TOML 1.0.0",
    )


def test_bad_escape_of_a_control_character_is_not_shown_raw() raises:
    var e = _refusal('k = "a\\\tb"\n')
    assert_equal(
        String(e), "line 1, column 7: the escape \\ is not defined by TOML 1.0.0"
    )
    # Nor half of a character that is not ASCII.
    var u = _refusal('k = "\\é"\n')
    assert_equal(
        String(u), "line 1, column 6: the escape \\ is not defined by TOML 1.0.0"
    )


def test_bad_unicode_escapes_name_the_escape() raises:
    assert_equal(
        String(_refusal('a = "\\uD800"\n')),
        "line 1, column 6: the escape \\uD800 is not a Unicode scalar value",
    )
    assert_equal(
        String(_refusal('a = "x\\U00110000"\n')),
        "line 1, column 7: the escape \\U00110000 is not a Unicode scalar value",
    )
    assert_equal(
        String(_refusal('a = "\\u12"\n')),
        "line 1, column 6: the escape \\u needs 4 hex digits",
    )
    assert_equal(
        String(_refusal('a = "\\u12g4"\n')),
        "line 1, column 6: the escape \\u needs 4 hex digits",
    )
    assert_equal(
        String(_refusal('a = "\\U0001F60"\n')),
        "line 1, column 6: the escape \\U needs 8 hex digits",
    )


def test_bad_escape_in_a_key_names_its_line() raises:
    var e = _refusal('a = 1\n"k\\ey" = 2\n')
    assert_equal(
        String(e), "line 2, column 3: the escape \\e is not defined by TOML 1.0.0"
    )


def test_backslash_then_text_in_a_multi_line_string() raises:
    var e = _refusal('a = """\nx \\  y"""\n')
    assert_equal(
        String(e),
        "line 2, column 3: a backslash followed by whitespace must end its line",
    )


def test_backslash_at_the_end_of_the_document_is_an_open_string() raises:
    var e = _refusal('a = "x\\')
    assert_true(e.refusal == TomlRefusal.UNTERMINATED_STRING)
    assert_equal(String(e), "line 1, column 5: the string is not closed")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
