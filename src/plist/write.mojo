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

from plist.error import PlistError
from plist.value import PlistValue


def write_plist_xml(value: PlistValue) raises PlistError -> String:
    """The text of the XML property list whose top value is `value`. Not
    written yet: empty text."""
    return String()
