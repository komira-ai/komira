# =============================================================================
# toml/tests/test_write_strings.mojo — how `write_toml` quotes each string
# and each key.
# =============================================================================
#
# The expected texts are what Rust's `toml_writer` 1.1.3 (the writer of the
# `toml` crate 1.1.8) writes. A string value takes the first form that fits
# it: a basic string with nothing to escape but tabs, a literal string, a
# multi-line basic string with no backslash and runs of at most two `"`, a
# multi-line literal string with runs of at most two `'`; else an escaped
# basic string, multi-line when it holds a line feed. A form with a line feed
# starts on the line after its opening quotes. A key is bare when it is made
# of `A-Z a-z 0-9 - _`, else `"..."` with nothing to escape but tabs, else
# `'...'`, else an escaped basic string.
#
# Holds each form, and each escape, by the exact text of a one-key document,
# and that each document reads back to the same key and string.
# =============================================================================

from std.testing import TestSuite, assert_equal

from toml import TomlKind, TomlValue, parse_toml, write_toml


def _written(key: String, value: String) raises -> String:
    var doc = TomlValue(TomlKind.TABLE)
    doc.set(key, TomlValue(string=value))
    return write_toml(doc)


def _check(key: String, value: String, want: String) raises:
    """`{key: value}` is written as `want`, which reads back to it."""
    var text = _written(key, value)
    assert_equal(text, want)
    var back = parse_toml(text.as_bytes())
    var keys = back.keys()
    assert_equal(len(keys), 1, want)
    assert_equal(keys[0], key, want)
    assert_equal(back.get(key).as_string(), value, want)


def _value(value: String, want: String) raises:
    """`s = <want>` is the line of the value `value`."""
    _check("s", value, String("s = ", want, "\n"))


def _key(key: String, want: String) raises:
    """`<want> = ""` is the line of the key `key`."""
    _check(key, "", String(want, ' = ""\n'))


def test_a_string_with_nothing_to_escape_is_a_basic_string() raises:
    _value("plain text é", '"plain text é"')
    _value("", '""')
    _value("it's", "\"it's\"")


def test_a_tab_in_a_basic_string_is_escaped() raises:
    _value("a\tb", '"a\\tb"')


def test_a_backslash_or_a_quote_makes_a_literal_string() raises:
    _value("C:\\path", "'C:\\path'")
    _value('say "hi"', "'say \"hi\"'")


def test_both_quotes_make_a_multi_line_basic_string_on_one_line() raises:
    _value("it's \"x\"", "\"\"\"it's \"x\"\"\"\"")
    _value("a\"\"b's", "\"\"\"a\"\"b's\"\"\"")


def test_a_line_feed_makes_a_multi_line_basic_string_from_the_next_line() raises:
    _value("line one\nline two\n", '"""\nline one\nline two\n"""')
    _value('"x"\n', '"""\n"x"\n"""')


def test_three_quotes_or_a_backslash_with_a_quote_make_a_literal_block() raises:
    _value("a\"\"\"b's", "'''a\"\"\"b's'''")
    _value("it's C:\\x", "'''it's C:\\x'''")
    _value("a\\b\nc", "'''\na\\b\nc'''")


def test_a_control_character_makes_an_escaped_basic_string() raises:
    _value(String("bell", chr(7)), '"bell\\u0007"')
    _value(chr(0x7F), '"\\u007F"')
    _value(chr(0x1B), '"\\u001B"')
    _value(
        String(chr(8), chr(0x0C), chr(0x0D), '"', "\\", "\t"),
        '"\\b\\f\\r\\"\\\\\\t"',
    )


def test_an_escaped_string_with_a_line_feed_is_multi_line() raises:
    _value("x\\'''\n", "\"\"\"\nx\\\\'''\n\"\"\"")
    _value(
        String("a", chr(0x0D), "\nb\"\"\"\"c"),
        "\"\"\"\na\\r\nb\"\"\\\"\"c\"\"\"",
    )


def test_a_key_of_letters_digits_dashes_and_underscores_is_bare() raises:
    _key("bare-Key_09", "bare-Key_09")


def test_any_other_key_is_quoted_in_the_first_form_that_fits() raises:
    _key("", '""')
    _key("a b", '"a b"')
    _key("a.b", '"a.b"')
    _key("é", '"é"')
    _key("a\tb", '"a\\tb"')
    _key('say "hi"', "'say \"hi\"'")
    _key("C:\\x", "'C:\\x'")
    _key("it's \"x\"", "\"it's \\\"x\\\"\"")
    _key("a\nb", '"a\\nb"')
    _key(String("bell", chr(7)), '"bell\\u0007"')


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
