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
#   * text that is not whitespace may stand only inside a scalar, and no
#     element may stand inside one (`BAD_STRUCTURE`).
#
# The grammars, those of the crate: an integer is a decimal with an optional
# sign, read as an `Int64` when it fits and else as a `UInt64`, or `0x` and
# up to 16 hexadecimal digits, read as a `UInt64`; a real is what Rust's
# `f64` parse reads (a decimal with an optional sign, fraction and exponent,
# `inf`, `infinity` or `nan` in any case), the nearest double to it, an
# infinity past the largest; data is standard base64, padded, once its ASCII
# whitespace is removed; a date is RFC 3339 (date.mojo).
#
# Arrays and dictionaries nest at most `MAX_NESTING` deep (binary_read.mojo),
# so the walk below recurses at most that deep.
# =============================================================================

from plist.error import PlistError
from plist.value import PlistKind, PlistValue


def read_plist_xml(bytes: Span[UInt8, _]) raises PlistError -> PlistValue:
    """The value of the XML property list `bytes`. Not read yet: an empty
    dictionary."""
    return PlistValue(PlistKind.DICTIONARY)
