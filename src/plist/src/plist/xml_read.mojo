# =============================================================================
# plist/xml_read.mojo — `read_plist_xml`: an XML property list to its value.
# =============================================================================
#
# The text is read by komira's `xml` reader with `skip_doctype=True`, so the
# `<!DOCTYPE plist PUBLIC ...>` of an Apple list is stepped over without its
# DTD being read; anything that reader refuses (bad UTF-8, a broken tag, a
# DTD with an internal subset, an entity it does not know) is `NOT_XML`. The
# tree is then read as Rust's `plist` crate reads the events of the same
# text (its `XmlReader` and value builder):
#
#   * the root is `<plist>` holding exactly one value, or a value element
#     itself; `<plist>` is read nowhere else;
#   * `<array>` holds values; `<dict>` holds a key and a value, again and
#     again. A key is `<key>` or `<string>` and a `<key>` read as a value is
#     a string, as the crate reads both as one string event. A key inserted
#     twice keeps its first place and takes its last value;
#   * `<string>` and `<key>` are their text, entities decoded, whitespace
#     kept; `<integer>`, `<real>`, `<date>` and `<data>` are read from their
#     text by the grammars below; `<true/>` and `<false/>` hold nothing;
#   * text that is not whitespace (Unicode's White_Space, as Rust's
#     `char::is_whitespace`) may stand only inside a scalar, and no element
#     may stand inside one (`BAD_STRUCTURE`).
#
# Two departures from the crate, both where the `xml` reader's tree decides:
# an entity it does not know is refused (the crate drops it), and a CDATA
# section's text is part of its element's text, as Apple's reader keeps it
# (the crate drops it).
#
# The grammars, those of the crate: an integer is a decimal with an optional
# sign, read as an `Int64` when it fits and else as a `UInt64`, or `0x`
# (every leading `0x` trimmed), an optional `+` and hexadecimal digits, read
# as a `UInt64`; a real is what Rust's `f64` parse reads (a decimal with an
# optional sign, fraction and exponent, `inf`, `infinity` or `nan` in any
# case), the nearest double to it, an infinity past the largest; data is
# standard base64, padded, once its ASCII whitespace is removed; a date is
# RFC 3339 (date.mojo).
#
# Arrays and dictionaries nest at most `MAX_NESTING` deep (binary_read.mojo),
# so the walk below recurses at most that deep.
# =============================================================================

from std.math import inf, nan

from encoding import base64_decode
from proto_codec import parse_decimal_f64
from xml import XmlNode, parse_xml

from plist.binary_read import MAX_NESTING
from plist.date import _parse_date
from plist.error import PlistError, PlistRefusal, _quoted
from plist.value import PlistKind, PlistValue


def read_plist_xml(bytes: Span[UInt8, _]) raises PlistError -> PlistValue:
    """The value of the XML property list `bytes`. Raises a `PlistError`:
    `NOT_XML` for text the `xml` reader refuses, `BAD_STRUCTURE` for elements
    that do not form a property list, `BAD_INTEGER`, `BAD_REAL`, `BAD_DATE`
    and `BAD_DATA` for a scalar's text, `NESTING_TOO_DEEP` past
    `MAX_NESTING`."""
    var root = _parse(bytes)
    if root.local != "plist":
        return _value(root, 0)
    _no_text(root)
    if len(root.children) != 1:
        raise PlistError(
            PlistRefusal.BAD_STRUCTURE,
            String(
                "the <plist> element holds ",
                len(root.children),
                " values, not one",
            ),
        )
    return _value(root.children[0], 0)


def _parse(bytes: Span[UInt8, _]) raises PlistError -> XmlNode:
    try:
        return parse_xml(StringSlice(unsafe_from_utf8=bytes), skip_doctype=True)
    except e:
        raise PlistError(PlistRefusal.NOT_XML, String(e))


def _value(node: XmlNode, depth: Int) raises PlistError -> PlistValue:
    """The value of the element `node`, which stands inside `depth` arrays
    and dictionaries."""
    var name = node.local
    if name == "array" or name == "dict":
        if depth >= MAX_NESTING:
            raise PlistError(
                PlistRefusal.NESTING_TOO_DEEP,
                String(
                    "arrays and dictionaries nest deeper than ", MAX_NESTING
                ),
            )
        _no_text(node)
        if name == "array":
            var array = PlistValue(PlistKind.ARRAY)
            for i in range(len(node.children)):
                array.append(_value(node.children[i], depth + 1))
            return array^
        var dictionary = PlistValue(PlistKind.DICTIONARY)
        var i = 0
        while i < len(node.children):
            ref key_node = node.children[i]
            if key_node.local != "key" and key_node.local != "string":
                raise PlistError(
                    PlistRefusal.BAD_STRUCTURE,
                    String(
                        "a <dict> holds <",
                        key_node.local,
                        "> where a <key> belongs",
                    ),
                )
            var key = _scalar_text(key_node)
            if i + 1 == len(node.children):
                raise PlistError(
                    PlistRefusal.BAD_STRUCTURE,
                    String("the key ", _quoted(key), " has no value"),
                )
            dictionary.insert(key^, _value(node.children[i + 1], depth + 1))
            i += 2
        return dictionary^
    if name == "string" or name == "key":
        return PlistValue(string=_scalar_text(node))
    if name == "integer":
        return _integer(_scalar_text(node))
    if name == "real":
        return PlistValue(real=_real(_scalar_text(node)))
    if name == "date":
        return PlistValue(date=_parse_date(_scalar_text(node)))
    if name == "data":
        return PlistValue(data=_data(_scalar_text(node)))
    if name == "true" or name == "false":
        _no_text(node)
        if len(node.children) > 0:
            raise _holds_element(node)
        return PlistValue(boolean=name == "true")
    raise PlistError(
        PlistRefusal.BAD_STRUCTURE,
        String("<", name, "> is not a property list element here"),
    )


def _holds_element(node: XmlNode) -> PlistError:
    return PlistError(
        PlistRefusal.BAD_STRUCTURE,
        String(
            "<", node.local, "> holds the element <", node.children[0].local, ">"
        ),
    )


def _scalar_text(node: XmlNode) raises PlistError -> String:
    """The text of a scalar element, which holds no element."""
    if len(node.children) > 0:
        raise _holds_element(node)
    return node.text.copy()


def _is_space(b: UInt8) -> Bool:
    """The ASCII whitespace of Rust's `u8::is_ascii_whitespace` that XML text
    holds: space, tab, line feed, carriage return (the `xml` reader refuses
    a form feed)."""
    return b == 0x20 or b == 0x09 or b == 0x0A or b == 0x0D


def _is_white_space(c: Codepoint) -> Bool:
    """Unicode's White_Space, which Rust's `char::is_whitespace` tests, over
    the code points XML text holds: up to the space those are tab, line feed,
    carriage return and space, all of them whitespace (the `xml` reader
    refuses the other controls)."""
    var v = Int(c.to_u32())
    if v <= 0x20:
        return True
    if v < 0x2000:
        return v == 0x85 or v == 0xA0 or v == 0x1680
    if v <= 0x200A:
        return True
    return (
        v == 0x2028 or v == 0x2029 or v == 0x202F or v == 0x205F or v == 0x3000
    )


def _no_text(node: XmlNode) raises PlistError:
    """Refuses text that is not whitespace directly inside `node`."""
    for c in node.text.codepoints():
        if not _is_white_space(c):
            raise PlistError(
                PlistRefusal.BAD_STRUCTURE,
                String(
                    "<",
                    node.local,
                    "> holds the text ",
                    _quoted(node.text),
                    " where only elements belong",
                ),
            )


def _bad_integer(text: String) -> PlistError:
    return PlistError(
        PlistRefusal.BAD_INTEGER,
        String(
            "the integer ",
            _quoted(text),
            " is not a 64-bit decimal or 0x hexadecimal",
        ),
    )


def _hex_value(b: UInt8) -> Int:
    """The value of the hexadecimal digit `b`, or -1."""
    if b >= 0x30 and b <= 0x39:
        return Int(b) - 0x30
    if b >= 0x61 and b <= 0x66:
        return Int(b) - 0x57
    if b >= 0x41 and b <= 0x46:
        return Int(b) - 0x37
    return -1


def _integer(text: String) raises PlistError -> PlistValue:
    """An `<integer>`'s value: a signed decimal (an `Int64` when it fits, else
    a `UInt64`), or `0x` (once or more), an optional `+` and hexadecimal
    digits of a `UInt64`."""
    var b = text.as_bytes()
    var n = len(b)
    if n >= 2 and b[0] == 0x30 and b[1] == 0x78:
        # The crate trims every leading `0x`, then reads base 16 as a u64,
        # which takes an optional `+`.
        var at = 2
        while at + 1 < n and b[at] == 0x30 and b[at + 1] == 0x78:
            at += 2
        if at < n and b[at] == 0x2B:
            at += 1
        if at == n:
            raise _bad_integer(text)
        var bits: UInt64 = 0
        while at < n:
            var digit = _hex_value(b[at])
            if digit < 0 or bits > UInt64.MAX >> 4:
                raise _bad_integer(text)
            bits = bits * 16 + UInt64(digit)
            at += 1
        return PlistValue(unsigned=bits)
    var i = 0
    var negative = False
    if i < n and (b[i] == 0x2B or b[i] == 0x2D):
        negative = b[i] == 0x2D
        i += 1
    if i == n:
        raise _bad_integer(text)
    var magnitude: UInt64 = 0
    while i < n:
        var d = Int(b[i]) - 0x30
        if d < 0 or d > 9:
            raise _bad_integer(text)
        if magnitude > (UInt64.MAX - UInt64(d)) // 10:
            raise _bad_integer(text)
        magnitude = magnitude * 10 + UInt64(d)
        i += 1
    if not negative:
        return PlistValue(unsigned=magnitude)
    if magnitude > UInt64(1) << 63:
        raise _bad_integer(text)
    # Two's complement of the magnitude: -2^63 included.
    return PlistValue(integer=Int64(~magnitude + 1))


def _bad_real(text: String) -> PlistError:
    return PlistError(
        PlistRefusal.BAD_REAL,
        String("the real ", _quoted(text), " is not a decimal number"),
    )


def _real(text: String) raises PlistError -> Float64:
    """A `<real>`'s value, as Rust's `f64` parse reads it."""
    var b = text.as_bytes()
    var n = len(b)
    var i = 0
    var negative = False
    if i < n and (b[i] == 0x2B or b[i] == 0x2D):
        negative = b[i] == 0x2D
        i += 1
    var word = String(text[byte=i:len(b)]).lower()
    if word == "inf" or word == "infinity":
        return -inf[DType.float64]() if negative else inf[DType.float64]()
    if word == "nan":
        return nan[DType.float64]()
    # Digits, an optional fraction, at least one digit in the two, and an
    # optional exponent with at least one digit.
    var whole = String()
    var fraction = String()
    while i < n and b[i] >= 0x30 and b[i] <= 0x39:
        whole += chr(Int(b[i]))
        i += 1
    if i < n and b[i] == 0x2E:
        i += 1
        while i < n and b[i] >= 0x30 and b[i] <= 0x39:
            fraction += chr(Int(b[i]))
            i += 1
    if whole.byte_length() == 0 and fraction.byte_length() == 0:
        raise _bad_real(text)
    var exponent = String()
    if i < n and (b[i] == 0x65 or b[i] == 0x45):
        exponent += "e"
        i += 1
        if i < n and (b[i] == 0x2B or b[i] == 0x2D):
            exponent += chr(Int(b[i]))
            i += 1
        var start = i
        while i < n and b[i] >= 0x30 and b[i] <= 0x39:
            exponent += chr(Int(b[i]))
            i += 1
        if i == start:
            raise _bad_real(text)
    if i != n:
        raise _bad_real(text)
    # `parse_decimal_f64` reads `-?D+(.D+)?([eE][+-]?D+)?`.
    var decimal = String("-") if negative else String()
    decimal += whole if whole.byte_length() > 0 else String("0")
    if fraction.byte_length() > 0:
        decimal += "." + fraction
    decimal += exponent
    try:
        # The nearest double, ties to even, for any number of digits.
        return parse_decimal_f64(decimal)
    except:
        # The grammar is checked above, so the one refusal left is a value
        # past the largest double: Rust's parse reads it as an infinity of
        # its sign.
        return -inf[DType.float64]() if negative else inf[DType.float64]()


def _data(text: String) raises PlistError -> List[UInt8]:
    """A `<data>`'s bytes: its text, ASCII whitespace removed, as padded
    standard base64."""
    var compact = List[UInt8]()
    for b in text.as_bytes():
        if not _is_space(b):
            compact.append(b)
    try:
        return base64_decode(Span(compact))
    except:
        raise PlistError(
            PlistRefusal.BAD_DATA,
            String("the data ", _quoted(text), " is not padded base64"),
        )
