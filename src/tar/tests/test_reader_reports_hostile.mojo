# =============================================================================
# tar/tests/test_reader_reports_hostile.mojo — the reader reports, it does
# not act.
# =============================================================================
#
# Holds that the reader gives each entry's kind, path, link target, mode and
# size exactly as the archive holds them and applies no rule of its own: a
# `..` path (in a header and in a long-name record), an absolute path, a
# symlink and a hard link whose targets leave the tree, set-id bits, a
# device, a fifo, a PAX record (reported as an entry, not applied), an old
# regular file (type NUL), a type no standard names, a directory and a
# symlink with data, and a path that is not UTF-8. Holds too that `data`
# gives each entry's own bytes, and that the reader reads past an entry's
# data, whatever its kind, to the next header.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tar import (
    TarEntry,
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


def _entries(var archive: List[UInt8]) raises -> List[TarEntry]:
    var reader = TarReader(archive^)
    var out = List[TarEntry]()
    while True:
        var next = reader.next()
        if not next:
            break
        out.append(next.value().copy())
    return out^


def _add(
    mut out: List[UInt8],
    path: String,
    kind: TarKind,
    mode: Int,
    link: String = "",
    data: String = "",
) raises:
    var body = _bytes(data)
    write_entry(out, TarHeader(path, kind, mode, link=link), Span(body))


def _raw_header(name: List[UInt8], typeflag: Int) -> List[UInt8]:
    """A ustar header block for an empty entry named `name` (at most 100
    bytes, any bytes), with a valid checksum."""
    var h = List[UInt8](length=512, fill=0)
    for i in range(len(name)):
        h[i] = name[i]
    var fields = _bytes("0000644\0" + "0000000\0" + "0000000\0")
    for i in range(len(fields)):
        h[100 + i] = fields[i]
    var numbers = _bytes("00000000000\0" + "00000000000\0")
    for i in range(len(numbers)):
        h[124 + i] = numbers[i]
    h[156] = UInt8(typeflag)
    var magic = _bytes("ustar\0" + "00")
    for i in range(len(magic)):
        h[257 + i] = magic[i]
    var sum = 8 * 32
    for i in range(512):
        if i < 148 or i >= 156:
            sum += Int(h[i])
    var digits = _bytes(String(_octal6(sum), "\0 "))
    for i in range(8):
        h[148 + i] = digits[i]
    return h^


def _octal6(value: Int) -> String:
    var out = String()
    var v = value
    for _ in range(6):
        out = String(chr(48 + v % 8), out)
        v //= 8
    return out


def test_dotdot_and_absolute_paths_and_escaping_targets_are_reported_unchanged() raises:
    var out = List[UInt8]()
    _add(out, "../escape", TarKind.REGULAR, 0o644, data="x")
    _add(out, "a/../../b", TarKind.DIRECTORY, 0o755)
    _add(out, "/etc/passwd", TarKind.REGULAR, 0o644)
    _add(out, "link", TarKind.SYMLINK, 0o777, link="../../outside")
    _add(out, "hard", TarKind.HARD_LINK, 0o644, link="/etc/shadow")
    var deep_up = String("../") * 40 + "x"
    _add(out, deep_up, TarKind.SYMLINK, 0o777, link=String("../") * 50)
    write_end(out)
    var got = _entries(out^)
    assert_equal(len(got), 6)
    assert_equal(got[0].path_text(), "../escape")
    assert_equal(got[0].kind, TarKind.REGULAR)
    assert_equal(got[0].size, 1)
    assert_equal(got[1].path_text(), "a/../../b")
    assert_equal(got[1].kind, TarKind.DIRECTORY)
    assert_equal(got[2].path_text(), "/etc/passwd")
    assert_equal(got[3].path_text(), "link")
    assert_equal(got[3].link_text(), "../../outside")
    assert_equal(got[3].kind, TarKind.SYMLINK)
    assert_equal(got[4].kind, TarKind.HARD_LINK)
    assert_equal(got[4].link_text(), "/etc/shadow")
    # Through long-name and long-link records.
    assert_equal(got[5].path_text(), deep_up)
    assert_equal(got[5].link_text(), String("../") * 50)


def test_modes_kinds_and_sizes_are_reported_as_written() raises:
    var out = List[UInt8]()
    _add(out, "suid", TarKind.REGULAR, 0o4755, data="#!")
    _add(out, "sticky", TarKind.DIRECTORY, 0o1777)
    _add(out, "null", TarKind.CHAR_DEVICE, 0o666)
    _add(out, "disk", TarKind.BLOCK_DEVICE, 0o660)
    _add(out, "pipe", TarKind.FIFO, 0o600)
    _add(out, "contig", TarKind.CONTIGUOUS, 0o644, data="c")
    _add(out, "pax", TarKind.PAX_HEADER, 0o644, data="13 path=evil\n")
    _add(out, "global", TarKind.PAX_GLOBAL, 0o644, data="9 a=bcd\n")
    _add(out, "odd", TarKind(ord("Z")), 0o644, data="zz")
    write_end(out)
    var got = _entries(out^)
    assert_equal(len(got), 9)
    assert_equal(got[0].mode, 0o4755)
    assert_equal(got[1].mode, 0o1777)
    assert_equal(got[2].kind, TarKind.CHAR_DEVICE)
    assert_equal(got[3].kind, TarKind.BLOCK_DEVICE)
    assert_equal(got[4].kind, TarKind.FIFO)
    assert_equal(got[5].kind, TarKind.CONTIGUOUS)
    # A PAX record is an entry of its own: its `path` is not applied to the
    # next entry.
    assert_equal(got[6].kind, TarKind.PAX_HEADER)
    assert_equal(got[6].size, 13)
    assert_equal(got[7].kind, TarKind.PAX_GLOBAL)
    assert_equal(got[7].path_text(), "global")
    assert_equal(got[8].kind.typeflag, ord("Z"))
    assert_equal(got[8].path_text(), "odd")
    assert_equal(got[8].size, 2)


def test_data_gives_each_entrys_own_bytes() raises:
    var out = List[UInt8]()
    _add(out, "one", TarKind.REGULAR, 0o644, data="first file")
    _add(out, "pax", TarKind.PAX_HEADER, 0o644, data="13 path=evil\n")
    _add(out, "two", TarKind.REGULAR, 0o644, data=String("y") * 600)
    write_end(out)
    var reader = TarReader(out^)
    var texts = List[String]()
    while True:
        var next = reader.next()
        if not next:
            break
        var entry = next.value().copy()
        var data = reader.data(entry)
        var copy = List[UInt8](capacity=len(data))
        for i in range(len(data)):
            copy.append(data[i])
        texts.append(String(from_utf8_lossy=copy))
    assert_equal(len(texts), 3)
    assert_equal(texts[0], "first file")
    assert_equal(texts[1], "13 path=evil\n")
    assert_equal(texts[2], String("y") * 600)


def test_a_directory_and_a_symlink_with_data_are_reported_and_skipped() raises:
    var out = List[UInt8]()
    _add(out, "dir", TarKind.DIRECTORY, 0o755, data="hidden")
    _add(out, "sym", TarKind.SYMLINK, 0o777, link="t", data=String("s") * 513)
    _add(out, "after", TarKind.REGULAR, 0o644)
    write_end(out)
    var got = _entries(out^)
    assert_equal(len(got), 3)
    assert_equal(got[0].size, 6)
    assert_equal(got[1].size, 513)
    assert_equal(got[2].path_text(), "after")
    assert_equal(got[2].data_offset, 512 * 6)


def test_an_old_regular_file_and_a_path_that_is_not_utf8_are_reported() raises:
    var name = List[UInt8]()
    name.append(UInt8(ord("a")))
    name.append(UInt8(0xFF))
    name.append(UInt8(ord(".")))
    name.append(UInt8(ord(".")))
    var archive = _raw_header(name, 0)
    archive.extend(List[UInt8](length=1024, fill=0))
    var got = _entries(archive^)
    assert_equal(len(got), 1)
    assert_equal(got[0].kind.typeflag, 0)
    assert_equal(len(got[0].path), 4)
    assert_equal(Int(got[0].path[1]), 0xFF)
    assert_equal(got[0].path_text(), String("a", chr(0xFFFD), ".."))
    assert_equal(len(got[0].link), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
