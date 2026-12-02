# =============================================================================
# zip/names.mojo -- a member's name, from the bytes of its directory header.
# =============================================================================
#
# APPNOTE.TXT (appendix D): a name whose general purpose flag bit 11 is set is
# UTF-8; any other name is IBM code page 437. Bytes below 0x80 are ASCII in
# both. `decode_zip_name` gives the name as text either way, and refuses a
# name that claims UTF-8 and is not.
# =============================================================================

comptime ZIP_FLAG_UTF8: UInt16 = 0x0800
"""General purpose flag bit 11: the name (and comment) are UTF-8."""


def decode_zip_name(raw: Span[UInt8, _], flags: UInt16) raises -> String:
    """The text of a member name."""
    raise Error("zip: not read yet")
