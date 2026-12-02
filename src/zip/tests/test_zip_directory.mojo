# =============================================================================
# The directory `open_zip` reads: the end record found under a comment of 0
# bytes and of 65,535 bytes (one holding the end record's signature), an
# empty archive, zip64 sizes and offsets read from the zip64 end record and
# the zip64 extra fields (also after another extra field), data descriptors,
# a directory too large for the tail window, zip64 fields given only for the
# fields a directory entry marks, member names in UTF-8 and in
# code page 437, and `find` and `entry`.
#
# Archives come from zip_testing's writer and are read through its
# MemoryFileSystem.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from zip import (
    ZIP_FLAG_UTF8,
    ZIP_METHOD_DEFLATE,
    ZIP_METHOD_STORED,
    ZIP_TAIL_WINDOW,
    ZipArchive,
    decode_zip_name,
    open_zip,
)
from zip_testing import MemoryFileSystem, TestZipArchive, TestZipMember
from zlib import zlib_crc32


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


def _two_members(zip64: Bool, descriptor: Bool) raises -> List[UInt8]:
    var a = TestZipArchive()
    a.zip64 = zip64
    var first = TestZipMember.stored("a.txt", _text("hello"))
    var second = TestZipMember.deflated("dir/b.xml", _text("<b>hello hello hello</b>"))
    if descriptor:
        first = first^.with_data_descriptor()
        second = second^.with_data_descriptor()
    a.add(first^)
    a.add(second^)
    return a.bytes()


def _check_two(z: ZipArchive[MemoryFileSystem]) raises:
    assert_equal(len(z), 2)
    var a = z.entry(0)
    assert_equal(a.name, "a.txt")
    assert_equal(Int(a.method), Int(ZIP_METHOD_STORED))
    assert_equal(a.compressed_size, 5)
    assert_equal(a.uncompressed_size, 5)
    assert_equal(a.local_header_offset, 0)
    var hello = _text("hello")
    assert_equal(Int(a.crc32), Int(zlib_crc32(Span[UInt8](hello))))
    assert_false(a.is_encrypted())
    var b = z.entry(1)
    assert_equal(b.name, "dir/b.xml")
    assert_equal(Int(b.method), Int(ZIP_METHOD_DEFLATE))
    assert_equal(b.uncompressed_size, 24)
    assert_true(b.compressed_size > 0)
    assert_true(b.local_header_offset > a.local_header_offset)
    assert_equal(String(from_utf8=Span[UInt8](z.read(0))), "hello")
    assert_equal(String(from_utf8=Span[UInt8](z.read(1))), "<b>hello hello hello</b>")


def test_end_record_with_no_comment() raises:
    var z = _open(_two_members(False, False))
    _check_two(z)
    assert_false(z.entry(0).has_data_descriptor())


def test_end_record_under_the_longest_comment() raises:
    # The comment holds the end record's signature and a would-be record:
    # the reader takes the record whose comment reaches the end of the file.
    var a = TestZipArchive()
    a.add(TestZipMember.stored("a.txt", _text("hello")))
    a.add(TestZipMember.deflated("dir/b.xml", _text("<b>hello hello hello</b>")))
    var comment = List[UInt8](length=65535, fill=UInt8(0x20))
    comment[100] = 0x50
    comment[101] = 0x4B
    comment[102] = 0x05
    comment[103] = 0x06
    a.comment = comment^
    _check_two(_open(a.bytes()))


def test_empty_archive() raises:
    var z = _open(TestZipArchive().bytes())
    assert_equal(len(z), 0)
    assert_true(not z.find("a.txt"))


def test_zip64_sizes_and_offsets() raises:
    _check_two(_open(_two_members(True, False)))


def test_zip64_with_data_descriptors() raises:
    var z = _open(_two_members(True, True))
    _check_two(z)
    assert_true(z.entry(1).has_data_descriptor())


def test_data_descriptors() raises:
    var z = _open(_two_members(False, True))
    _check_two(z)
    assert_true(z.entry(0).has_data_descriptor())


def test_zip64_field_after_another_extra_field() raises:
    var a = TestZipArchive()
    a.zip64 = True
    var stamp: List[UInt8] = [1, 0, 0, 0, 0]
    a.add(TestZipMember.stored("a.txt", _text("hello")).with_extra_field(0x5455, stamp))
    var z = _open(a.bytes())
    assert_equal(z.entry(0).uncompressed_size, 5)
    assert_equal(String(from_utf8=Span[UInt8](z.read(0))), "hello")


def _set32(mut b: List[UInt8], at: Int, v: Int):
    for k in range(4):
        b[at + k] = UInt8((v >> (8 * k)) & 0xFF)


def test_zip64_fields_given_only_where_marked() raises:
    # One stored member "a.txt" = "hello", zip64: its directory entry starts
    # at 60, the end record at 215, and the zip64 field holds the
    # uncompressed size, the compressed size and the local header's offset,
    # in that order, each 8 bytes.
    var offset_in_header = _one_zip64()
    _set32(offset_in_header, 60 + 42, 0)  # the offset is no longer marked
    var z = _open(offset_in_header^)
    assert_equal(z.entry(0).local_header_offset, 0)
    assert_equal(String(from_utf8=Span[UInt8](z.read(0))), "hello")
    # Only the compressed size marked: it is the field's first value, which
    # is the uncompressed size's slot, equal here (5) since the member is
    # stored.
    var compressed_only = _one_zip64()
    _set32(compressed_only, 60 + 24, 5)
    _set32(compressed_only, 60 + 42, 0)
    z = _open(compressed_only^)
    assert_equal(z.entry(0).compressed_size, 5)
    assert_equal(z.entry(0).uncompressed_size, 5)
    assert_equal(String(from_utf8=Span[UInt8](z.read(0))), "hello")
    # Only the uncompressed size marked: the field's first value.
    var uncompressed_only = _one_zip64()
    _set32(uncompressed_only, 60 + 20, 5)
    _set32(uncompressed_only, 60 + 42, 0)
    z = _open(uncompressed_only^)
    assert_equal(z.entry(0).compressed_size, 5)
    assert_equal(z.entry(0).uncompressed_size, 5)
    assert_equal(String(from_utf8=Span[UInt8](z.read(0))), "hello")
    # The end record's two disk numbers as the 0xFFFF marker: the zip64
    # record's are read instead.
    var disks_marked = _one_zip64()
    disks_marked[215 + 4] = 0xFF
    disks_marked[215 + 5] = 0xFF
    disks_marked[215 + 6] = 0xFF
    disks_marked[215 + 7] = 0xFF
    z = _open(disks_marked^)
    assert_equal(len(z), 1)
    assert_equal(String(from_utf8=Span[UInt8](z.read(0))), "hello")
    # The end record giving the true count, not the marker, agrees.
    var counted = _one_zip64()
    counted[215 + 10] = 1
    counted[215 + 11] = 0
    z = _open(counted^)
    assert_equal(len(z), 1)


def _one_zip64() raises -> List[UInt8]:
    var a = TestZipArchive()
    a.zip64 = True
    a.add(TestZipMember.stored("a.txt", _text("hello")))
    return a.bytes()


def test_directory_larger_than_the_tail_window() raises:
    # 700 entries of 200-character names make a directory of more than
    # ZIP_TAIL_WINDOW bytes, so it is read with its own read_at.
    var a = TestZipArchive()
    var count = 700
    for i in range(count):
        var name = String(i) + "_"
        while name.byte_length() < 200:
            name += "x"
        a.add(TestZipMember.stored(name, _text(String(i))))
    var data = a.bytes()
    assert_true(len(data) > ZIP_TAIL_WINDOW + 46 * count)
    var z = _open(data^)
    assert_equal(len(z), count)
    assert_equal(String(from_utf8=Span[UInt8](z.read(0))), "0")
    assert_equal(String(from_utf8=Span[UInt8](z.read(count - 1))), String(count - 1))


def test_names_utf8_and_code_page_437() raises:
    var a = TestZipArchive()
    a.add(TestZipMember.stored("données/é.xml", _text("x")).with_flags(ZIP_FLAG_UTF8))
    var z = _open(a.bytes())
    assert_equal(z.entry(0).name, "données/é.xml")
    var raw: List[UInt8] = [0x61, 0x81, 0xE1, 0xB3, 0xFF, 0x2F]
    assert_equal(decode_zip_name(Span[UInt8](raw), 0), "aüß│" + chr(0xA0) + "/")
    var utf8: List[UInt8] = [0xC3, 0xA9]
    assert_equal(decode_zip_name(Span[UInt8](utf8), ZIP_FLAG_UTF8), "é")
    assert_equal(decode_zip_name(Span[UInt8](utf8), 0), "├⌐")


def test_find_and_entry() raises:
    var a = TestZipArchive()
    a.add(TestZipMember.stored("a.txt", _text("1")))
    a.add(TestZipMember.stored("b.txt", _text("2")))
    a.add(TestZipMember.stored("a.txt", _text("3")))
    var z = _open(a.bytes())
    assert_equal(z.find("b.txt").value(), 1)
    assert_equal(z.find("a.txt").value(), 0)  # the first of two
    assert_true(not z.find("c.txt"))
    var message = String()
    try:
        _ = z.entry(3)
    except e:
        message = String(e)
    assert_equal(message, "ZipArchive: no member 3 in an archive of 3")
    message = String()
    try:
        _ = z.read(-1)
    except e:
        message = String(e)
    assert_equal(message, "ZipArchive: no member -1 in an archive of 3")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
