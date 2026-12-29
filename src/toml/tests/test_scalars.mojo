# =============================================================================
# toml/tests/test_scalars.mojo — the edges of numbers, dates, text and
# control characters, with the exact text of each refusal.
# =============================================================================
#
# Holds that integers are read at the ends of the 64-bit range in every base
# and refused one past them; that each malformed number is refused with the
# reason it gives; that each field of a date, a time and an offset is refused
# just past its range and on a non-digit; that UTF-8 is read at each length
# boundary of RFC 3629 and refused on each ill-formed form at the first byte
# of the bad sequence; that control characters are refused in strings,
# comments and between tokens with the character named; and that a
# byte-order mark is not taken for whitespace.
# =============================================================================

from std.math import inf
from std.testing import TestSuite, assert_equal, assert_true

from toml import TomlError, TomlRefusal, TomlValue, parse_toml


def _value(text: String) raises -> TomlValue:
    return parse_toml(String("v = ", text, "\n").as_bytes()).get("v").copy()


def _refusal_bytes(bytes: List[UInt8]) raises -> TomlError:
    try:
        _ = parse_toml(Span(bytes))
    except e:
        return e^
    raise Error("accepted")


def _refusal(text: String) raises -> TomlError:
    var b = List[UInt8]()
    b.extend(text.as_bytes())
    return _refusal_bytes(b)


def _repeat(text: String, n: Int) -> String:
    var out = String()
    for _ in range(n):
        out += text
    return out


def _with(head: String, byte: Int, tail: String) -> List[UInt8]:
    """The bytes of `head`, one byte, then the bytes of `tail`."""
    var b = List[UInt8]()
    b.extend(head.as_bytes())
    b.append(UInt8(byte))
    b.extend(tail.as_bytes())
    return b^


def _value_refusal(text: String) raises -> String:
    """The text of the refusal of `v = <text>`."""
    return String(_refusal(String("v = ", text, "\n")))


def test_integers_at_the_ends_of_the_range_in_every_base() raises:
    var max = Int64(9223372036854775807)
    assert_equal(_value("9223372036854775807").as_int(), max)
    assert_equal(_value("-9223372036854775808").as_int(), -max - 1)
    assert_equal(_value("0x7fff_ffff_ffff_ffff").as_int(), max)
    assert_equal(_value("0o777777777777777777777").as_int(), max)
    assert_equal(_value("0b" + _repeat("1", 63)).as_int(), max)
    assert_equal(_value("-0").as_int(), 0)
    assert_equal(_value("0xff").as_int(), 255)
    # Ten digits, the length of a date, are still an integer.
    assert_equal(_value("1234567890").as_int(), 1234567890)
    assert_equal(_value("0o17").as_int(), 15)
    assert_equal(
        _value_refusal("0o1000000000000000000000"),
        "line 1, column 5: `0o1000000000000000000000` does not fit a 64-bit"
        + " signed integer",
    )
    assert_equal(
        _value_refusal("0b1" + _repeat("0", 63)),
        String(
            "line 1, column 5: `0b1",
            _repeat("0", 63),
            "` does not fit a 64-bit signed integer",
        ),
    )
    assert_equal(
        _value_refusal("99999999999999999999"),
        "line 1, column 5: `99999999999999999999` does not fit a 64-bit signed"
        + " integer",
    )


def test_each_malformed_number_says_why() raises:
    var cases: List[String] = [
        "012",
        "a leading zero is not allowed",
        "1__0",
        "an underscore must stand between two digits",
        "_",
        "",
        "+",
        "digits are missing",
        "0x",
        "digits are missing",
        "-0x1",
        "a hex, octal or binary integer has no sign",
        "0o9",
        "a digit is not valid in base 8",
        "0xg",
        "a digit is not valid in base 16",
        "1.5_",
        "an underscore must stand between two digits",
        "00.5",
        "a leading zero is not allowed",
        "1e+",
        "digits are missing",
        "1.2.3",
        "a digit is not valid in base 10",
        "+1x",
        "a digit is not valid in base 10",
    ]
    for i in range(0, len(cases), 2):
        var text = cases[i]
        var why = cases[i + 1]
        if why == "":
            continue
        assert_equal(
            _value_refusal(text),
            String("line 1, column 5: `", text, "` is not a valid number: ", why),
        )
    assert_equal(
        _value_refusal("_1"), "line 1, column 5: expected a value, found `_1`"
    )
    assert_equal(_value_refusal("$"), "line 1, column 5: expected a value")


def test_floats_read_their_forms() raises:
    assert_equal(_value("1e2").as_float(), 100.0)
    assert_equal(_value("1E-2").as_float(), 0.01)
    assert_equal(_value("-1.5E-1").as_float(), -0.15)
    assert_equal(_value("+0.25").as_float(), 0.25)
    assert_equal(_value("1_000.000_1").as_float(), 1000.0001)
    assert_true(_value("-inf").as_float() < 0)
    # Correctly rounded whatever the number of digits.
    assert_equal(
        _value("0." + _repeat("0", 79) + "1").as_float(), 1e-80
    )
    assert_equal(
        _value("3.14159265358979323846264338327950288419716939937510582097494459").as_float(),
        3.141592653589793,
    )
    assert_equal(_value("9007199254740993.0").as_float(), 9007199254740992.0)
    assert_equal(_value("9007199254740995.0").as_float(), 9007199254740996.0)
    assert_equal(_value("4.9e-324").as_float(), 5e-324)
    assert_equal(_value("1e-400").as_float(), 0.0)
    # Past the largest double: an infinity of the value's sign.
    assert_true(_value("1e400").as_float() == inf[DType.float64]())
    assert_true(_value("-1_0e4_00").as_float() == -inf[DType.float64]())
    assert_true(_value("+inf").as_float() > 0)


def test_each_date_and_time_field_is_refused_past_its_range() raises:
    var bad: List[String] = [
        "2027-00-10",
        "2027-12-32",
        "2027-06-31",
        "2027-09-31",
        "2027-11-31",
        "2029-02-29",
        "2100-02-29",
        "0a:00:00",
        "00:0a:00",
        "00:00:0a",
        "00:60:00",
        "2027-01-01T00:00:00+0a:00",
        "2027-01-01T00:00:00+00:0a",
        "2027-01-01T00:00:00+00:60",
        "2027-01-01T00:00:00-24:00",
        "2027-01-01T00:00:00Zz",
        "2027-01-01T00:00:00+01:00:00",
        "2027-01-01T00:00:00+01-00",
        "2027-01-01T",
        "2027-01-01T00:00:00.5x",
        "00:00:00.",
        "00-00:00",
        "00:00-00",
        "2027-01-01T00",
        "1-2",
    ]
    for i in range(len(bad)):
        var e = _refusal(String("v = ", bad[i], "\n"))
        assert_true(e.refusal == TomlRefusal.BAD_DATETIME, bad[i])
        assert_equal(
            String(e),
            String("line 1, column 5: `", bad[i], "` is not a valid date or time"),
        )
    var leap: List[String] = ["2028-02-29", "2032-02-29", "2400-02-29"]
    for i in range(len(leap)):
        assert_equal(String(_value(leap[i]).as_datetime()), leap[i])


def test_a_date_then_a_space_then_no_time_ends_at_the_date() raises:
    # `2027-01-01 x`: the space and what follows are not a time.
    assert_equal(
        String(_refusal("v = 2027-01-01 x\n")),
        "line 1, column 16: expected the end of the line after a key/value"
        + " pair or a table header",
    )
    assert_equal(String(_value("2027-01-01 ").as_datetime()), "2027-01-01")
    assert_equal(String(_value("2027-01-01 # c").as_datetime()), "2027-01-01")
    var not_times: List[String] = ["v = 2027-01-01 1x\n", "v = 2027-01-01 12x\n"]
    for i in range(len(not_times)):
        assert_equal(
            String(_refusal(not_times[i])),
            "line 1, column 16: expected the end of the line after a key/value"
            + " pair or a table header",
        )


def _quoted(middle: List[UInt8]) -> List[UInt8]:
    """`v = "<middle>"` and a line feed."""
    var b = List[UInt8]()
    b.extend("v = \"".as_bytes())
    b.extend(Span(middle))
    b.extend("\"\n".as_bytes())
    return b^


def _bytes(*values: Int) -> List[UInt8]:
    var b = List[UInt8]()
    for v in values:
        b.append(UInt8(v))
    return b^


def test_utf8_is_read_at_each_length_boundary() raises:
    var good = List[List[UInt8]]()
    good.append(_bytes(0xC2, 0x80))
    good.append(_bytes(0xDF, 0xBF))
    good.append(_bytes(0xE0, 0xA0, 0x80))
    good.append(_bytes(0xED, 0x9F, 0xBF))
    good.append(_bytes(0xEE, 0x80, 0x80))
    good.append(_bytes(0xEF, 0xBF, 0xBF))
    good.append(_bytes(0xF0, 0x90, 0x80, 0x80))
    good.append(_bytes(0xF3, 0xBF, 0xBF, 0xBF))
    good.append(_bytes(0xF4, 0x8F, 0xBF, 0xBF))
    for i in range(len(good)):
        var doc = parse_toml(Span(_quoted(good[i])))
        var text = doc.get("v").as_string()
        assert_equal(len(text.as_bytes()), len(good[i]))


def test_ill_formed_utf8_is_refused_at_the_first_byte_of_the_sequence() raises:
    var bad = List[List[UInt8]]()
    bad.append(_bytes(0x80))  # a stray continuation byte
    bad.append(_bytes(0xC1, 0xBF))  # overlong
    bad.append(_bytes(0xC2, 0x7F))  # a second byte that is not a continuation
    bad.append(_bytes(0xE0, 0x9F, 0xBF))  # overlong
    bad.append(_bytes(0xED, 0xA0, 0x80))  # a surrogate
    bad.append(_bytes(0xE2, 0x82, 0x41))  # a third byte that is not one
    bad.append(_bytes(0xF0, 0x8F, 0xBF, 0xBF))  # overlong
    bad.append(_bytes(0xF4, 0x90, 0x80, 0x80))  # above U+10FFFF
    bad.append(_bytes(0xF0, 0x90, 0x80, 0x41))  # a fourth byte that is not one
    bad.append(_bytes(0xF5, 0x80, 0x80, 0x80))  # no such lead byte
    bad.append(_bytes(0xFF))
    for i in range(len(bad)):
        var middle = _bytes(0xC3, 0xA9)  # é, one character before the fault
        middle.extend(Span(bad[i]))
        var e = _refusal_bytes(_quoted(middle))
        assert_true(e.refusal == TomlRefusal.NOT_UTF8)
        assert_equal(
            String(e), "line 1, column 7: the document is not valid UTF-8"
        )
    var cut = _bytes(0x23, 0x20, 0xF0, 0x90, 0x80)  # `# ` and a cut sequence
    assert_equal(
        String(_refusal_bytes(cut)),
        "line 1, column 3: the document is not valid UTF-8",
    )


def test_control_characters_are_named_where_they_stand() raises:
    assert_equal(
        String(_refusal_bytes(_with('v = "a', 0x01, '"\n'))),
        "line 1, column 7: the control character U+0001 is not allowed here",
    )
    assert_equal(
        String(_refusal_bytes(_with("v = 'a", 0x1F, "'\n"))),
        "line 1, column 7: the control character U+001F is not allowed here",
    )
    assert_equal(
        String(_refusal_bytes(_with("v = '''\n", 0x7F, "'''\n"))),
        "line 2, column 1: the control character U+007F is not allowed here",
    )
    assert_equal(
        String(_refusal_bytes(_with("v = 1 # a", 0x0B, "b\n"))),
        "line 1, column 10: the control character U+000B is not allowed here",
    )
    var cr = "line 1, column 6: a carriage return (U+000D) not followed by a line feed"
    assert_equal(String(_refusal("v = 1\r")), cr)
    assert_equal(String(_refusal('v = "\r"\n')), cr)
    assert_equal(String(_refusal("v = '\r\n'")), "line 1, column 5: the string is not closed")
    assert_equal(
        String(_refusal("# x\ry\n")),
        "line 1, column 4: a carriage return (U+000D) not followed by a line feed",
    )
    assert_equal(
        String(_refusal('v = """\\ \rx"""\n')),
        "line 1, column 10: a carriage return (U+000D) not followed by a line feed",
    )
    assert_equal(
        String(_refusal("v = [1,\r2]\n")),
        "line 1, column 8: a carriage return (U+000D) not followed by a line feed",
    )


def test_strings_read_line_ends_and_escapes_in_each_form() raises:
    assert_equal(_value('"""\r\na\r\nb"""').as_string(), "a\nb")
    assert_equal(_value("'''\r\na\r\nb'''").as_string(), "a\nb")
    assert_equal(_value('"""a\\\r\n  \r\n  b"""').as_string(), "ab")
    assert_equal(_value('"""a \\\t\nb"""').as_string(), "a b")
    assert_equal(_value('"""a""""').as_string(), 'a"')
    assert_equal(_value("'''a'''''").as_string(), "a''")
    assert_equal(_value('"""a""b"""').as_string(), 'a""b')
    assert_equal(_value("'a\\b'").as_string(), "a\\b")
    assert_equal(_value('"\\u00e9\\U0001f600"').as_string(), "é😀")
    var max_bmp = _bytes(0xEF, 0xBF, 0xBF, 0xEF, 0xBF, 0xBF)
    assert_equal(
        _value('"\\uFFFF\\uffff"').as_string(),
        String(unsafe_from_utf8=Span(max_bmp)),
    )


def test_a_byte_order_mark_is_not_whitespace() raises:
    var b = _bytes(0xEF, 0xBB, 0xBF)
    b.extend("v = 1\n".as_bytes())
    assert_equal(
        String(_refusal_bytes(b)), "line 1, column 1: expected a key"
    )


def test_a_multi_line_string_is_not_a_key() raises:
    assert_equal(
        String(_refusal("'''k''' = 1\n")),
        "line 1, column 1: a multi-line string cannot be a key",
    )
    assert_equal(
        String(_refusal('[a."""b"""]\n')),
        "line 1, column 4: a multi-line string cannot be a key",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
