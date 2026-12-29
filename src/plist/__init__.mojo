# =============================================================================
# plist — Apple property lists: the XML and the binary (`bplist00`) reader,
# and the XML writer.
# =============================================================================
#
#   * `read_plist(bytes)`: a list in either form, binary when it starts
#     `bplist00` (read.mojo); `read_plist_xml(bytes)` (xml_read.mojo) and
#     `read_plist_binary(bytes)` (binary_read.mojo) read one form each.
#   * `PlistValue`: one value of any of the nine kinds (`PlistKind`: array,
#     dictionary, boolean, data, date, real, integer, string, UID), with its
#     accessors, its builders and equality (value.mojo).
#   * `PlistDate`: the instant a date names, written as RFC 3339 text
#     (date.mojo).
#   * `write_plist_xml(value)`: the text of an XML list of strings, booleans,
#     arrays and dictionaries, byte for byte as hostkeeper's launchd plist
#     writer writes it (write.mojo).
#   * `PlistError`, `PlistRefusal`: every refusal (error.mojo).
#   * `MAX_NESTING`: how deep arrays and dictionaries may nest.
#
# The package reads and writes bytes in memory: it opens no file and reads no
# clock.
#
# Deps: `xml` (the XML reader, with its mode that steps over a DOCTYPE),
# `encoding` (base64), `proto_codec` (its correctly rounded decimal-to-double
# reader), and the rest of their closure: `json`, `protobuf`.
# =============================================================================

from plist.binary_read import MAX_NESTING, read_plist_binary
from plist.date import PlistDate
from plist.error import PlistError, PlistRefusal
from plist.read import read_plist
from plist.value import PlistKind, PlistValue
from plist.write import write_plist_xml
from plist.xml_read import read_plist_xml
