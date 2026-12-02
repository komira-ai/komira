# =============================================================================
# Every refusal of the zip reader, each by its exact message. The archives
# are zip_testing's, cut or changed byte by byte where the writer cannot lie
# on its own. The offsets below follow the layout of APPNOTE.TXT:
#
#   one stored member "a.txt" = "hello", plain:
#     local header 0..35, data 35..40, directory entry 40..91, end record
#     91..113
#   the same with a data descriptor (16 bytes after the data):
#     data 35..40, descriptor 40..56, directory entry 56..107
#   the same deflated (7 bytes), with a data descriptor:
#     data 35..42, descriptor 42..58, directory entry 58..109
#   the same stored, zip64:
#     local header 0..55 (a 20-byte zip64 field), data 55..60, directory
#     entry 60..139 (a 28-byte zip64 field at 111), zip64 end record
#     139..195, locator 195..215, end record 215..237
# =============================================================================

from std.testing import TestSuite, assert_equal

from zip import ZIP_FLAG_UTF8, ZIP_TAIL_WINDOW, open_zip
from zip_testing import (
    MemoryFileSystem,
    TestZipArchive,
    TestZipMember,
)


def _text(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    var b = s.as_bytes()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _hello() -> List[UInt8]:
    return _text("hello")


def _one(var member: TestZipMember, zip64: Bool = False) raises -> List[UInt8]:
    var a = TestZipArchive()
    a.zip64 = zip64
    a.add(member^)
    return a.bytes()


def _stored() raises -> List[UInt8]:
    return _one(TestZipMember.stored("a.txt", _hello()))


def _zip64() raises -> List[UInt8]:
    return _one(TestZipMember.stored("a.txt", _hello()), True)


def _set16(mut b: List[UInt8], at: Int, v: Int):
    b[at] = UInt8(v & 0xFF)
    b[at + 1] = UInt8((v >> 8) & 0xFF)


def _set32(mut b: List[UInt8], at: Int, v: Int):
    _set16(b, at, v & 0xFFFF)
    _set16(b, at + 2, (v >> 16) & 0xFFFF)


def _set64(mut b: List[UInt8], at: Int, v: Int):
    _set32(b, at, v & 0xFFFFFFFF)
    _set32(b, at + 4, (v >> 32) & 0xFFFFFFFF)


def _refusal(var data: List[UInt8], short_by: Int = 0) -> String:
    """The message `open_zip` or reading every member raises, or
    "no refusal"."""
    var fs = MemoryFileSystem()
    fs.put("t.zip", data^)
    fs.short_reads(short_by)
    try:
        var z = open_zip(fs^, "t.zip")
        for i in range(len(z)):
            _ = z.read(i)
    except e:
        return String(e)
    return "no refusal"


def test_not_a_zip() raises:
    assert_equal(
        _refusal(_text("name,value\n1,2\n")),
        "XLSX_NOT_A_ZIP: the file starts with [6E 61 6D 65], neither a zip"
        " (50 4B 03 04) nor an OLE2 compound file",
    )
    assert_equal(
        _refusal(_text("PK")),
        "XLSX_NOT_A_ZIP: the file starts with [50 4B], neither a zip"
        " (50 4B 03 04) nor an OLE2 compound file",
    )
    assert_equal(
        _refusal(List[UInt8]()),
        "XLSX_NOT_A_ZIP: the file starts with [], neither a zip"
        " (50 4B 03 04) nor an OLE2 compound file",
    )


def test_compound_file() raises:
    var ole2: List[UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
    for _ in range(504):
        ole2.append(0)
    assert_equal(
        _refusal(ole2^),
        "XLSX_COMPOUND_FILE: the file is an OLE2 compound file (a legacy .xls"
        " or a password-protected workbook), not a zip",
    )
    # Seven bytes of the magic and then another are not one.
    var near: List[UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0x00]
    assert_equal(
        _refusal(near^),
        "XLSX_NOT_A_ZIP: the file starts with [D0 CF 11 E0], neither a zip"
        " (50 4B 03 04) nor an OLE2 compound file",
    )


def test_no_end_record() raises:
    var cut = _stored()
    cut.resize(len(cut) - 22, UInt8(0))
    assert_equal(
        _refusal(cut^),
        "XLSX_ZIP_CORRUPT: no end of central directory record in the last 91"
        " bytes",
    )
    # A byte after the record: its comment length no longer reaches the end.
    var longer = _stored()
    longer.append(0)
    assert_equal(
        _refusal(longer^),
        "XLSX_ZIP_CORRUPT: no end of central directory record in the last 114"
        " bytes",
    )


def test_truncated_directory() raises:
    var more = _stored()
    _set16(more, 91 + 8, 2)
    _set16(more, 91 + 10, 2)
    assert_equal(
        _refusal(more^),
        "XLSX_ZIP_CORRUPT: truncated directory: entry 1 of 2 starts at byte 51"
        " of a 51-byte directory",
    )
    var long_name = _stored()
    _set16(long_name, 40 + 28, 200)
    assert_equal(
        _refusal(long_name^),
        "XLSX_ZIP_CORRUPT: truncated directory: entry 0's name, extra field"
        " and comment end at byte 246 of a 51-byte directory",
    )


def test_directory_disagrees_with_the_end_record() raises:
    var sig = _stored()
    sig[40] = 0x51
    assert_equal(
        _refusal(sig^),
        "XLSX_ZIP_CORRUPT: directory entry 0 has signature 0x2014b51, not"
        " 0x2014b50",
    )
    var fewer = _stored()
    _set16(fewer, 91 + 8, 0)
    _set16(fewer, 91 + 10, 0)
    assert_equal(
        _refusal(fewer^),
        "XLSX_ZIP_CORRUPT: the directory holds 51 bytes after its 0 entries",
    )
    var moved = _stored()
    _set32(moved, 91 + 16, 39)
    assert_equal(
        _refusal(moved^),
        "XLSX_ZIP_CORRUPT: the directory at 39 of 51 bytes does not end where"
        " the end records start, at 91",
    )


def test_split_archive() raises:
    var disk = _stored()
    _set16(disk, 91 + 4, 1)
    assert_equal(
        _refusal(disk^),
        "XLSX_ZIP_CORRUPT: a split or spanned archive: the end record on disk 1",
    )
    var part = _stored()
    _set16(part, 91 + 8, 0)
    assert_equal(
        _refusal(part^),
        "XLSX_ZIP_CORRUPT: a split or spanned archive: 0 of 1 entries are on"
        " this disk",
    )
    var entry = _stored()
    _set16(entry, 40 + 34, 1)
    assert_equal(
        _refusal(entry^),
        "XLSX_ZIP_CORRUPT: a split or spanned archive: directory entry 0"
        " starts on disk 1",
    )
    # With zip64, an end-record disk number that is not the marker is read.
    var zip64_disk = _zip64()
    _set16(zip64_disk, 215 + 4, 1)
    assert_equal(
        _refusal(zip64_disk^),
        "XLSX_ZIP_CORRUPT: a split or spanned archive: the end record on disk 1",
    )
    var zip64_dir_disk = _zip64()
    _set16(zip64_dir_disk, 215 + 6, 2)
    assert_equal(
        _refusal(zip64_dir_disk^),
        "XLSX_ZIP_CORRUPT: a split or spanned archive: the directory starts on"
        " disk 2",
    )
    var disks = _zip64()
    _set32(disks, 195 + 16, 2)
    assert_equal(
        _refusal(disks^),
        "XLSX_ZIP_CORRUPT: a split or spanned archive of 2 disks",
    )
    var zip64_part = _zip64()
    _set64(zip64_part, 139 + 24, 0)
    assert_equal(
        _refusal(zip64_part^),
        "XLSX_ZIP_CORRUPT: a split or spanned archive: 0 of 1 entries are on"
        " this disk",
    )


def test_zip64_records_disagree() raises:
    var marker = _stored()
    _set16(marker, 91 + 8, 0xFFFF)
    _set16(marker, 91 + 10, 0xFFFF)
    assert_equal(
        _refusal(marker^),
        "XLSX_ZIP_CORRUPT: the end record holds a zip64 marker (0xFFFF or"
        " 0xFFFFFFFF) and no zip64 locator precedes it",
    )
    var size_marked = _stored()
    _set32(size_marked, 91 + 12, 0xFFFFFFFF)
    assert_equal(
        _refusal(size_marked^),
        "XLSX_ZIP_CORRUPT: the end record holds a zip64 marker (0xFFFF or"
        " 0xFFFFFFFF) and no zip64 locator precedes it",
    )
    var offset_marked = _stored()
    _set32(offset_marked, 91 + 16, 0xFFFFFFFF)
    assert_equal(
        _refusal(offset_marked^),
        "XLSX_ZIP_CORRUPT: the end record holds a zip64 marker (0xFFFF or"
        " 0xFFFFFFFF) and no zip64 locator precedes it",
    )
    var count = _zip64()
    _set16(count, 215 + 10, 5)
    assert_equal(
        _refusal(count^),
        "XLSX_ZIP_CORRUPT: the end record says the entry count is 5, the zip64"
        " end record 1",
    )
    var sig = _zip64()
    sig[139] = 0x51
    assert_equal(
        _refusal(sig^),
        "XLSX_ZIP_CORRUPT: no zip64 end record at 139 (signature 0x6064b51)",
    )
    var no_room = _zip64()
    _set64(no_room, 195 + 8, 150)
    assert_equal(
        _refusal(no_room^),
        "XLSX_ZIP_CORRUPT: the zip64 locator puts the zip64 end record at 150,"
        " which leaves no room for it before the locator at 195",
    )
    var size = _zip64()
    _set64(size, 139 + 4, 45)
    assert_equal(
        _refusal(size^),
        "XLSX_ZIP_CORRUPT: the zip64 end record at 139 declares 45 bytes and"
        " does not end at its locator at 195",
    )
    var far = _zip64()
    _set64(far, 139 + 48, 1 << 62)
    assert_equal(
        _refusal(far^),
        "XLSX_ZIP_CORRUPT: the directory's offset is 4611686018427387904, past"
        " any file",
    )


def test_zip64_extra_field() raises:
    var missing = _zip64()
    _set16(missing, 111, 0x0002)
    assert_equal(
        _refusal(missing^),
        "XLSX_ZIP_CORRUPT: directory entry 0: a size or offset is 0xFFFFFFFF"
        " and no zip64 extra field gives it",
    )
    var short = _zip64()
    _set16(short, 113, 8)
    assert_equal(
        _refusal(short^),
        "XLSX_ZIP_CORRUPT: directory entry 0: its zip64 extra field holds 8"
        " bytes, short of the 24 its markers need",
    )
    var past = _zip64()
    _set16(past, 113, 200)
    assert_equal(
        _refusal(past^),
        "XLSX_ZIP_CORRUPT: directory entry 0: an extra field of 200 bytes runs"
        " past the entry's extra area",
    )


def test_name_flagged_utf8_that_is_not() raises:
    var bad = _one(TestZipMember.stored("a.txt", _hello()).with_flags(ZIP_FLAG_UTF8))
    bad[40 + 46] = 0xFF
    assert_equal(
        _refusal(bad^),
        "XLSX_ZIP_CORRUPT: a member name flagged UTF-8 (bit 11) is not UTF-8",
    )


def test_encrypted() raises:
    assert_equal(
        _refusal(_one(TestZipMember.stored("a.txt", _hello()).with_flags(1))),
        "XLSX_ZIP_ENCRYPTED: member a.txt is encrypted (flag bit 0)",
    )


def test_unsupported_method() raises:
    assert_equal(
        _refusal(_one(TestZipMember("a.txt", _hello(), 12))),
        "XLSX_ZIP_METHOD_UNSUPPORTED: member a.txt is compressed with method"
        " 12; only stored (0) and deflate (8) are read",
    )


def test_local_header_disagrees() raises:
    assert_equal(
        _refusal(_one(TestZipMember.stored("a.txt", _hello()).with_local_name("b.txt"))),
        "XLSX_ZIP_CORRUPT: member a.txt: the local header's name differs from"
        " the directory's",
    )
    assert_equal(
        _refusal(_one(TestZipMember.stored("a.txt", _hello()).with_local_name("ab.txt"))),
        "XLSX_ZIP_CORRUPT: member a.txt: the local header's name differs from"
        " the directory's",
    )
    assert_equal(
        _refusal(_one(TestZipMember.deflated("a.txt", _hello()).with_local_method(0))),
        "XLSX_ZIP_CORRUPT: member a.txt: the local header says method 0, the"
        " directory 8",
    )
    assert_equal(
        _refusal(
            _one(TestZipMember.stored("a.txt", _hello()).with_local_crc32(0x12345678))
        ),
        "XLSX_ZIP_CORRUPT: member a.txt: the local header's CRC-32 0x12345678"
        " differs from the directory's 0x3610a686",
    )
    var compressed = _stored()
    _set32(compressed, 18, 6)
    assert_equal(
        _refusal(compressed^),
        "XLSX_ZIP_CORRUPT: member a.txt: the local header's sizes (6, 5)"
        " differ from the directory's (5, 5)",
    )
    var uncompressed = _stored()
    _set32(uncompressed, 22, 6)
    assert_equal(
        _refusal(uncompressed^),
        "XLSX_ZIP_CORRUPT: member a.txt: the local header's sizes (5, 6)"
        " differ from the directory's (5, 5)",
    )
    var sig = _stored()
    sig[0] = 0x51
    # The first bytes are checked before the end record is read, so the
    # local header's signature is changed where the magic is not read: a
    # second member's.
    var a = TestZipArchive()
    a.add(TestZipMember.stored("a.txt", _hello()))
    a.add(TestZipMember.stored("b.txt", _hello()))
    var second = a.bytes()
    second[40] = 0x51
    assert_equal(
        _refusal(second^),
        "XLSX_ZIP_CORRUPT: member b.txt: no local header at 40 (signature"
        " 0x4034b51)",
    )
    assert_equal(
        _refusal(sig^),
        "XLSX_NOT_A_ZIP: the file starts with [51 4B 03 04], neither a zip"
        " (50 4B 03 04) nor an OLE2 compound file",
    )


def test_member_runs_past_the_directory() raises:
    var header = _stored()
    _set32(header, 40 + 42, 20)
    assert_equal(
        _refusal(header^),
        "XLSX_ZIP_CORRUPT: member a.txt: its local header at 20 runs past the"
        " directory's start at 40",
    )
    var data = _one(TestZipMember.stored("a.txt", _hello()).with_data_descriptor())
    _set32(data, 56 + 20, 30)
    assert_equal(
        _refusal(data^),
        "XLSX_ZIP_CORRUPT: member a.txt: its 30 bytes of data at 35 run past"
        " the directory's start at 56",
    )


def test_size_mismatch() raises:
    assert_equal(
        _refusal(_one(TestZipMember.stored("a.txt", _hello()).with_declared_size(6))),
        "XLSX_ZIP_CORRUPT: member a.txt is stored in 5 bytes and declares 6",
    )
    assert_equal(
        _refusal(_one(TestZipMember.deflated("a.txt", _hello()).with_declared_size(9))),
        "XLSX_ZIP_CORRUPT: member a.txt inflates to 5 bytes, short of its"
        " declared 9",
    )
    # Declared 3: the stream fills the 4-byte buffer and is not done.
    assert_equal(
        _refusal(_one(TestZipMember.deflated("a.txt", _hello()).with_declared_size(3))),
        "XLSX_ZIP_CORRUPT: member a.txt inflates past its declared size of 3"
        " bytes",
    )
    # Declared 4: the stream ends having written the 5th byte.
    assert_equal(
        _refusal(_one(TestZipMember.deflated("a.txt", _hello()).with_declared_size(4))),
        "XLSX_ZIP_CORRUPT: member a.txt inflates past its declared size of 4"
        " bytes",
    )
    # Bytes that do not compress are deflated as a stored block, which libz
    # finishes in the same call that fills the buffer: the stream ends having
    # written one byte more than declared.
    var noise = List[UInt8]()
    var x = 7
    for _ in range(100):
        x = (x * 1103515245 + 12345) % 2147483648
        noise.append(UInt8((x >> 16) & 0xFF))
    assert_equal(
        _refusal(_one(TestZipMember.deflated("a.txt", noise^).with_declared_size(99))),
        "XLSX_ZIP_CORRUPT: member a.txt inflates past its declared size of 99"
        " bytes",
    )
    assert_equal(
        _refusal(
            _one(TestZipMember.deflated("a.txt", _hello()).with_declared_size(7225))
        ),
        "XLSX_ZIP_CORRUPT: member a.txt declares 7225 bytes from 7 compressed"
        " bytes, more than deflate can produce (1032 to 1)",
    )


def test_member_too_large_to_read_whole() raises:
    # 4,200,000 compressed bytes may inflate to 4 GiB under the 1,032 to 1
    # bound; a declared size of 4 GiB is refused before any buffer is made.
    var noise = List[UInt8](capacity=4_200_000)
    var x = 11
    for _ in range(4_200_000):
        x = (x * 1103515245 + 12345) % 2147483648
        noise.append(UInt8((x >> 16) & 0xFF))
    var a = TestZipArchive()
    a.zip64 = True
    a.add(TestZipMember.deflated("big.xml", noise^).with_declared_size(1 << 32))
    assert_equal(
        _refusal(a.bytes()),
        "XLSX_ZIP_CORRUPT: member big.xml declares 4294967296 bytes, more than"
        " one whole read inflates (4294967294)",
    )


def test_deflate_stream_and_compressed_size_disagree() raises:
    var cut = _one(TestZipMember.deflated("a.txt", _hello()).with_data_descriptor())
    _set32(cut, 58 + 20, 5)
    assert_equal(
        _refusal(cut^),
        "XLSX_ZIP_CORRUPT: member a.txt: its 5 compressed bytes end before its"
        " deflate stream does",
    )
    var long = _one(TestZipMember.deflated("a.txt", _hello()).with_data_descriptor())
    _set32(long, 58 + 20, 9)
    assert_equal(
        _refusal(long^),
        "XLSX_ZIP_CORRUPT: member a.txt: its deflate stream ends 2 bytes before"
        " its compressed size of 9",
    )
    var corrupt = _one(TestZipMember.deflated("a.txt", _hello()))
    corrupt[35] = 0xFF
    assert_equal(
        _refusal(corrupt^),
        "XLSX_ZIP_CORRUPT: member a.txt: its deflate stream is corrupt (zlib"
        " inflate rc=-3)",
    )
    # An empty deflate member whose directory says it has no compressed
    # bytes: inflate gets no input at all (libz answers Z_BUF_ERROR). Its
    # directory entry starts at 30 + 5 + 2 (the empty stream) + 16.
    var nothing = _one(
        TestZipMember.deflated("e.txt", List[UInt8]()).with_data_descriptor()
    )
    _set32(nothing, 53 + 20, 0)
    assert_equal(
        _refusal(nothing^),
        "XLSX_ZIP_CORRUPT: member e.txt: its 0 compressed bytes end before its"
        " deflate stream does",
    )


def test_crc_mismatch() raises:
    assert_equal(
        _refusal(
            _one(TestZipMember.stored("a.txt", _hello()).with_declared_crc32(0xDEADBEEF))
        ),
        "XLSX_ZIP_CORRUPT: member a.txt: its data has CRC-32 0x3610a686, the"
        " directory declares 0xdeadbeef",
    )
    assert_equal(
        _refusal(
            _one(TestZipMember.deflated("a.txt", _hello()).with_declared_crc32(0))
        ),
        "XLSX_ZIP_CORRUPT: member a.txt: its data has CRC-32 0x3610a686, the"
        " directory declares 0x0",
    )


def test_short_read() raises:
    # A file larger than the tail window: its first bytes are read with
    # read_at, which here returns one byte fewer than asked.
    var big = List[UInt8](length=ZIP_TAIL_WINDOW + 10, fill=UInt8(7))
    assert_equal(
        _refusal(_one(TestZipMember.stored("big.bin", big^)), 1),
        "XLSX_ZIP_CORRUPT: the first bytes: a read of 8 bytes at offset 0"
        " returned 7",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
