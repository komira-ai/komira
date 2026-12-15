# =============================================================================
# plist/tests/test_xml_read.mojo — the XML form: its structure, each scalar's
# grammar, and every refusal by exact message.
# =============================================================================
#
# Holds what `read_plist_xml` reads as Rust's `plist` crate reads it (the
# root with and without `<plist>`, `<string>` as a key and `<key>` as a
# value, a key inserted twice, whitespace and entities in text, Unicode
# whitespace between elements, CDATA kept, each integer, real, date and data
# form) and what it refuses: elements and text where none may stand, a key
# with no value, each scalar's bad text, a date past 9999, what the `xml`
# reader refuses (an unknown entity, empty text), and nesting one past
# `MAX_NESTING`.
# =============================================================================

from std.math import isinf, isnan
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from plist import (
    MAX_NESTING,
    PlistError,
    PlistKind,
    PlistRefusal,
    PlistValue,
    read_plist,
    read_plist_xml,
)


comptime _HEAD = (
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    + '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"'
    + ' "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
)


def _read(text: String) raises -> PlistValue:
    return read_plist_xml(text.as_bytes())


def _in_plist(body: String) raises -> PlistValue:
    """The value of `<plist>body</plist>` after the Apple header."""
    return _read(String(_HEAD, '<plist version="1.0">', body, "</plist>\n"))


def _refusal(text: String) raises -> PlistError:
    try:
        _ = read_plist_xml(text.as_bytes())
    except e:
        return e^
    raise Error(String("read: ", text))


def _assert_refused(text: String, refusal: PlistRefusal, message: String) raises:
    var e = _refusal(text)
    assert_equal(String(e.refusal), String(refusal), text)
    assert_equal(e.message, message, text)


def _scalar_refused(
    element: String, text: String, refusal: PlistRefusal, message: String
) raises:
    _assert_refused(
        String("<plist><", element, ">", text, "</", element, "></plist>"),
        refusal,
        message,
    )


# =============================================================================
# Structure.
# =============================================================================


def test_the_root_may_be_plist_or_a_value() raises:
    assert_true(_in_plist("<true/>").as_bool())
    assert_equal(_read("<string>bare</string>").as_string(), "bare")
    assert_equal(len(_read("<dict/>")), 0)
    # The version attribute and whitespace around the value are not read.
    assert_equal(_read('<plist version="9">\n\t<integer>1</integer>\n</plist>').as_signed(), 1)


def test_plist_must_hold_exactly_one_value() raises:
    _assert_refused(
        "<plist></plist>",
        PlistRefusal.BAD_STRUCTURE,
        "the <plist> element holds 0 values, not one",
    )
    _assert_refused(
        '<plist version="1.0"/>',
        PlistRefusal.BAD_STRUCTURE,
        "the <plist> element holds 0 values, not one",
    )
    _assert_refused(
        "<plist><true/><false/></plist>",
        PlistRefusal.BAD_STRUCTURE,
        "the <plist> element holds 2 values, not one",
    )
    _assert_refused(
        "<plist>yes<true/></plist>",
        PlistRefusal.BAD_STRUCTURE,
        '<plist> holds the text "yes" where only elements belong',
    )


def test_a_dictionary_reads_key_and_value_pairs_in_order() raises:
    var d = _in_plist(
        "<dict><key>b</key><integer>1</integer>"
        "<string>a</string><key>as value</key>"
        "<key>b</key><false/></dict>"
    )
    var keys = d.keys()
    assert_equal(len(keys), 2)
    assert_equal(keys[0], "b")
    assert_equal(keys[1], "a")
    # The second `b` took the first one's place.
    assert_false(d.get("b").as_bool())
    # `<key>` read where a value belongs is a string.
    assert_equal(d.get("a").as_string(), "as value")


def test_a_dictionary_refuses_what_is_not_a_key_and_a_key_with_no_value() raises:
    _assert_refused(
        "<dict><true/><true/></dict>",
        PlistRefusal.BAD_STRUCTURE,
        "a <dict> holds <true> where a <key> belongs",
    )
    _assert_refused(
        "<dict><key>a</key><true/><key>lonely</key></dict>",
        PlistRefusal.BAD_STRUCTURE,
        'the key "lonely" has no value',
    )
    _assert_refused(
        "<dict><key>a</key><true/>x</dict>",
        PlistRefusal.BAD_STRUCTURE,
        '<dict> holds the text "x" where only elements belong',
    )


def test_an_array_holds_values_in_order() raises:
    var a = _in_plist(
        "<array>\n\t<string>one</string>\n\t<array/>\n\t<key>k</key>\n</array>"
    )
    assert_equal(len(a), 3)
    assert_equal(a.at(0).as_string(), "one")
    assert_true(a.at(1).kind() == PlistKind.ARRAY)
    assert_equal(a.at(2).as_string(), "k")
    _assert_refused(
        "<array>&#x41;</array>",
        PlistRefusal.BAD_STRUCTURE,
        '<array> holds the text "A" where only elements belong',
    )


def test_text_keeps_its_whitespace_and_decodes_its_entities() raises:
    assert_equal(
        _read("<string>  two  spaces\n</string>").as_string(), "  two  spaces\n"
    )
    assert_equal(
        _read("<string>&lt;&amp;&gt;&quot;&apos;&#65;&#x42;</string>").as_string(),
        "<&>\"'AB",
    )
    assert_equal(_read("<string/>").as_string(), "")
    assert_equal(_read("<key>k</key>").as_string(), "k")
    # A comment inside a string is not part of its text.
    assert_equal(_read("<string>a<!-- c -->b</string>").as_string(), "ab")


def test_unicode_whitespace_may_stand_between_elements() raises:
    # Every White_Space code point XML text can hold, as Rust's
    # `char::is_whitespace` reads them.
    var points: List[Int] = [
        0x09,
        0x0A,
        0x0D,
        0x20,
        0x85,
        0xA0,
        0x1680,
        0x2000,
        0x2005,
        0x200A,
        0x2028,
        0x2029,
        0x202F,
        0x205F,
        0x3000,
    ]
    var space = String()
    for i in range(len(points)):
        space += chr(points[i])
    var a = _in_plist(String("<array>", space, "<true/>", space, "</array>"))
    assert_equal(len(a), 1)
    assert_true(a.at(0).as_bool())
    # Next to them, code points that are not whitespace; the message shows
    # the ASCII control escaped.
    var others: List[Int] = [0x7F, 0x84, 0x1FFF, 0x200B, 0x3001]
    var shown: List[String] = [
        "\\u007F",
        chr(0x84),
        chr(0x1FFF),
        chr(0x200B),
        chr(0x3001),
    ]
    for i in range(len(others)):
        _assert_refused(
            String("<array> ", chr(others[i]), "<true/></array>"),
            PlistRefusal.BAD_STRUCTURE,
            String(
                '<array> holds the text " ',
                shown[i],
                '" where only elements belong',
            ),
        )


def test_cdata_is_part_of_the_text_of_its_element() raises:
    assert_equal(_read("<string>a<![CDATA[<b>]]>c</string>").as_string(), "a<b>c")
    assert_equal(_read("<integer>1<![CDATA[2]]></integer>").as_signed(), 12)


def test_an_element_inside_a_scalar_is_refused() raises:
    _assert_refused(
        "<string>a<b/></string>",
        PlistRefusal.BAD_STRUCTURE,
        "<string> holds the element <b>",
    )
    _assert_refused(
        "<true><false/></true>",
        PlistRefusal.BAD_STRUCTURE,
        "<true> holds the element <false>",
    )
    _assert_refused(
        "<false>no</false>",
        PlistRefusal.BAD_STRUCTURE,
        '<false> holds the text "no" where only elements belong',
    )
    assert_true(_read("<true> </true>").as_bool())


def test_an_element_that_is_no_plist_element_is_refused() raises:
    _assert_refused(
        "<plist><set/></plist>",
        PlistRefusal.BAD_STRUCTURE,
        "<set> is not a property list element here",
    )
    _assert_refused(
        "<array><plist><true/></plist></array>",
        PlistRefusal.BAD_STRUCTURE,
        "<plist> is not a property list element here",
    )


def test_what_the_xml_reader_refuses_is_not_xml() raises:
    var e = _refusal("<plist><dict></plist>")
    assert_equal(String(e.refusal), "NOT_XML")
    assert_true(e.message.startswith("xml: "), e.message)
    e = _refusal("")
    assert_equal(String(e.refusal), "NOT_XML")
    assert_true(e.message.startswith("xml: "), e.message)
    e = _refusal("<plist>&nbsp;</plist>")
    assert_equal(String(e.refusal), "NOT_XML")
    assert_true(e.message.startswith("xml: "), e.message)
    e = _refusal('<!DOCTYPE plist [<!ENTITY x "boom">]><plist>&x;</plist>')
    assert_equal(String(e.refusal), "NOT_XML")
    assert_true(e.message.startswith("xml: DTD refused"), e.message)
    var bad: List[UInt8] = [0x3C, 0x61, 0x3E, 0xFF, 0x3C, 0x2F, 0x61, 0x3E]
    try:
        _ = read_plist_xml(Span(bad))
        e = PlistError(PlistRefusal.NOT_XML, "read")
    except refused:
        e = refused^
    assert_equal(String(e.refusal), "NOT_XML")
    assert_true(e.message.startswith("xml: invalid UTF-8"), e.message)
    # Text that is neither binary nor XML (an ASCII OpenStep list) is
    # refused the same way by `read_plist`.
    try:
        _ = read_plist(String('{ a = "b"; }').as_bytes())
        e = PlistError(PlistRefusal.BAD_DATA, "read")
    except refused:
        e = refused^
    assert_equal(String(e.refusal), "NOT_XML")


def _nested_arrays(levels: Int) -> String:
    var text = String()
    for _ in range(levels):
        text += "<array>"
    for _ in range(levels):
        text += "</array>"
    return text^


def test_arrays_nest_up_to_the_bound() raises:
    var value = _in_plist(_nested_arrays(MAX_NESTING))
    var depth = 1
    while len(value) > 0:
        var inner = value.at(0).copy()
        value = inner^
        depth += 1
    assert_equal(depth, MAX_NESTING)
    _assert_refused(
        String("<plist>", _nested_arrays(MAX_NESTING + 1), "</plist>"),
        PlistRefusal.NESTING_TOO_DEEP,
        "arrays and dictionaries nest deeper than 128",
    )
    var dicts = String()
    for _ in range(MAX_NESTING + 1):
        dicts += "<dict><key>k</key>"
    dicts += "<true/>"
    for _ in range(MAX_NESTING + 1):
        dicts += "</dict>"
    _assert_refused(
        dicts,
        PlistRefusal.NESTING_TOO_DEEP,
        "arrays and dictionaries nest deeper than 128",
    )


# =============================================================================
# Integers.
# =============================================================================


def _integer(text: String) raises -> PlistValue:
    return _read(String("<integer>", text, "</integer>"))


def test_integers_read_in_each_form() raises:
    assert_equal(_integer("0").as_signed(), 0)
    assert_equal(_integer("+5").as_signed(), 5)
    assert_equal(_integer("-0").as_signed(), 0)
    assert_equal(_integer("007").as_signed(), 7)
    assert_equal(_integer("-9223372036854775808").as_signed(), Int64.MIN)
    assert_equal(_integer("9223372036854775807").as_signed(), Int64.MAX)
    assert_equal(
        _integer("9223372036854775808").as_unsigned(), UInt64(Int64.MAX) + 1
    )
    assert_equal(_integer("18446744073709551615").as_unsigned(), UInt64.MAX)
    assert_equal(_integer("0x1F").as_signed(), 31)
    assert_equal(_integer("0xff").as_signed(), 255)
    assert_equal(_integer("0xffffffffffffffff").as_unsigned(), UInt64.MAX)
    assert_equal(_integer("0x0000000000000001").as_signed(), 1)
    # The crate's grammar: every leading 0x trimmed, a `+`, any number of
    # leading zeros.
    assert_equal(_integer("0x0x5").as_signed(), 5)
    assert_equal(_integer("0x+ff").as_signed(), 255)
    assert_equal(_integer("0x00000000000000000001").as_signed(), 1)


def test_each_bad_integer_is_refused() raises:
    var bad: List[String] = [
        "",
        "+",
        "-",
        " 1",
        "1 ",
        "12a",
        "1.0",
        "18446744073709551616",
        "99999999999999999999",
        "-9223372036854775809",
        "0x",
        "0x+",
        "0x0x",
        "0x++1",
        "0x0xg",
        "0X1F",
        "0xg",
        "0x-1",
        "0x10000000000000000",
    ]
    for i in range(len(bad)):
        _scalar_refused(
            "integer",
            bad[i],
            PlistRefusal.BAD_INTEGER,
            String(
                'the integer "',
                bad[i],
                '" is not a 64-bit decimal or 0x hexadecimal',
            ),
        )


# =============================================================================
# Reals.
# =============================================================================


def _real(text: String) raises -> Float64:
    return _read(String("<real>", text, "</real>")).as_real()


def test_reals_read_in_each_form() raises:
    assert_equal(_real("0.5"), 0.5)
    assert_equal(_real("1."), 1.0)
    assert_equal(_real(".25"), 0.25)
    assert_equal(_real("-2.25"), -2.25)
    assert_equal(_real("+3"), 3.0)
    assert_equal(_real("1e5"), 100000.0)
    assert_equal(_real("1.5E-1"), 0.15)
    assert_equal(_real("2e+2"), 200.0)
    assert_equal(_real("0.1"), 0.1)
    assert_equal(_real("1e300"), 1e300)
    assert_equal(_real("1e-400"), 0.0)
    assert_true(isinf(_real("inf")) and _real("inf") > 0)
    assert_true(isinf(_real("-Infinity")) and _real("-Infinity") < 0)
    assert_true(isinf(_real("+INF")))
    assert_true(isnan(_real("NaN")))
    assert_true(isnan(_real("-nan")))
    # Past the largest double, an infinity of its sign.
    assert_true(isinf(_real("1e400")) and _real("1e400") > 0)
    assert_true(isinf(_real("-1e400")) and _real("-1e400") < 0)


def test_each_bad_real_is_refused() raises:
    var bad: List[String] = [
        "",
        ".",
        "-",
        "e5",
        "1e",
        "1e+",
        "1.5x",
        " 1",
        "1 ",
        "1..2",
        "1e5x",
        "1e5-",
        "infinit",
        "nan1",
        "0x10",
    ]
    for i in range(len(bad)):
        _scalar_refused(
            "real",
            bad[i],
            PlistRefusal.BAD_REAL,
            String('the real "', bad[i], '" is not a decimal number'),
        )


# =============================================================================
# Dates.
# =============================================================================


def _date(text: String) raises -> String:
    return String(_read(String("<date>", text, "</date>")).as_date())


def test_dates_read_in_each_form() raises:
    assert_equal(_date("2026-09-01T12:30:45Z"), "2026-09-01T12:30:45Z")
    assert_equal(_date("2026-09-01t12:30:45z"), "2026-09-01T12:30:45Z")
    assert_equal(_date("2026-09-01T12:30:45.250Z"), "2026-09-01T12:30:45.25Z")
    assert_equal(
        _date("2026-09-01T12:30:45.1234567891Z"),
        "2026-09-01T12:30:45.123456789Z",
    )
    # The offset is applied; the instant is kept.
    assert_equal(_date("2026-09-01T12:30:45+02:00"), "2026-09-01T10:30:45Z")
    assert_equal(_date("2026-09-01T00:30:00-01:30"), "2026-09-01T02:00:00Z")
    assert_equal(_date("2028-02-29T00:00:00Z"), "2028-02-29T00:00:00Z")
    assert_equal(_date("2026-06-30T00:00:00Z"), "2026-06-30T00:00:00Z")
    assert_equal(_date("2026-11-30T00:00:00Z"), "2026-11-30T00:00:00Z")
    assert_equal(_date("2026-09-01T12:30:45.5+02:00"), "2026-09-01T10:30:45.5Z")
    assert_equal(_date("2026-09-01T12:30:45.5-02:00"), "2026-09-01T14:30:45.5Z")
    assert_equal(_date("2400-02-29T23:59:59Z"), "2400-02-29T23:59:59Z")
    assert_equal(_date("0000-01-01T00:00:00Z"), "0000-01-01T00:00:00Z")
    assert_equal(_date("9999-12-31T23:59:59+23:59"), "9999-12-31T00:00:59Z")
    assert_equal(_date("0000-01-01T00:00:00+01:00"), "-0001-12-31T23:00:00Z")


def test_each_bad_date_is_refused() raises:
    var malformed: List[String] = [
        "",
        "2026-09-01",
        "2026-09-01T12:30:45",
        "2026-09-01 12:30:45Z",
        "2026/09/01T12:30:45Z",
        "26-09-01T12:30:45Z",
        "2026-9-01T12:30:45Z",
        "2026-09-01T12:30Z",
        "2026-09-01T12-30-45Z",
        "2026-09-01T12:30:45.Z",
        "2026-09-01T12:30:45ZZ",
        "2026-09-01T12:30:45X",
        "2026-09-01T12:30:45.5",
        "2026-09-01T12:30:45.5X",
        "2026-09-01T12:30:45+0200",
        "2026-09-01T12:30:45+02",
        "2026-09-01T12:30:45+02:0",
        "2026-09-01T1a:30:45Z",
    ]
    for i in range(len(malformed)):
        _scalar_refused(
            "date",
            malformed[i],
            PlistRefusal.BAD_DATE,
            String(
                'the date "',
                malformed[i],
                '" is not an RFC 3339 date and time',
            ),
        )
    var no_day: List[String] = [
        "2027-02-29T00:00:00Z",
        "2100-02-29T00:00:00Z",
        "2026-04-31T00:00:00Z",
        "2026-06-31T00:00:00Z",
        "2026-09-31T00:00:00Z",
        "2026-11-31T00:00:00Z",
        "2026-13-01T00:00:00Z",
        "2026-00-01T00:00:00Z",
        "2026-01-00T00:00:00Z",
        "2026-01-32T00:00:00Z",
    ]
    for i in range(len(no_day)):
        _scalar_refused(
            "date",
            no_day[i],
            PlistRefusal.BAD_DATE,
            String('the date "', no_day[i], '" names a day that does not exist'),
        )
    var no_time: List[String] = [
        "2026-09-01T24:00:00Z",
        "2026-09-01T23:60:00Z",
        "2026-09-01T23:59:60Z",
    ]
    for i in range(len(no_time)):
        _scalar_refused(
            "date",
            no_time[i],
            PlistRefusal.BAD_DATE,
            String(
                'the date "', no_time[i], '" names a time that does not exist'
            ),
        )
    # The crate panics on these; they lie past 9999-12-31T23:59:59Z.
    var too_late: List[String] = [
        "9999-12-31T23:59:59-00:01",
        "9999-12-31T23:59:59.5-23:59",
    ]
    for i in range(len(too_late)):
        _scalar_refused(
            "date",
            too_late[i],
            PlistRefusal.BAD_DATE,
            String(
                'the date "',
                too_late[i],
                '" names an instant after the year 9999',
            ),
        )
    var no_offset: List[String] = [
        "2026-09-01T00:00:00+24:00",
        "2026-09-01T00:00:00-23:60",
    ]
    for i in range(len(no_offset)):
        _scalar_refused(
            "date",
            no_offset[i],
            PlistRefusal.BAD_DATE,
            String(
                'the date "',
                no_offset[i],
                '" names an offset that does not exist',
            ),
        )


# =============================================================================
# Data.
# =============================================================================


def test_data_reads_with_its_whitespace_removed() raises:
    var data = _read("<data>\n\tAAH+\n\t/w==\n</data>").as_data()
    assert_equal(len(data), 4)
    assert_equal(data[0], 0x00)
    assert_equal(data[2], 0xFE)
    assert_equal(data[3], 0xFF)
    assert_equal(len(_read("<data> \n\t </data>").as_data()), 0)
    assert_equal(len(_read("<data/>").as_data()), 0)


def test_each_bad_data_is_refused() raises:
    var bad: List[String] = ["AAH", "AAH+/w=", "A===", "AA*=", "AB=="]
    for i in range(len(bad)):
        _scalar_refused(
            "data",
            bad[i],
            PlistRefusal.BAD_DATA,
            String('the data "', bad[i], '" is not padded base64'),
        )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
