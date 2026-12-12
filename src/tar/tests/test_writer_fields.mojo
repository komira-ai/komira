# =============================================================================
# tar/tests/test_writer_fields.mojo — the header the writer writes, in
# either format, and what it refuses.
# =============================================================================
#
# Holds that the writer writes the GNU magic (`ustar `, ` \0`) or the POSIX
# ustar one (`ustar\0`, `00`); that a ustar path over 100 bytes is split at
# its last `/` that leaves a prefix of at most 155 bytes, and is refused when
# no split fits (prefix of 156, name of 101, no `/`) or its target is over
# 100 bytes; that owner and time go in octal up to the field's width and as
# a base-256 number from there, as the Rust `tar` crate writes them; that
# data is padded to a block; and that an empty path, a NUL in a path or a
# target, a mode over 0o7777 and a negative owner or time are refused with
# nothing written. Holds too the names `TarKind` and `TarErrorKind` write.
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


def _text(bytes: List[UInt8], start: Int, count: Int) -> String:
    var out = List[UInt8](capacity=count)
    for i in range(start, start + count):
        out.append(bytes[i])
    return String(from_utf8_lossy=out)


def _write(header: TarHeader, format: TarFormat) raises -> List[UInt8]:
    var out = List[UInt8]()
    var none = List[UInt8]()
    write_entry(out, header, Span(none), format)
    return out^


def _refused(header: TarHeader, format: TarFormat) raises -> TarError:
    """The refusal of `header`; fails if it is written, or if a refusal
    leaves bytes behind."""
    var out = _bytes("kept")
    var none = List[UInt8]()
    try:
        write_entry(out, header, Span(none), format)
    except e:
        assert_equal(len(out), 4)
        assert_false(Bool(e.offset))
        return e^
    raise Error("the header was written")


def _first(var archive: List[UInt8]) raises -> TarEntry:
    var reader = TarReader(archive^)
    var next = reader.next()
    assert_true(Bool(next))
    return next.value().copy()


def test_each_format_writes_its_magic() raises:
    var gnu = _write(TarHeader("f", TarKind.REGULAR, 0o644), TarFormat.GNU)
    assert_equal(len(gnu), 512)
    assert_equal(_text(gnu, 257, 8), "ustar  \0")
    var ustar = _write(TarHeader("f", TarKind.REGULAR, 0o644), TarFormat.USTAR)
    assert_equal(_text(ustar, 257, 8), String("ustar\0", "00"))
    # The device numbers and names are left empty in both.
    for i in range(265, 512):
        assert_equal(Int(gnu[i]), 0)
        assert_equal(Int(ustar[i]), 0)


def test_a_long_ustar_path_is_split_into_prefix_and_name() raises:
    var path = String("d") * 120 + "/" + String("f") * 50
    var out = _write(TarHeader(path, TarKind.REGULAR, 0o644), TarFormat.USTAR)
    assert_equal(len(out), 512)
    assert_equal(_text(out, 0, 51), String("f") * 50 + "\0")
    assert_equal(_text(out, 345, 121), String("d") * 120 + "\0")
    assert_equal(_first(out^).path_text(), path)
    # At both limits: a prefix of 155 and a name of 100.
    var widest = String("p") * 155 + "/" + String("n") * 100
    var wide = _write(TarHeader(widest, TarKind.REGULAR, 0o644), TarFormat.USTAR)
    assert_equal(_first(wide^).path_text(), widest)
    # The last `/` that fits is taken, not the first.
    var many = String("a") * 60 + "/" + String("b") * 60 + "/" + String("c")
    var split = _write(TarHeader(many, TarKind.REGULAR, 0o644), TarFormat.USTAR)
    assert_equal(_text(split, 0, 2), "c\0")
    assert_equal(_first(split^).path_text(), many)
    # A target of exactly 100 bytes fits.
    var target = String("t") * 100
    var link = _write(
        TarHeader("l", TarKind.SYMLINK, 0o777, link=target), TarFormat.USTAR
    )
    assert_equal(_first(link^).link_text(), target)


def test_a_ustar_path_or_target_that_does_not_fit_is_refused() raises:
    var cases = List[String]()
    cases.append(String("p") * 156 + "/n")
    cases.append(String("p") * 10 + "/" + String("n") * 101)
    cases.append(String("n") * 101)
    for i in range(len(cases)):
        var e = _refused(
            TarHeader(cases[i], TarKind.REGULAR, 0o644), TarFormat.USTAR
        )
        assert_equal(e.kind, TarErrorKind.NAME_TOO_LONG)
    var e = _refused(
        TarHeader("l", TarKind.SYMLINK, 0o777, link=String("t") * 101),
        TarFormat.USTAR,
    )
    assert_equal(e.kind, TarErrorKind.NAME_TOO_LONG)
    assert_equal(
        String(e), "tar: the link target of 'l' is 101 bytes, over the 100 of a ustar header"
    )
    var p = _refused(
        TarHeader(String("n") * 101, TarKind.REGULAR, 0o644), TarFormat.USTAR
    )
    assert_equal(
        String(p),
        String("tar: the path '", String("n") * 101, "' does not fit a ustar header"),
    )


def test_owner_and_time_are_octal_up_to_the_width_then_base256() raises:
    var octal = _write(
        TarHeader(
            "f", TarKind.REGULAR, 0o644, uid=1000, gid=2097151, mtime=8589934591
        ),
        TarFormat.GNU,
    )
    assert_equal(_text(octal, 100, 8), "0000644\0")
    assert_equal(_text(octal, 108, 8), "0001750\0")
    assert_equal(_text(octal, 116, 8), "7777777\0")
    assert_equal(_text(octal, 136, 12), "77777777777\0")
    var wide = _write(
        TarHeader(
            "f", TarKind.REGULAR, 0o644, uid=2097152, gid=0, mtime=8589934592
        ),
        TarFormat.USTAR,
    )
    # 2097152 is 0x200000; 8589934592 is 0x200000000.
    var uid: List[Int] = [0x80, 0, 0, 0, 0, 0x20, 0, 0]
    for i in range(8):
        assert_equal(Int(wide[108 + i]), uid[i])
    var mtime: List[Int] = [0x80, 0, 0, 0, 0, 0, 0, 0x02, 0, 0, 0, 0]
    for i in range(12):
        assert_equal(Int(wide[136 + i]), mtime[i])


def test_data_is_padded_to_a_block_and_the_end_is_two_zero_blocks() raises:
    var out = List[UInt8]()
    var data = _bytes("abc")
    write_entry(out, TarHeader("f", TarKind.REGULAR, 0o600), Span(data))
    assert_equal(len(out), 1024)
    assert_equal(_text(out, 512, 3), "abc")
    assert_equal(_text(out, 124, 12), "00000000003\0")
    for i in range(515, 1024):
        assert_equal(Int(out[i]), 0)
    var exact = List[UInt8](length=512, fill=1)
    write_entry(out, TarHeader("g", TarKind.REGULAR, 0o600), Span(exact))
    assert_equal(len(out), 2048)
    write_end(out)
    assert_equal(len(out), 3072)
    for i in range(2048, 3072):
        assert_equal(Int(out[i]), 0)


def test_bad_names_modes_owners_and_times_are_refused() raises:
    var empty = _refused(TarHeader("", TarKind.REGULAR, 0o644), TarFormat.GNU)
    assert_equal(empty.kind, TarErrorKind.INVALID_NAME)
    assert_equal(String(empty), "tar: an entry's path is empty")
    var nul = _refused(TarHeader("a\0b", TarKind.REGULAR, 0o644), TarFormat.GNU)
    assert_equal(nul.kind, TarErrorKind.INVALID_NAME)
    var target = _refused(
        TarHeader("l", TarKind.SYMLINK, 0o777, link="t\0"), TarFormat.USTAR
    )
    assert_equal(target.kind, TarErrorKind.INVALID_NAME)
    assert_equal(String(target), "tar: the link target of 'l' holds a NUL byte")
    var mode = _refused(TarHeader("f", TarKind.REGULAR, 0o10000), TarFormat.GNU)
    assert_equal(mode.kind, TarErrorKind.BAD_FIELD)
    assert_equal(String(mode), "tar: the mode 4096 of 'f' is not within 0o7777")
    assert_equal(
        _refused(TarHeader("f", TarKind.REGULAR, -1), TarFormat.GNU).kind,
        TarErrorKind.BAD_FIELD,
    )
    assert_equal(
        _refused(TarHeader("f", TarKind.REGULAR, 0o644, uid=-1), TarFormat.GNU).kind,
        TarErrorKind.BAD_FIELD,
    )
    assert_equal(
        _refused(TarHeader("f", TarKind.REGULAR, 0o644, gid=-1), TarFormat.GNU).kind,
        TarErrorKind.BAD_FIELD,
    )
    var time = _refused(
        TarHeader("f", TarKind.REGULAR, 0o644, mtime=-1), TarFormat.GNU
    )
    assert_equal(time.kind, TarErrorKind.BAD_FIELD)
    assert_equal(String(time), "tar: the mtime -1 of 'f' is negative")
    # The largest owner whose base-256 field does not read as negative is
    # written and read back as a number; one more is refused.
    var top_owner = (1 << 62) - 1
    var owner = _write(
        TarHeader("f", TarKind.REGULAR, 0o644, uid=top_owner, gid=top_owner),
        TarFormat.GNU,
    )
    assert_equal(Int(owner[108]), 0xBF)
    assert_equal(_first(owner^).path_text(), "f")
    var over = _refused(
        TarHeader("f", TarKind.REGULAR, 0o644, gid=1 << 62), TarFormat.GNU
    )
    assert_equal(over.kind, TarErrorKind.BAD_FIELD)
    assert_equal(
        String(over),
        "tar: the gid 4611686018427387904 of 'f' is over 4611686018427387903,"
        + " the largest its field holds",
    )
    # The largest mode is written.
    var top = _write(TarHeader("f", TarKind.REGULAR, 0o7777), TarFormat.GNU)
    assert_equal(_text(top, 100, 8), "0007777\0")


def test_kinds_and_error_kinds_write_their_names() raises:
    var kinds: List[TarKind] = [
        TarKind.REGULAR,
        TarKind.HARD_LINK,
        TarKind.SYMLINK,
        TarKind.CHAR_DEVICE,
        TarKind.BLOCK_DEVICE,
        TarKind.DIRECTORY,
        TarKind.FIFO,
        TarKind.CONTIGUOUS,
        TarKind.PAX_HEADER,
        TarKind.PAX_GLOBAL,
        TarKind.GNU_LONG_NAME,
        TarKind.GNU_LONG_LINK,
        TarKind(0),
        TarKind(ord("Z")),
    ]
    var names: List[String] = [
        "REGULAR",
        "HARD_LINK",
        "SYMLINK",
        "CHAR_DEVICE",
        "BLOCK_DEVICE",
        "DIRECTORY",
        "FIFO",
        "CONTIGUOUS",
        "PAX_HEADER",
        "PAX_GLOBAL",
        "GNU_LONG_NAME",
        "GNU_LONG_LINK",
        "TYPEFLAG_0",
        "TYPEFLAG_90",
    ]
    for i in range(len(kinds)):
        assert_equal(String(kinds[i]), names[i])
    assert_true(TarKind.REGULAR != TarKind.DIRECTORY)
    var errors: List[TarErrorKind] = [
        TarErrorKind.TRUNCATED,
        TarErrorKind.BAD_CHECKSUM,
        TarErrorKind.BAD_NUMBER,
        TarErrorKind.RECORD_TOO_LARGE,
        TarErrorKind.DUPLICATE_RECORD,
        TarErrorKind.ORPHAN_RECORD,
        TarErrorKind.NAME_TOO_LONG,
        TarErrorKind.INVALID_NAME,
        TarErrorKind.BAD_FIELD,
        TarErrorKind.DUPLICATE_PATH,
    ]
    var error_names: List[String] = [
        "TRUNCATED",
        "BAD_CHECKSUM",
        "BAD_NUMBER",
        "RECORD_TOO_LARGE",
        "DUPLICATE_RECORD",
        "ORPHAN_RECORD",
        "NAME_TOO_LONG",
        "INVALID_NAME",
        "BAD_FIELD",
        "DUPLICATE_PATH",
    ]
    for i in range(len(errors)):
        assert_equal(String(errors[i]), error_names[i])


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
