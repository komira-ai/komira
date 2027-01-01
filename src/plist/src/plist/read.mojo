# =============================================================================
# plist/read.mojo — `read_plist`: a property list in either form to its value.
# =============================================================================
#
# A list is binary when its bytes start `bplist00`, and XML otherwise, the
# test Rust's `plist::Value::from_reader` makes. The Rust crate then falls
# back to its ASCII (OpenStep) reader for text that is not XML; this package
# reads no ASCII lists, so such text is refused `NOT_XML`.
# =============================================================================

from plist.binary_read import _has_magic, read_plist_binary
from plist.error import PlistError
from plist.value import PlistValue
from plist.xml_read import read_plist_xml


def read_plist(bytes: Span[UInt8, _]) raises PlistError -> PlistValue:
    """The value of the property list `bytes`, binary when they start
    `bplist00`, XML otherwise. Raises what `read_plist_binary` or
    `read_plist_xml` raises."""
    if _has_magic(bytes):
        return read_plist_binary(bytes)
    return read_plist_xml(bytes)
