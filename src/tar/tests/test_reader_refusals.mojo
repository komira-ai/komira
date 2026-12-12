# =============================================================================
# tar/tests/test_reader_refusals.mojo — what the reader refuses as a broken
# archive, and the ends it accepts.
# =============================================================================
#
# Holds that the reader refuses, with the kind, the byte offset of the
# header concerned and the text: an archive that ends inside a header or
# inside an entry's data; a header whose checksum does not match its bytes,
# or is no number; a size that is not octal, is empty, or is a negative or
# too large base-256 number. Holds that it reads a size padded with spaces
# and a base-256 size; that it joins a POSIX ustar `prefix` to the name and
# ignores those bytes in a GNU header; that it ends at the first zero block,
# at the end of the bytes with no end blocks, and on an empty archive; and
# that once ended it stays ended.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tar import (
    TarEntry,
    TarError,
    TarErrorKind,
    TarFormat,
    TarHeader,
    TarKind,
    TarReader,
    write_end,
    write_entry,
)


def _bytes(text: String) -> List[UInt8]:
    var view = text.as_bytes()
    var out = List[UInt8](capacity=len(view))
    for i in range(len(view)):
        out.append(view[i])
    return out^


def _file(path: String, data: String, format: TarFormat = TarFormat.GNU) raises -> List[UInt8]:
    var out = List[UInt8]()
    var body = _bytes(data)
    write_entry(out, TarHeader(path, TarKind.REGULAR, 0o644), Span(body), format)
    return out^


def _put(mut archive: List[UInt8], at: Int, text: String):
    var b = _bytes(text)
    for i in range(len(b)):
        archive[at + i] = b[i]


def _reseal(mut archive: List[UInt8], at: Int):
    """Writes the checksum of the header at `at` again after an edit."""
    var sum = 8 * 32
    for i in range(512):
        if i < 148 or i >= 156:
            sum += Int(archive[at + i])
    var digits = String()
    var v = sum
    for _ in range(6):
        digits = String(chr(48 + v % 8), digits)
        v //= 8
    _put(archive, at + 148, String(digits, "\0 "))


def _head(archive: List[UInt8], count: Int) -> List[UInt8]:
    """The first `count` bytes of `archive`."""
    var out = List[UInt8](capacity=count)
    for i in range(count):
        out.append(archive[i])
    return out^


def _entries(var archive: List[UInt8]) raises TarError -> List[TarEntry]:
    var reader = TarReader(archive^)
    var out = List[TarEntry]()
    while True:
        var next = reader.next()
        if not next:
            break
        out.append(next.value().copy())
    return out^


def _refusal(var archive: List[UInt8]) raises -> TarError:
    try:
        _ = _entries(archive^)
    except e:
        return e^
    raise Error("the archive was read without a refusal")


def test_an_archive_that_ends_inside_a_header_is_refused() raises:
    var archive = _file("f", "")
    for _ in range(188):
        archive.append(1)
    var e = _refusal(archive^)
    assert_equal(e.kind, TarErrorKind.TRUNCATED)
    assert_equal(e.offset.value(), 512)
    assert_equal(
        String(e), "tar: the archive ends inside a header, at byte 512"
    )


def test_an_archive_that_ends_inside_an_entrys_data_is_refused() raises:
    var archive = _head(_file("f", "0123456789"), 512 + 9)
    var e = _refusal(archive^)
    assert_equal(e.kind, TarErrorKind.TRUNCATED)
    assert_equal(e.offset.value(), 0)
    assert_equal(
        String(e),
        "tar: the archive ends inside the 10 bytes of data of an entry, at byte 0",
    )


def test_data_that_ends_at_the_last_byte_is_read() raises:
    # No padding and no end blocks after the data: the bytes end with it.
    var archive = _head(_file("f", "0123456789"), 512 + 10)
    var got = _entries(archive^)
    assert_equal(len(got), 1)
    assert_equal(got[0].size, 10)


def test_a_checksum_that_does_not_match_is_refused() raises:
    var archive = _file("f", "")
    archive[0] = UInt8(ord("g"))
    var e = _refusal(archive^)
    assert_equal(e.kind, TarErrorKind.BAD_CHECKSUM)
    assert_equal(e.offset.value(), 0)
    assert_equal(
        String(e),
        "tar: the header's checksum does not match its bytes, at byte 0",
    )
    var garbled = _file("f", "")
    _put(garbled, 148, "zzzzzz\0 ")
    assert_equal(_refusal(garbled^).kind, TarErrorKind.BAD_CHECKSUM)


def test_a_size_that_is_not_a_number_is_refused() raises:
    var digit = _file("f", "")
    _put(digit, 124, "00000000009\0")
    _reseal(digit, 0)
    var e = _refusal(digit^)
    assert_equal(e.kind, TarErrorKind.BAD_NUMBER)
    assert_equal(
        String(e), "tar: the size field is not a number, at byte 0"
    )
    var empty = _file("f", "")
    _put(empty, 124, "\0\0\0\0\0\0\0\0\0\0\0\0")
    _reseal(empty, 0)
    assert_equal(_refusal(empty^).kind, TarErrorKind.BAD_NUMBER)
    var spaces = _file("f", "")
    _put(spaces, 124, "           \0")
    _reseal(spaces, 0)
    assert_equal(_refusal(spaces^).kind, TarErrorKind.BAD_NUMBER)
    var mode = _file("f", "")
    _put(mode, 100, "0000-44\0")
    _reseal(mode, 0)
    var m = _refusal(mode^)
    assert_equal(m.kind, TarErrorKind.BAD_NUMBER)
    assert_equal(String(m), "tar: the mode field is not a number, at byte 0")


def test_a_size_padded_with_spaces_is_read() raises:
    var archive = _file("f", "abc")
    _put(archive, 124, "        3 \0 ")
    _reseal(archive, 0)
    var got = _entries(archive^)
    assert_equal(got[0].size, 3)
    # A tab before and a line end after are white space too.
    var tabbed = _file("f", "abc")
    _put(tabbed, 124, "\t\t\t\t\t\t\t\t3\n\0 ")
    _reseal(tabbed, 0)
    assert_equal(_entries(tabbed^)[0].size, 3)
    # Twelve digits and no NUL: the whole field is the number.
    var full = _file("f", "abc")
    _put(full, 124, "000000000003")
    _reseal(full, 0)
    assert_equal(_entries(full^)[0].size, 3)


def test_base256_sizes_are_read_and_negative_or_too_large_ones_refused() raises:
    var archive = _file("f", "abcde")
    # 0x80, then ten zero bytes, then 5.
    archive[124] = 0x80
    for i in range(125, 135):
        archive[i] = 0
    archive[135] = 5
    _reseal(archive, 0)
    var got = _entries(archive^)
    assert_equal(got[0].size, 5)
    var negative = _file("f", "")
    negative[124] = 0xC0
    _reseal(negative, 0)
    assert_equal(_refusal(negative^).kind, TarErrorKind.BAD_NUMBER)
    var large = _file("f", "")
    large[124] = 0x80
    large[125] = 0x01
    for i in range(126, 136):
        large[i] = 0
    _reseal(large, 0)
    assert_equal(_refusal(large^).kind, TarErrorKind.BAD_NUMBER)
    # The largest size a 64-bit signed count holds, and the archive is
    # short of it.
    var top = _file("f", "")
    for i in range(124, 128):
        top[i] = 0
    top[124] = 0x80
    top[128] = 0x7F
    for i in range(129, 136):
        top[i] = 0xFF
    _reseal(top, 0)
    assert_equal(_refusal(top^).kind, TarErrorKind.TRUNCATED)


def test_a_ustar_prefix_is_joined_and_gnu_ignores_those_bytes() raises:
    var ustar = _file("name", "", TarFormat.USTAR)
    _put(ustar, 345, "pre/fix")
    _reseal(ustar, 0)
    assert_equal(_entries(ustar^)[0].path_text(), "pre/fix/name")
    var gnu = _file("name", "")
    _put(gnu, 345, "pre/fix")
    _reseal(gnu, 0)
    assert_equal(_entries(gnu^)[0].path_text(), "name")
    # A ustar magic with another version is not POSIX ustar.
    var other = _file("name", "", TarFormat.USTAR)
    _put(other, 263, "01")
    _put(other, 345, "pre")
    _reseal(other, 0)
    assert_equal(_entries(other^)[0].path_text(), "name")


def test_the_reader_ends_at_a_zero_block_at_the_end_and_stays_ended() raises:
    # A zero block, then bytes that would be a refusal if they were read.
    var archive = _file("a", "x")
    archive.extend(List[UInt8](length=512, fill=0))
    for _ in range(100):
        archive.append(7)
    var reader = TarReader(archive^)
    assert_true(Bool(reader.next()))
    assert_false(Bool(reader.next()))
    assert_false(Bool(reader.next()))
    # No end blocks.
    var bare = _file("a", "x")
    bare.extend(_file("b", "y"))
    assert_equal(len(_entries(bare^)), 2)
    # Nothing at all.
    assert_equal(len(_entries(List[UInt8]())), 0)
    # Both end blocks.
    var ended = _file("a", "x")
    write_end(ended)
    assert_equal(len(_entries(ended^)), 1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
