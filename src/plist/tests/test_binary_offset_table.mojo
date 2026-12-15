# =============================================================================
# plist/tests/test_binary_offset_table.mojo — a binary list with a bad offset
# table is refused, and so is one with a bad trailer or magic.
# =============================================================================
#
# Each case starts from hostkeeper's version.binary.plist (141 bytes: the
# magic, eleven objects from byte 8, the offset table of eleven 1-byte
# entries at byte 98, and the trailer at byte 109), changes the bytes the
# case names, and holds the refusal and its exact message. The fixture itself
# reads (test_forms_agree holds its values), so each refusal is the change's.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from plist import (
    PlistError,
    PlistKind,
    PlistRefusal,
    read_plist,
    read_plist_binary,
)


comptime _FIXTURE = "src/plist/tests/fixtures/version.binary.plist"
comptime _TRAILER = 109
comptime _TABLE = 98


def _fixture() raises -> List[UInt8]:
    with open(_FIXTURE, "r") as f:
        return f.read_bytes()


def _set_be(mut bytes: List[UInt8], at: Int, size: Int, value: UInt64):
    """Writes `value` big-endian into the `size` bytes at `at`."""
    var v = value
    for i in range(size - 1, -1, -1):
        bytes[at + i] = UInt8(v & 0xFF)
        v >>= 8


def _refusal(bytes: List[UInt8]) raises -> PlistError:
    try:
        _ = read_plist_binary(Span(bytes))
    except e:
        return e^
    raise Error("read")


def _refusal_of_read_plist(bytes: List[UInt8]) raises -> PlistError:
    try:
        _ = read_plist(Span(bytes))
    except e:
        return e^
    raise Error("read")


def _assert_refused(
    bytes: List[UInt8], refusal: PlistRefusal, message: String
) raises:
    var e = _refusal(bytes)
    assert_equal(String(e.refusal), String(refusal))
    assert_equal(e.message, message)
    # `read_plist` takes the binary path for these bytes and refuses alike.
    var auto = _refusal_of_read_plist(bytes)
    assert_equal(String(auto.refusal), String(refusal))
    assert_equal(auto.message, message)


def test_the_fixture_reads() raises:
    var value = read_plist_binary(Span(_fixture()))
    assert_true(value.kind() == PlistKind.DICTIONARY)
    assert_equal(len(value), 4)


# =============================================================================
# The table must end before the trailer.
# =============================================================================


def test_a_table_that_starts_past_the_trailer_is_refused() raises:
    var bytes = _fixture()
    _set_be(bytes, _TRAILER + 24, 8, 120)
    _assert_refused(
        bytes,
        PlistRefusal.BAD_OFFSET_TABLE,
        "the offset table at byte 120 (11 entries of size 1) runs into the"
        " trailer at byte 109",
    )


def test_a_table_that_runs_into_the_trailer_is_refused() raises:
    var bytes = _fixture()
    _set_be(bytes, _TRAILER + 24, 8, 99)
    _assert_refused(
        bytes,
        PlistRefusal.BAD_OFFSET_TABLE,
        "the offset table at byte 99 (11 entries of size 1) runs into the"
        " trailer at byte 109",
    )


def test_an_empty_table_may_end_at_the_trailer_but_names_no_top_object() raises:
    # A table of no entries at byte 109 ends where the trailer starts, so
    # the table passes; the top object 0 is then none of the objects.
    var bytes = _fixture()
    _set_be(bytes, _TRAILER + 8, 8, 0)
    _set_be(bytes, _TRAILER + 24, 8, _TRAILER)
    _assert_refused(
        bytes,
        PlistRefusal.BAD_REFERENCE,
        "the top object 0 is not one of the 0 objects",
    )
    # The same table holding its eleven entries runs into the trailer.
    _set_be(bytes, _TRAILER + 8, 8, 11)
    _assert_refused(
        bytes,
        PlistRefusal.BAD_OFFSET_TABLE,
        "the offset table at byte 109 (11 entries of size 1) runs into the"
        " trailer at byte 109",
    )


def test_a_table_at_the_largest_offset_is_refused() raises:
    var bytes = _fixture()
    _set_be(bytes, _TRAILER + 24, 8, UInt64.MAX)
    _assert_refused(
        bytes,
        PlistRefusal.BAD_OFFSET_TABLE,
        "the offset table at byte 18446744073709551615 (11 entries of size"
        " 1) runs into the trailer at byte 109",
    )


def test_one_entry_more_than_the_table_holds_is_refused() raises:
    var bytes = _fixture()
    _set_be(bytes, _TRAILER + 8, 8, 12)
    _assert_refused(
        bytes,
        PlistRefusal.BAD_OFFSET_TABLE,
        "the offset table at byte 98 (12 entries of size 1) runs into the"
        " trailer at byte 109",
    )


def test_a_count_of_entries_no_list_can_hold_is_refused_before_any_is_read() raises:
    var bytes = _fixture()
    _set_be(bytes, _TRAILER + 8, 8, UInt64.MAX)
    _assert_refused(
        bytes,
        PlistRefusal.BAD_OFFSET_TABLE,
        "the offset table at byte 98 (18446744073709551615 entries of size"
        " 1) runs into the trailer at byte 109",
    )


def test_wider_entries_that_run_into_the_trailer_are_refused() raises:
    """Eleven 2-byte entries need 22 bytes; the table has 11 before the
    trailer."""
    var bytes = _fixture()
    bytes[_TRAILER + 6] = 2
    _assert_refused(
        bytes,
        PlistRefusal.BAD_OFFSET_TABLE,
        "the offset table at byte 98 (11 entries of size 2) runs into the"
        " trailer at byte 109",
    )


def test_fewer_entries_that_end_before_the_trailer_read() raises:
    """A table may end before the trailer: with the top object first, a
    count of one reads as far as the top dictionary's first reference to an
    object past the count, which is refused as a reference, not a table."""
    var bytes = _fixture()
    _set_be(bytes, _TRAILER + 8, 8, 1)
    _assert_refused(
        bytes,
        PlistRefusal.BAD_REFERENCE,
        "the object at byte 8 refers to object 1, not one of the 1 objects",
    )


# =============================================================================
# Every entry must point between the magic and the table.
# =============================================================================


def test_an_entry_that_points_at_the_table_is_refused() raises:
    var bytes = _fixture()
    bytes[_TABLE + 5] = _TABLE
    _assert_refused(
        bytes,
        PlistRefusal.BAD_OFFSET_TABLE,
        "entry 5 of the offset table points to byte 98, outside the objects"
        " (bytes 8 to 98)",
    )


def test_an_entry_that_points_past_the_list_is_refused() raises:
    var bytes = _fixture()
    bytes[_TABLE + 10] = 200
    _assert_refused(
        bytes,
        PlistRefusal.BAD_OFFSET_TABLE,
        "entry 10 of the offset table points to byte 200, outside the objects"
        " (bytes 8 to 98)",
    )


def test_an_entry_that_points_into_the_magic_is_refused() raises:
    var bytes = _fixture()
    bytes[_TABLE + 3] = 7
    _assert_refused(
        bytes,
        PlistRefusal.BAD_OFFSET_TABLE,
        "entry 3 of the offset table points to byte 7, outside the objects"
        " (bytes 8 to 98)",
    )


def test_an_unread_entry_that_is_bad_is_refused_too() raises:
    """Every entry is checked, as Apple's reader checks it, not only the ones
    the top object reaches: the last entry here belongs to no reference once
    the array is cut to one element."""
    var bytes = _fixture()
    bytes[74] = 0xA1
    bytes[_TABLE + 10] = 0
    _assert_refused(
        bytes,
        PlistRefusal.BAD_OFFSET_TABLE,
        "entry 10 of the offset table points to byte 0, outside the objects"
        " (bytes 8 to 98)",
    )


def test_entries_at_both_ends_of_the_objects_are_read() raises:
    """Byte 8 (the first after the magic) and byte 97 (the last before the
    table) are inside the objects: an entry may point at either. Entry 10
    pointing at byte 97 reads that byte as a 1-byte ASCII-string marker
    whose content runs into the table, which a list may do."""
    var bytes = _fixture()
    bytes[_TABLE + 10] = 97
    bytes[97] = 0x51
    var value = read_plist_binary(Span(bytes))
    # The one byte of that string is the table's first entry, 8.
    assert_equal(value.get("Names").at(1).as_string(), chr(8))
    bytes = _fixture()
    bytes[_TABLE + 5] = 8
    # Entry 5 is now the top dictionary, which holds itself through its
    # first value.
    _assert_refused(
        bytes,
        PlistRefusal.RECURSIVE_OBJECT,
        "the object at byte 8 holds itself",
    )


# =============================================================================
# The top object, the trailer's sizes and the magic.
# =============================================================================


def test_a_top_object_past_the_table_is_refused() raises:
    var bytes = _fixture()
    _set_be(bytes, _TRAILER + 16, 8, 11)
    _assert_refused(
        bytes,
        PlistRefusal.BAD_REFERENCE,
        "the top object 11 is not one of the 11 objects",
    )
    _set_be(bytes, _TRAILER + 16, 8, UInt64.MAX)
    _assert_refused(
        bytes,
        PlistRefusal.BAD_REFERENCE,
        "the top object 18446744073709551615 is not one of the 11 objects",
    )


def test_each_entry_size_the_trailer_may_not_give_is_refused() raises:
    for size in [0, 5, 6, 7, 9, 255]:
        var bytes = _fixture()
        bytes[_TRAILER + 6] = UInt8(size)
        _assert_refused(
            bytes,
            PlistRefusal.BAD_TRAILER,
            String(
                "the trailer gives offset-table entries of ",
                size,
                " bytes, not 1, 2, 3, 4 or 8",
            ),
        )


def test_each_reference_size_the_trailer_may_not_give_is_refused() raises:
    for size in [0, 5, 16]:
        var bytes = _fixture()
        bytes[_TRAILER + 7] = UInt8(size)
        _assert_refused(
            bytes,
            PlistRefusal.BAD_TRAILER,
            String(
                "the trailer gives object references of ",
                size,
                " bytes, not 1, 2, 3, 4 or 8",
            ),
        )


def test_a_list_with_no_room_for_its_trailer_is_refused() raises:
    var full = _fixture()
    var bytes = List[UInt8]()
    for i in range(39):
        bytes.append(full[i])
    _assert_refused(
        bytes,
        PlistRefusal.BAD_TRAILER,
        "a binary list of 39 bytes has no room for its 32-byte trailer",
    )
    # 40 bytes hold the magic and a trailer, here one of zeros.
    var zeros = List[UInt8](length=40, fill=0)
    for i in range(8):
        zeros[i] = bytes[i]
    _assert_refused(
        zeros,
        PlistRefusal.BAD_TRAILER,
        "the trailer gives offset-table entries of 0 bytes, not 1, 2, 3, 4"
        " or 8",
    )


def test_bytes_without_the_magic_are_refused() raises:
    var bytes = _fixture()
    bytes[7] = 0x31
    var e = _refusal(bytes)
    assert_equal(String(e.refusal), "BAD_MAGIC")
    assert_equal(e.message, "the bytes do not start with bplist00")
    var short: List[UInt8] = [0x62, 0x70, 0x6C, 0x69, 0x73, 0x74, 0x30]
    e = _refusal(short)
    assert_equal(String(e.refusal), "BAD_MAGIC")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
