# =============================================================================
# plist/write.mojo — `write_plist_xml`: a value to the text of an XML list.
# =============================================================================
#
# Writes the layout of hostkeeper's launchd plist writer
# (`crates/hostkeeper-launchd/src/plist.rs` of komira-ai/hostkeeper), byte
# for byte:
#
#   * the XML declaration, the `<!DOCTYPE plist PUBLIC ...>` line and
#     `<plist version="1.0">`, each on its own line; the value; `</plist>`
#     and a line feed;
#   * one element per line, indented with one tab per level, the top value
#     at no indent: `<string>text</string>`, `<true/>`, `<false/>`, an array
#     as `<array>`, its elements one level in, `</array>`, a dictionary as
#     `<dict>`, each key as `<key>text</key>` one level in followed by its
#     value at that level, `</dict>`. An empty array or dictionary is its
#     open and close tags on two lines. A dictionary's keys are written in
#     the order they were inserted;
#   * text is escaped: `&` as `&amp;`, `<` as `&lt;`, `>` as `&gt;`, `"` as
#     `&quot;`, `'` as `&apos;`. Text that holds a control character (U+0000
#     to U+001F, U+007F to U+009F) is refused `CONTROL_CHARACTER`, so no
#     path can put markup or a line into a plist that runs as root.
#
# Those are the four kinds launchd jobs use and the only ones hostkeeper
# writes. Integers, reals, dates, data and UIDs are refused `WRONG_KIND`.
# Arrays and dictionaries nest at most `MAX_NESTING` deep, the bound the
# readers hold (`NESTING_TOO_DEEP`), so every text written reads back.
# =============================================================================

from plist.binary_read import MAX_NESTING
from plist.error import PlistError, PlistRefusal, _quoted
from plist.value import PlistKind, PlistValue


comptime _HEADER = (
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    + '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"'
    + ' "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
    + '<plist version="1.0">\n'
)


def write_plist_xml(value: PlistValue) raises PlistError -> String:
    """The text of the XML property list whose top value is `value`. Raises a
    `PlistError`: `WRONG_KIND` for an integer, real, date, data or UID
    anywhere in it, `CONTROL_CHARACTER` for a string or key that holds a
    control character, `NESTING_TOO_DEEP` past `MAX_NESTING`."""
    var out = String(_HEADER)
    _render(value, 0, out)
    out += "</plist>\n"
    return out^


def _render(value: PlistValue, depth: Int, mut out: String) raises PlistError:
    var indent = String()
    for _ in range(depth):
        indent += "\t"
    var kind = value.kind()
    if kind == PlistKind.STRING:
        out += indent + "<string>" + _escape(value._text) + "</string>\n"
    elif kind == PlistKind.BOOLEAN:
        out += indent + ("<true/>\n" if value._bool else "<false/>\n")
    elif kind == PlistKind.ARRAY or kind == PlistKind.DICTIONARY:
        if depth >= MAX_NESTING:
            raise PlistError(
                PlistRefusal.NESTING_TOO_DEEP,
                String(
                    "arrays and dictionaries nest deeper than ", MAX_NESTING
                ),
            )
        if kind == PlistKind.ARRAY:
            out += indent + "<array>\n"
            for i in range(len(value._items)):
                _render(value._items[i], depth + 1, out)
            out += indent + "</array>\n"
        else:
            out += indent + "<dict>\n"
            for i in range(len(value._keys)):
                out += indent + "\t<key>" + _escape(value._keys[i]) + "</key>\n"
                _render(value._items[i], depth + 1, out)
            out += indent + "</dict>\n"
    else:
        raise PlistError(
            PlistRefusal.WRONG_KIND,
            String("the XML writer writes no ", kind),
        )


def _escape(text: String) raises PlistError -> String:
    """`text` with the five markup characters escaped; refused when it holds
    a control character (U+0000 to U+001F, U+007F, or U+0080 to U+009F, whose
    UTF-8 is 0xC2 then 0x80 to 0x9F)."""
    var b = text.as_bytes()
    var out = String()
    for i in range(len(b)):
        var c = b[i]
        # A String is UTF-8, so a 0xC2 is always followed by its second byte.
        if c < 0x20 or c == 0x7F or (c == 0xC2 and b[i + 1] <= 0x9F):
            raise PlistError(
                PlistRefusal.CONTROL_CHARACTER,
                String("the text ", _quoted(text), " holds a control character"),
            )
    var start = 0
    for i in range(len(b)):
        var c = b[i]
        var entity: StaticString
        if c == 0x26:
            entity = "&amp;"
        elif c == 0x3C:
            entity = "&lt;"
        elif c == 0x3E:
            entity = "&gt;"
        elif c == 0x22:
            entity = "&quot;"
        elif c == 0x27:
            entity = "&apos;"
        else:
            continue
        out += String(text[byte=start:i]) + entity
        start = i + 1
    out += String(text[byte=start : len(b)])
    return out^
