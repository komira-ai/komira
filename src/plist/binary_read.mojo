# =============================================================================
# plist/binary_read.mojo — `read_plist_binary`: a `bplist00` list to its value.
# =============================================================================
#
# The layout (Apple's CFBinaryPList.c): the magic `bplist00`, the objects,
# the offset table, and a 32-byte trailer: 6 unused bytes, the size in bytes
# of an offset-table entry and of an object reference (each 1, 2, 3, 4 or 8),
# then three big-endian 64-bit numbers: the count of objects, the top
# object's index and the offset of the offset table. Entry `i` of the table is
# the byte offset of object `i`.
#
# The trailer and the offset table are checked before any object is read:
#
#   * a list too short to hold its magic and trailer, or an entry or
#     reference size other than 1, 2, 3, 4 or 8, is `BAD_TRAILER`;
#   * the table must end at or before the trailer, and every entry must
#     point between the magic and the table (bytes 8 up to the table's
#     offset): else `BAD_OFFSET_TABLE`, naming the entry. Rust's `plist`
#     crate checks only the entries it follows, and only against the
#     trailer; Apple's reader checks every entry against the table, so no
#     list Apple writes is refused here;
#   * the top object's index must name an entry (`BAD_REFERENCE`).
#
# The objects are then read from the top one, as the Rust crate reads them:
# booleans; integers of 1, 2 and 4 bytes (unsigned), 8 bytes (signed) and 16
# bytes (inside the 64-bit unsigned range, else `INTEGER_RANGE`); reals of 4
# and 8 bytes; dates (a double of seconds since 2001-01-01); data; strings,
# ASCII form as UTF-8 and Unicode form as UTF-16 big-endian (`BAD_STRING`
# when they are not); UIDs of 1 to 8 bytes; arrays and dictionaries of
# references. Any other marker (null, fill, set, an integer or real of
# another size) is `BAD_OBJECT`, and so is an object whose length runs into
# the trailer. A reference must name an entry (`BAD_REFERENCE`); a
# dictionary's keys must be strings (`BAD_STRUCTURE`).
#
# Bounded by construction:
#
#   * a collection that holds itself, directly or below, is
#     `RECURSIVE_OBJECT` (each object is marked while it is open);
#   * collections nest at most `MAX_NESTING` deep (`NESTING_TOO_DEEP`), so
#     the reader recurses at most that deep;
#   * objects may be referenced more than once (Apple's writer shares equal
#     strings, numbers, dates and data), but the values built from one list
#     never outnumber its bytes (`TOO_MANY_VALUES`), so a small list cannot
#     build a large tree by sharing collections. Every list a writer makes
#     without sharing a collection builds at most one value per reference,
#     and each reference takes at least a byte.
# =============================================================================

from plist.error import PlistError
from plist.value import PlistKind, PlistValue


comptime MAX_NESTING: Int = 128
"""How deep arrays and dictionaries may nest, in either form: a list whose
top value is an array of arrays nested this deep reads, one more level is
refused `NESTING_TOO_DEEP`."""

comptime _MAGIC = "bplist00"
comptime _HEADER = 8
comptime _TRAILER = 32


def read_plist_binary(bytes: Span[UInt8, _]) raises PlistError -> PlistValue:
    """The value of the binary property list `bytes`. Not read yet: an
    empty dictionary."""
    return PlistValue(PlistKind.DICTIONARY)


def _has_magic(bytes: Span[UInt8, _]) -> Bool:
    """True when `bytes` start with `bplist00`."""
    var magic = _MAGIC.as_bytes()
    if len(bytes) < len(magic):
        return False
    for i in range(len(magic)):
        if bytes[i] != magic[i]:
            return False
    return True
