# =============================================================================
# hashing/tests/test_crc32c_l2_header.mojo -- the header CRC of tierstore's L2
# tree lists.
# =============================================================================
#
# The two files under tests/fixtures/ are copies of tierstore's L2 tree-list
# fixtures, byte for byte:
#
#   tree_list_l2.bin        from crates/tierstore-list/tests/fixtures/
#                           tree_list_l2.bin in komira-ai/tierstore, SHA-256
#                           89b51ed94139d6c0118ae75b5c803f69f7ec6681cc0559057a42118ad605e618
#   tree_list_l2_newer.bin  from crates/tierstore-list/tests/fixtures/
#                           tree_list_l2_newer.bin in komira-ai/tierstore, SHA-256
#                           f72e45cf545e9724b86d910a3acfd5727ebab29f94ccfccd531a6980bcc33da8
#
# An L2 list (magic `TSL2TREE`) keeps its header length as a little-endian
# u32 at byte 16 and, at byte 188, the CRC-32C of the header's bytes with
# those four bytes read as zero. The first file's header is 192 bytes, so the
# CRC field is its last four bytes; the second's is 200, so eight header
# bytes follow the field. Each test holds one property:
#
#   test_l2_header_crc_matches        the CRC computed with crc32c and
#                                     crc32c_append equals the one tierstore
#                                     stored, 0xB2933A67
#   test_l2_newer_header_crc_matches  the same over a 200-byte header,
#                                     0x3E6FEEB2: the bytes after the CRC
#                                     field are part of the sum
#   test_l2_header_crc_sees_every_byte  changing any one header byte outside
#                                     the CRC field (the length field too),
#                                     in either file, gives a CRC that
#                                     differs from the stored one
# =============================================================================

from std.testing import assert_equal, assert_not_equal

from hashing import crc32c, crc32c_append


comptime _L2: String = "src/hashing/tests/fixtures/tree_list_l2.bin"
comptime _L2_NEWER: String = "src/hashing/tests/fixtures/tree_list_l2_newer.bin"

comptime _HEADER_LEN_AT = 16
comptime _CRC_AT = 188


def _read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _le_u32(bytes: Span[UInt8, _], at: Int) -> UInt32:
    return (
        UInt32(bytes[at])
        | (UInt32(bytes[at + 1]) << UInt32(8))
        | (UInt32(bytes[at + 2]) << UInt32(16))
        | (UInt32(bytes[at + 3]) << UInt32(24))
    )


def _header_len(bytes: Span[UInt8, _]) -> Int:
    return Int(_le_u32(bytes, _HEADER_LEN_AT))


def _header_crc(bytes: Span[UInt8, _], header_len: Int) -> UInt32:
    """The CRC-32C of the first `header_len` bytes, with the four bytes at
    `_CRC_AT` read as zero."""
    var zero_field = List[UInt8]()
    for _ in range(4):
        zero_field.append(UInt8(0))
    var crc = crc32c(bytes[:_CRC_AT])
    crc = crc32c_append(crc, Span(zero_field))
    return crc32c_append(crc, bytes[_CRC_AT + 4 : header_len])


def _check_fixture(
    path: String, file_len: Int, header_len: Int, stored: UInt32
) raises:
    var bytes = _read(path)
    var view = Span(bytes)
    # The copy is the file the comment above names: its length, magic, header
    # length and stored CRC.
    assert_equal(len(bytes), file_len)
    var magic = "TSL2TREE".as_bytes()
    for i in range(len(magic)):
        assert_equal(view[i], magic[i])
    assert_equal(_header_len(view), header_len)
    assert_equal(_le_u32(view, _CRC_AT), stored)
    assert_equal(_header_crc(view, header_len), stored)


def test_l2_header_crc_matches() raises:
    _check_fixture(_L2, 1128, 192, UInt32(0xB2933A67))


def test_l2_newer_header_crc_matches() raises:
    _check_fixture(_L2_NEWER, 1160, 200, UInt32(0x3E6FEEB2))


def test_l2_header_crc_sees_every_byte() raises:
    for path in [_L2, _L2_NEWER]:
        var bytes = _read(path)
        var stored = _le_u32(Span(bytes), _CRC_AT)
        var header_len = _header_len(Span(bytes))
        var checked = 0
        for at in range(header_len):
            if at >= _CRC_AT and at < _CRC_AT + 4:
                continue
            var was = bytes[at]
            bytes[at] = was ^ UInt8(0x01)
            assert_not_equal(_header_crc(Span(bytes), header_len), stored)
            bytes[at] = was
            checked += 1
        assert_equal(checked, header_len - 4)
        # Every byte restored: the sum is the stored one again.
        assert_equal(_header_crc(Span(bytes), header_len), stored)


def main() raises:
    test_l2_header_crc_matches()
    test_l2_newer_header_crc_matches()
    test_l2_header_crc_sees_every_byte()
    print("all L2 header CRC-32C tests passed")
