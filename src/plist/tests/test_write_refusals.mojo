# =============================================================================
# plist/tests/test_write_refusals.mojo — the writer's escaping, its layout of
# the cases the goldens leave out, and each refusal by exact message.
# =============================================================================
#
# Holds each of the five markup characters escaped and the text read back
# whole; each control character refused, the C1 range included, and the
# characters next to them written; the kinds the writer does not write
# refused wherever they stand; empty collections and a top value that is
# not a dictionary laid out as hostkeeper's writer lays them out; nesting at
# `MAX_NESTING` written and read back, one past it refused.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from plist import (
    MAX_NESTING,
    PlistDate,
    PlistError,
    PlistKind,
    PlistRefusal,
    PlistValue,
    read_plist,
    write_plist_xml,
)


comptime _HEAD = (
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    + '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"'
    + ' "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
    + '<plist version="1.0">\n'
)


def _refusal(value: PlistValue) raises -> PlistError:
    try:
        _ = write_plist_xml(value)
    except e:
        return e^
    raise Error("written")


def _assert_refused(
    value: PlistValue, refusal: PlistRefusal, message: String
) raises:
    var e = _refusal(value)
    assert_equal(String(e.refusal), String(refusal))
    assert_equal(e.message, message)


def _in_dict(key: String, var value: PlistValue) raises -> PlistValue:
    var d = PlistValue(PlistKind.DICTIONARY)
    d.insert(key, value^)
    return d^


def test_the_five_markup_characters_are_escaped() raises:
    var text = String("a&b<c>d\"e'f")
    var value = _in_dict(text, PlistValue(string=text))
    var written = write_plist_xml(value)
    assert_equal(
        written,
        String(
            _HEAD,
            "<dict>\n",
            "\t<key>a&amp;b&lt;c&gt;d&quot;e&apos;f</key>\n",
            "\t<string>a&amp;b&lt;c&gt;d&quot;e&apos;f</string>\n",
            "</dict>\n</plist>\n",
        ),
    )
    assert_true(read_plist(written.as_bytes()) == value)


def test_text_beyond_ascii_is_written_as_it_is() raises:
    var text = String("naïve ✓ 🍎 ", chr(0xA0))
    assert_equal(
        write_plist_xml(PlistValue(string=text)),
        String(_HEAD, "<string>", text, "</string>\n</plist>\n"),
    )


def test_each_control_character_is_refused() raises:
    # U+0000 to U+001F, U+007F, U+0080 to U+009F: each end and one inside.
    var controls: List[Int] = [0x00, 0x09, 0x0A, 0x0D, 0x1F, 0x7F, 0x80, 0x85, 0x9F]
    for i in range(len(controls)):
        var text = String("a", chr(controls[i]), "b")
        _assert_refused(
            PlistValue(string=text),
            PlistRefusal.CONTROL_CHARACTER,
            String("the text ", _shown(text), " holds a control character"),
        )
        # In a key as in a value.
        _assert_refused(
            _in_dict(text, PlistValue(boolean=True)),
            PlistRefusal.CONTROL_CHARACTER,
            String("the text ", _shown(text), " holds a control character"),
        )


def test_a_refused_text_is_quoted_whole_in_the_message() raises:
    # A quote and a backslash are escaped so the message shows the text on
    # one line and whole.
    _assert_refused(
        PlistValue(string=String('say "a\\b"', chr(0x1B))),
        PlistRefusal.CONTROL_CHARACTER,
        'the text "say \\"a\\\\b\\"\\u001B" holds a control character',
    )


def _shown(text: String) -> String:
    """`text` quoted as the writer's messages quote it for the texts these
    tests refuse, which hold no `"` and no `\\`: each ASCII control
    character as `\\u00XX`, other bytes kept."""
    var hex = String("0123456789ABCDEF")
    var digits = hex.as_bytes()
    var escape = String("\\u00")
    var out: List[UInt8] = [0x22]
    for b in text.as_bytes():
        if b < 0x20 or b == 0x7F:
            for c in escape.as_bytes():
                out.append(c)
            out.append(digits[Int(b >> 4)])
            out.append(digits[Int(b & 0x0F)])
        else:
            out.append(b)
    out.append(0x22)
    return String(unsafe_from_utf8=Span(out))


def test_the_characters_next_to_the_controls_are_written() raises:
    # A space, a tilde and U+00A0 border the three control ranges.
    var text = String(" ~", chr(0xA0))
    assert_equal(
        write_plist_xml(PlistValue(string=text)),
        String(_HEAD, "<string>", text, "</string>\n</plist>\n"),
    )


def test_each_kind_the_writer_does_not_write_is_refused() raises:
    var kinds = List[PlistValue]()
    kinds.append(PlistValue(integer=1))
    kinds.append(PlistValue(real=1.5))
    kinds.append(PlistValue(date=PlistDate(unix_seconds=0)))
    kinds.append(PlistValue(data=List[UInt8]()))
    kinds.append(PlistValue(uid=1))
    var names: List[String] = ["integer", "real", "date", "data", "uid"]
    for i in range(len(kinds)):
        var message = String("the XML writer writes no ", names[i])
        _assert_refused(kinds[i], PlistRefusal.WRONG_KIND, message)
        # Deep inside a dictionary and an array too.
        var array = PlistValue(PlistKind.ARRAY)
        array.append(PlistValue(string="first"))
        array.append(kinds[i].copy())
        _assert_refused(
            _in_dict("k", array^), PlistRefusal.WRONG_KIND, message
        )


def test_empty_collections_and_scalar_tops_are_laid_out() raises:
    assert_equal(
        write_plist_xml(PlistValue(PlistKind.DICTIONARY)),
        String(_HEAD, "<dict>\n</dict>\n</plist>\n"),
    )
    var array = PlistValue(PlistKind.ARRAY)
    array.append(PlistValue(PlistKind.ARRAY))
    array.append(PlistValue(boolean=False))
    array.append(PlistValue(string=""))
    assert_equal(
        write_plist_xml(array),
        String(
            _HEAD,
            "<array>\n\t<array>\n\t</array>\n\t<false/>\n\t<string></string>\n",
            "</array>\n</plist>\n",
        ),
    )
    assert_equal(
        write_plist_xml(PlistValue(boolean=True)),
        String(_HEAD, "<true/>\n</plist>\n"),
    )
    assert_true(read_plist(write_plist_xml(array).as_bytes()) == array)


def _nested(levels: Int) raises -> PlistValue:
    """Arrays nested `levels` deep, the innermost holding a string."""
    var value = PlistValue(string="leaf")
    for _ in range(levels):
        var outer = PlistValue(PlistKind.ARRAY)
        outer.append(value^)
        value = outer^
    return value^


def test_nesting_is_written_up_to_the_bound() raises:
    var deepest = _nested(MAX_NESTING)
    var text = write_plist_xml(deepest)
    assert_true(read_plist(text.as_bytes()) == deepest)
    _assert_refused(
        _nested(MAX_NESTING + 1),
        PlistRefusal.NESTING_TOO_DEEP,
        "arrays and dictionaries nest deeper than 128",
    )
    var dictionaries = PlistValue(string="leaf")
    for _ in range(MAX_NESTING + 1):
        dictionaries = _in_dict("k", dictionaries^)
    _assert_refused(
        dictionaries,
        PlistRefusal.NESTING_TOO_DEEP,
        "arrays and dictionaries nest deeper than 128",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
