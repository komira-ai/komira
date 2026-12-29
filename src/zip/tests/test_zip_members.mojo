# =============================================================================
# Members read whole by `ZipArchive.read`: an archive encoded here by hand
# from APPNOTE.TXT (a stored and a deflate member, so a misreading the writer
# and the reader share cannot pass), a round trip of stored and deflated
# members of many shapes through zip_testing's writer, and members whose
# local header and data lie outside the tail window, read with their own
# read_at.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from zip import ZIP_TAIL_WINDOW, ZipArchive, open_zip
from zip_testing import MemoryFileSystem, TestZipArchive, TestZipMember


def _text(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    var b = s.as_bytes()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _open(var data: List[UInt8]) raises -> ZipArchive[MemoryFileSystem]:
    var fs = MemoryFileSystem()
    fs.put("t.zip", data^)
    return open_zip(fs^, "t.zip")


def _assert_bytes(got: List[UInt8], want: List[UInt8], what: String) raises:
    assert_equal(len(got), len(want), what + ": length")
    for i in range(len(want)):
        if got[i] != want[i]:
            assert_equal(Int(got[i]), Int(want[i]), what + ": byte " + String(i))


def _hand_encoded() -> List[UInt8]:
    """Two members holding "hello": a.txt stored and b.txt raw deflate
    (cb 48 cd c9 c9 07 00), CRC-32 0x3610a686."""
    # fmt: off
    var b: List[UInt8] = [
        # local header of a.txt at 0: version 20, flags 0, method 0, time 0,
        # date 0x21, crc, sizes 5 and 5, name length 5, extra length 0
        0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x21, 0x00, 0x86, 0xA6, 0x10, 0x36, 0x05, 0x00,
        0x00, 0x00, 0x05, 0x00, 0x00, 0x00, 0x05, 0x00, 0x00, 0x00,
        0x61, 0x2E, 0x74, 0x78, 0x74,                  # a.txt
        0x68, 0x65, 0x6C, 0x6C, 0x6F,                  # hello
        # local header of b.txt at 40: method 8, sizes 7 and 5
        0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00, 0x08, 0x00,
        0x00, 0x00, 0x21, 0x00, 0x86, 0xA6, 0x10, 0x36, 0x07, 0x00,
        0x00, 0x00, 0x05, 0x00, 0x00, 0x00, 0x05, 0x00, 0x00, 0x00,
        0x62, 0x2E, 0x74, 0x78, 0x74,                  # b.txt
        0xCB, 0x48, 0xCD, 0xC9, 0xC9, 0x07, 0x00,      # deflate of hello
        # central directory at 82: a.txt, local header at 0
        0x50, 0x4B, 0x01, 0x02, 0x14, 0x00, 0x14, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x21, 0x00, 0x86, 0xA6, 0x10, 0x36,
        0x05, 0x00, 0x00, 0x00, 0x05, 0x00, 0x00, 0x00, 0x05, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x61, 0x2E, 0x74, 0x78, 0x74,
        # b.txt, local header at 40
        0x50, 0x4B, 0x01, 0x02, 0x14, 0x00, 0x14, 0x00, 0x00, 0x00,
        0x08, 0x00, 0x00, 0x00, 0x21, 0x00, 0x86, 0xA6, 0x10, 0x36,
        0x07, 0x00, 0x00, 0x00, 0x05, 0x00, 0x00, 0x00, 0x05, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x28, 0x00, 0x00, 0x00,
        0x62, 0x2E, 0x74, 0x78, 0x74,
        # end record at 184: disks 0 and 0, 2 entries of 2, directory of 102
        # bytes at 82, no comment
        0x50, 0x4B, 0x05, 0x06, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00,
        0x02, 0x00, 0x66, 0x00, 0x00, 0x00, 0x52, 0x00, 0x00, 0x00,
        0x00, 0x00,
    ]
    # fmt: on
    return b^


def test_hand_encoded_archive() raises:
    var data = _hand_encoded()
    assert_equal(len(data), 206)
    var z = _open(data^)
    assert_equal(len(z), 2)
    assert_equal(z.entry(0).name, "a.txt")
    assert_equal(z.entry(1).name, "b.txt")
    assert_equal(z.entry(1).compressed_size, 7)
    assert_equal(z.entry(1).local_header_offset, 40)
    assert_equal(Int(z.entry(1).crc32), 0x3610A686)
    _assert_bytes(z.read(0), _text("hello"), "a.txt")
    _assert_bytes(z.read(1), _text("hello"), "b.txt")


def _pattern(n: Int, seed: Int) -> List[UInt8]:
    """`n` bytes that compress poorly: a linear congruential sequence."""
    var out = List[UInt8](capacity=n)
    var x = seed
    for _ in range(n):
        x = (x * 1103515245 + 12345) % 2147483648
        out.append(UInt8((x >> 16) & 0xFF))
    return out^


def test_round_trip_through_the_writer() raises:
    var contents = List[List[UInt8]]()
    contents.append(List[UInt8]())
    contents.append(_text("x"))
    contents.append(_text("<sheetData><row r=\"1\"/></sheetData>"))
    contents.append(_pattern(100000, 7))
    contents.append(List[UInt8](length=1 << 20, fill=UInt8(0)))
    var a = TestZipArchive()
    for i in range(len(contents)):
        a.add(TestZipMember.stored("s" + String(i), contents[i].copy()))
        a.add(TestZipMember.deflated("d" + String(i), contents[i].copy()))
        a.add(
            TestZipMember.deflated("dd" + String(i), contents[i].copy())
            .with_data_descriptor()
        )
    var z = _open(a.bytes())
    assert_equal(len(z), 3 * len(contents))
    for i in range(len(contents)):
        for j in range(3):
            var k = 3 * i + j
            _assert_bytes(z.read(k), contents[i], z.entry(k).name)
    # The million zeros deflate to a few KiB.
    assert_true(z.entry(13).compressed_size < 8192)


def test_members_outside_the_tail_window() raises:
    # A stored member larger than the window puts the first member's local
    # header and data before the tail, so both are read with read_at.
    var big = _pattern(ZIP_TAIL_WINDOW + 4096, 3)
    var a = TestZipArchive()
    a.add(TestZipMember.deflated("first.xml", _text("<first/>")))
    a.add(TestZipMember.stored("big.bin", big.copy()))
    a.add(TestZipMember.stored("last.xml", _text("<last/>")))
    var z = _open(a.bytes())
    _assert_bytes(z.read(0), _text("<first/>"), "first.xml")
    _assert_bytes(z.read(1), big, "big.bin")
    _assert_bytes(z.read(2), _text("<last/>"), "last.xml")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
