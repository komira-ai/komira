# =============================================================================
# What zip_testing writes and serves. The writer's archive of a stored and a
# deflate member equals a copy encoded by hand from APPNOTE.TXT byte for
# byte; a data descriptor, the zip64 records and extra fields, an extra
# field of the test's own, the lies of each `with_*` option and the comment
# are checked at their offsets. MemoryFileSystem: put and replace, list,
# open, read_at and prefetched ranges with their bounds, the tail read under
# a window shorter and longer than the file, file_size, is_dir, short reads,
# clones, and the refusal of every write and of directories.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from fs.file_system import WriteMode
from zip_testing import (
    ZIP_METHOD_DEFLATE,
    ZIP_METHOD_STORED,
    MemoryFileSystem,
    TestZipArchive,
    TestZipMember,
    put_u16,
    put_u32,
    put_u64,
)


def _text(s: String) -> List[UInt8]:
    var out = List[UInt8]()
    var b = s.as_bytes()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _u16(b: List[UInt8], at: Int) -> Int:
    return Int(b[at]) | (Int(b[at + 1]) << 8)


def _u32(b: List[UInt8], at: Int) -> Int:
    return _u16(b, at) | (_u16(b, at + 2) << 16)


def _u64(b: List[UInt8], at: Int) -> Int:
    return _u32(b, at) | (_u32(b, at + 4) << 32)


def _assert_bytes(got: List[UInt8], want: List[UInt8]) raises:
    assert_equal(len(got), len(want), "length")
    for i in range(len(want)):
        if got[i] != want[i]:
            assert_equal(Int(got[i]), Int(want[i]), "byte " + String(i))


def test_little_endian_puts() raises:
    var b = List[UInt8]()
    put_u16(b, 0x0102)
    put_u32(b, 0x03040506)
    put_u64(b, 0x0708090A0B0C0D0E)
    var want: List[UInt8] = [
        0x02, 0x01, 0x06, 0x05, 0x04, 0x03,
        0x0E, 0x0D, 0x0C, 0x0B, 0x0A, 0x09, 0x08, 0x07,
    ]
    _assert_bytes(b, want)


def test_stored_and_deflate_members_byte_for_byte() raises:
    # fmt: off
    var want: List[UInt8] = [
        0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x21, 0x00, 0x86, 0xA6, 0x10, 0x36, 0x05, 0x00,
        0x00, 0x00, 0x05, 0x00, 0x00, 0x00, 0x05, 0x00, 0x00, 0x00,
        0x61, 0x2E, 0x74, 0x78, 0x74,
        0x68, 0x65, 0x6C, 0x6C, 0x6F,
        0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00, 0x08, 0x00,
        0x00, 0x00, 0x21, 0x00, 0x86, 0xA6, 0x10, 0x36, 0x07, 0x00,
        0x00, 0x00, 0x05, 0x00, 0x00, 0x00, 0x05, 0x00, 0x00, 0x00,
        0x62, 0x2E, 0x74, 0x78, 0x74,
        0xCB, 0x48, 0xCD, 0xC9, 0xC9, 0x07, 0x00,
        0x50, 0x4B, 0x01, 0x02, 0x14, 0x00, 0x14, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x21, 0x00, 0x86, 0xA6, 0x10, 0x36,
        0x05, 0x00, 0x00, 0x00, 0x05, 0x00, 0x00, 0x00, 0x05, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x61, 0x2E, 0x74, 0x78, 0x74,
        0x50, 0x4B, 0x01, 0x02, 0x14, 0x00, 0x14, 0x00, 0x00, 0x00,
        0x08, 0x00, 0x00, 0x00, 0x21, 0x00, 0x86, 0xA6, 0x10, 0x36,
        0x07, 0x00, 0x00, 0x00, 0x05, 0x00, 0x00, 0x00, 0x05, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x28, 0x00, 0x00, 0x00,
        0x62, 0x2E, 0x74, 0x78, 0x74,
        0x50, 0x4B, 0x05, 0x06, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00,
        0x02, 0x00, 0x66, 0x00, 0x00, 0x00, 0x52, 0x00, 0x00, 0x00,
        0x00, 0x00,
    ]
    # fmt: on
    var a = TestZipArchive()
    a.add(TestZipMember.stored("a.txt", _text("hello")))
    a.add(TestZipMember.deflated("b.txt", _text("hello")))
    _assert_bytes(a.bytes(), want)
    assert_equal(Int(ZIP_METHOD_STORED), 0)
    assert_equal(Int(ZIP_METHOD_DEFLATE), 8)


def test_empty_archive_and_comment() raises:
    var a = TestZipArchive()
    var empty = a.bytes()
    var want: List[UInt8] = [
        0x50, 0x4B, 0x05, 0x06, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    ]
    _assert_bytes(empty, want)
    a.comment = _text("hi")
    var commented = a.bytes()
    assert_equal(len(commented), 24)
    assert_equal(_u16(commented, 20), 2)
    assert_equal(Int(commented[22]), 0x68)
    a.comment = List[UInt8](length=65536, fill=UInt8(0x20))
    var message = String()
    try:
        _ = a.bytes()
    except e:
        message = String(e)
    assert_equal(message, "TestZipArchive: a comment of 65536 bytes is longer than 65535")


def test_data_descriptor() raises:
    var a = TestZipArchive()
    a.add(TestZipMember.stored("a.txt", _text("hello")).with_data_descriptor())
    var b = a.bytes()
    # The local header: flag bit 3, CRC-32 and sizes zero.
    assert_equal(_u16(b, 6), 0x0008)
    assert_equal(_u32(b, 14), 0)
    assert_equal(_u32(b, 18), 0)
    assert_equal(_u32(b, 22), 0)
    # The descriptor after the data: signature, CRC-32, sizes.
    assert_equal(_u32(b, 40), 0x08074B50)
    assert_equal(_u32(b, 44), 0x3610A686)
    assert_equal(_u32(b, 48), 5)
    assert_equal(_u32(b, 52), 5)
    # The directory entry carries the flag and the true values.
    assert_equal(_u32(b, 56), 0x02014B50)
    assert_equal(_u16(b, 56 + 8), 0x0008)
    assert_equal(_u32(b, 56 + 16), 0x3610A686)
    assert_equal(_u32(b, 56 + 20), 5)


def test_zip64_records() raises:
    var a = TestZipArchive()
    a.zip64 = True
    a.add(TestZipMember.stored("a.txt", _text("hello")))
    var b = a.bytes()
    assert_equal(len(b), 237)
    # Local header: version 45, sizes marked, a zip64 field of both sizes.
    assert_equal(_u16(b, 4), 45)
    assert_equal(_u32(b, 18), 0xFFFFFFFF)
    assert_equal(_u32(b, 22), 0xFFFFFFFF)
    assert_equal(_u16(b, 28), 20)
    assert_equal(_u16(b, 35), 0x0001)
    assert_equal(_u16(b, 37), 16)
    assert_equal(_u64(b, 39), 5)
    assert_equal(_u64(b, 47), 5)
    # Directory entry at 60: sizes and offset marked, a zip64 field of all
    # three.
    assert_equal(_u32(b, 60), 0x02014B50)
    assert_equal(_u32(b, 60 + 20), 0xFFFFFFFF)
    assert_equal(_u32(b, 60 + 24), 0xFFFFFFFF)
    assert_equal(_u32(b, 60 + 42), 0xFFFFFFFF)
    assert_equal(_u16(b, 60 + 30), 28)
    assert_equal(_u16(b, 111), 0x0001)
    assert_equal(_u16(b, 113), 24)
    assert_equal(_u64(b, 115), 5)
    assert_equal(_u64(b, 123), 5)
    assert_equal(_u64(b, 131), 0)
    # zip64 end record at 139: size 44, one entry, a 79-byte directory at
    # 60; the locator at 195 points to it; the end record at 215 is marked.
    assert_equal(_u32(b, 139), 0x06064B50)
    assert_equal(_u64(b, 139 + 4), 44)
    assert_equal(_u64(b, 139 + 32), 1)
    assert_equal(_u64(b, 139 + 40), 79)
    assert_equal(_u64(b, 139 + 48), 60)
    assert_equal(_u32(b, 195), 0x07064B50)
    assert_equal(_u64(b, 195 + 8), 139)
    assert_equal(_u32(b, 195 + 16), 1)
    assert_equal(_u32(b, 215), 0x06054B50)
    assert_equal(_u16(b, 215 + 10), 0xFFFF)
    assert_equal(_u32(b, 215 + 12), 0xFFFFFFFF)
    assert_equal(_u32(b, 215 + 16), 0xFFFFFFFF)


def test_zip64_with_data_descriptor_and_extra_field() raises:
    var a = TestZipArchive()
    a.zip64 = True
    var body: List[UInt8] = [1, 2, 3]
    a.add(
        TestZipMember.stored("a.txt", _text("hello"))
        .with_data_descriptor()
        .with_extra_field(0x5455, body)
    )
    var b = a.bytes()
    # Local: our field (7 bytes) then a zip64 field of two zero sizes.
    assert_equal(_u16(b, 28), 7 + 20)
    assert_equal(_u16(b, 35), 0x5455)
    assert_equal(_u16(b, 37), 3)
    assert_equal(Int(b[41]), 3)
    assert_equal(_u16(b, 42), 0x0001)
    assert_equal(_u64(b, 46), 0)
    # Data at 62, then a descriptor with 8-byte sizes.
    var d = 35 + 27 + 5
    assert_equal(_u32(b, d), 0x08074B50)
    assert_equal(_u64(b, d + 8), 5)
    assert_equal(_u64(b, d + 16), 5)
    # The directory entry carries our field too.
    var c = d + 24
    assert_equal(_u32(b, c), 0x02014B50)
    assert_equal(_u16(b, c + 30), 7 + 28)
    assert_equal(_u16(b, c + 46 + 5), 0x5455)


def test_headers_that_lie() raises:
    var a = TestZipArchive()
    a.add(
        TestZipMember.stored("a.txt", _text("hello"))
        .with_declared_crc32(0xDEADBEEF)
        .with_declared_size(9)
        .with_flags(0x0001)
        .with_flags(0x0800)
    )
    var b = a.bytes()
    assert_equal(_u16(b, 6), 0x0801)
    assert_equal(_u32(b, 14), 0xDEADBEEF)
    assert_equal(_u32(b, 18), 5)
    assert_equal(_u32(b, 22), 9)
    assert_equal(_u32(b, 40 + 16), 0xDEADBEEF)
    assert_equal(_u32(b, 40 + 24), 9)
    var c = TestZipArchive()
    c.add(
        TestZipMember.deflated("a.txt", _text("hello"))
        .with_local_name("b.txt")
        .with_local_method(0)
        .with_local_crc32(0x01020304)
    )
    b = c.bytes()
    assert_equal(_u16(b, 8), 0)
    assert_equal(_u32(b, 14), 0x01020304)
    assert_equal(Int(b[30]), 0x62)  # b.txt
    var central = 30 + 5 + 7
    assert_equal(_u16(b, central + 10), 8)
    assert_equal(_u32(b, central + 16), 0x3610A686)
    assert_equal(Int(b[central + 46]), 0x61)  # a.txt
    # A method other than 0 and 8 keeps the data as given.
    var d = TestZipArchive()
    d.add(TestZipMember("a.txt", _text("hello"), 12))
    b = d.bytes()
    assert_equal(_u16(b, 8), 12)
    assert_equal(_u32(b, 18), 5)
    assert_equal(Int(b[35]), 0x68)


def _fs() -> MemoryFileSystem:
    var fs = MemoryFileSystem()
    fs.put("a.bin", _text("0123456789"))
    fs.put("dir/b.bin", _text("xyz"))
    return fs^


def test_memory_fs_reads() raises:
    var fs = _fs()
    assert_equal(fs.file_size("a.bin"), 10)
    assert_false(fs.is_dir("a.bin"))
    assert_equal(fs.prefetch_depth(), 1)
    assert_true(fs.supports_random_read())
    var file = fs.open("a.bin")
    var buf = fs.read_at(file, Int64(3), Int64(4))
    assert_equal(buf.len(), 4)
    assert_equal(Int(buf.read_u8_at(0)), 0x33)
    assert_equal(Int(buf.read_u8_at(3)), 0x36)
    assert_equal(fs.read_at(file, Int64(10), Int64(0)).len(), 0)
    var ranges = List[Tuple[Int64, Int64]]()
    ranges.append((Int64(8), Int64(2)))
    ranges.append((Int64(0), Int64(1)))
    var got = fs.read_ranges_prefetched(file, ranges)
    assert_equal(len(got), 2)
    assert_equal(Int(got[0].read_u8_at(1)), 0x39)
    assert_equal(Int(got[1].read_u8_at(0)), 0x30)
    # A window under 8 bytes reads 8, as every conformer does.
    var tail = fs.read_footer("a.bin", 4)
    assert_equal(tail.offset, 2)
    assert_equal(tail.file_size, 10)
    assert_equal(len(tail.bytes), 8)
    assert_equal(Int(tail.bytes[0]), 0x32)
    var whole = fs.read_footer("dir/b.bin", 100)
    assert_equal(whole.offset, 0)
    assert_equal(len(whole.bytes), 3)
    var listed = fs.list("dir/")
    assert_equal(len(listed), 1)
    assert_equal(listed[0], "dir/b.bin")
    assert_equal(len(fs.list("")), 2)


def test_memory_fs_put_replaces_and_clone_copies() raises:
    var fs = _fs()
    var copy = fs.clone()
    fs.put("a.bin", _text("new"))
    assert_equal(fs.file_size("a.bin"), 3)
    assert_equal(len(fs.list("")), 2)
    assert_equal(copy.file_size("a.bin"), 10)


def test_memory_fs_short_reads() raises:
    var fs = _fs()
    fs.short_reads(3)
    var file = fs.open("a.bin")
    assert_equal(fs.read_at(file, Int64(0), Int64(5)).len(), 2)
    assert_equal(fs.read_at(file, Int64(0), Int64(2)).len(), 0)
    var ranges = List[Tuple[Int64, Int64]]()
    ranges.append((Int64(0), Int64(10)))
    assert_equal(fs.read_ranges_prefetched(file, ranges)[0].len(), 7)
    assert_equal(fs.clone().read_at(file, Int64(0), Int64(4)).len(), 1)


def test_memory_fs_refusals() raises:
    var fs = _fs()
    var file = fs.open("a.bin")
    var message = String()
    try:
        _ = fs.read_at(file, Int64(8), Int64(3))
    except e:
        message = String(e)
    assert_equal(message, "MemoryFileSystem: a.bin holds 10 bytes, not [8, 11)")
    message = String()
    try:
        _ = fs.read_at(file, Int64(-1), Int64(1))
    except e:
        message = String(e)
    assert_equal(message, "MemoryFileSystem: a.bin holds 10 bytes, not [-1, 0)")
    message = String()
    try:
        _ = fs.read_at(file, Int64(0), Int64(-1))
    except e:
        message = String(e)
    assert_equal(message, "MemoryFileSystem: a.bin holds 10 bytes, not [0, -1)")
    message = String()
    try:
        _ = fs.open("missing")
    except e:
        message = String(e)
    assert_equal(message, "MemoryFileSystem: no file missing")
    message = String()
    try:
        _ = fs.is_dir("dir")
    except e:
        message = String(e)
    assert_equal(message, "MemoryFileSystem: no file dir")
    message = String()
    try:
        _ = fs.list_dir_shallow("dir")
    except e:
        message = String(e)
    assert_equal(message, "MemoryFileSystem: no directory dir")
    message = String()
    try:
        _ = fs.open_write("c.bin", WriteMode.create_truncate())
    except e:
        message = String(e)
    assert_equal(message, "MemoryFileSystem: read-only (put c.bin instead)")
    message = String()
    var data = _text("x")
    try:
        _ = fs.write_at(file, Span[UInt8](data))
    except e:
        message = String(e)
    assert_equal(message, "MemoryFileSystem: read-only")
    message = String()
    try:
        _ = fs.pwrite_at(file, Int64(0), Span[UInt8](data))
    except e:
        message = String(e)
    assert_equal(message, "MemoryFileSystem: read-only")
    message = String()
    try:
        fs.close_write(fs.open("a.bin"))
    except e:
        message = String(e)
    assert_equal(message, "MemoryFileSystem: read-only")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
