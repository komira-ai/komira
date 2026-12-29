# =============================================================================
# tar/tests/test_gnu_long_names.mojo — GNU long-name and long-link records.
# =============================================================================
#
# Holds that a path or a link target longer than the 100 bytes of a header
# field is written as a GNU record (`L` for the path, `K` for the target,
# the path's first) whose header is named `././@LongLink` and whose body is
# the text and one NUL, followed by the entry's header holding the first
# 100 bytes; that a text of at most 100 bytes gets no record; and that the
# reader gives back the whole path and target at 99, 100, 101 and 255
# bytes. Holds too the reader's refusals of records: two of one kind for
# one entry, a record with no entry after it (at the end blocks and at the
# end of the bytes), and a record over the reader's limit (and not one at
# the limit); and that a record body without a final NUL is kept whole.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from tar import (
    TarEntry,
    TarError,
    TarErrorKind,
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


def _entries(var archive: List[UInt8]) raises -> List[TarEntry]:
    var reader = TarReader(archive^)
    var out = List[TarEntry]()
    while True:
        var next = reader.next()
        if not next:
            break
        out.append(next.value().copy())
    return out^


def _one_pair(path: String, target: String) raises -> List[UInt8]:
    """A file `path` holding `x` and a symlink `l` to `target`."""
    var out = List[UInt8]()
    var data = _bytes("x")
    var none = List[UInt8]()
    write_entry(out, TarHeader(path, TarKind.REGULAR, 0o644), Span(data))
    write_entry(
        out, TarHeader("l", TarKind.SYMLINK, 0o777, link=target), Span(none)
    )
    write_end(out)
    return out^


def _refusal(var archive: List[UInt8], max_record_bytes: Int) raises -> TarError:
    var reader = TarReader(archive^, max_record_bytes=max_record_bytes)
    try:
        while True:
            var next = reader.next()
            if not next:
                break
    except e:
        return e^
    raise Error("the archive was read without a refusal")


def _record(kind: TarKind, body: String) raises -> List[UInt8]:
    """A hand-made GNU record holding `body` (no NUL added)."""
    var out = List[UInt8]()
    var data = _bytes(body)
    write_entry(out, TarHeader("././@LongLink", kind, 0o644), Span(data))
    return out^


def _plain(path: String) raises -> List[UInt8]:
    var out = List[UInt8]()
    var none = List[UInt8]()
    write_entry(out, TarHeader(path, TarKind.REGULAR, 0o644), Span(none))
    return out^


def test_paths_and_targets_around_the_header_width_round_trip() raises:
    var lengths: List[Int] = [99, 100, 101, 255]
    for i in range(len(lengths)):
        var length = lengths[i]
        var name = String("n") * length
        var target = String("t") * length
        var archive = _one_pair(name, target)
        # A record (header and body) for each text over 100 bytes.
        var records = 0
        if length > 100:
            records = 2
        var body_blocks = 2 + 1 + 2 * records
        assert_equal(len(archive), (body_blocks + 2) * 512)
        var got = _entries(archive^)
        assert_equal(len(got), 2)
        assert_equal(got[0].path_text(), name)
        assert_equal(got[0].kind, TarKind.REGULAR)
        assert_equal(got[0].size, 1)
        assert_equal(got[1].path_text(), "l")
        assert_equal(got[1].link_text(), target)
        assert_equal(got[1].kind, TarKind.SYMLINK)


def test_a_long_path_record_is_named_longlink_and_holds_the_path_and_a_nul() raises:
    var path = String("p") * 101
    var archive = _one_pair(path, "t")
    # The record's header.
    assert_equal(_text(archive, 0, 14), "././@LongLink\0")
    assert_equal(Int(archive[156]), ord("L"))
    assert_equal(_text(archive, 100, 8), "0000644\0")
    assert_equal(_text(archive, 124, 12), "00000000146\0")  # 102 bytes
    # Its body: the path and one NUL, padded to a block.
    assert_equal(_text(archive, 512, 101), path)
    for i in range(613, 1024):
        assert_equal(Int(archive[i]), 0)
    # The entry's header holds the first 100 bytes, with no NUL.
    assert_equal(_text(archive, 1024, 100), String("p") * 100)
    assert_equal(Int(archive[1024 + 156]), ord("0"))


def test_the_path_record_comes_before_the_target_record() raises:
    var out = List[UInt8]()
    var none = List[UInt8]()
    var path = String("a") * 120
    var target = String("b") * 130
    write_entry(
        out, TarHeader(path, TarKind.SYMLINK, 0o777, link=target), Span(none)
    )
    write_end(out)
    assert_equal(Int(out[156]), ord("L"))
    assert_equal(Int(out[1024 + 156]), ord("K"))
    assert_equal(_text(out, 1536, 130), target)
    # The entry's header: the first 100 bytes of each.
    assert_equal(Int(out[2048 + 156]), ord("2"))
    assert_equal(_text(out, 2048, 100), String("a") * 100)
    assert_equal(_text(out, 2048 + 157, 100), String("b") * 100)
    var got = _entries(out^)
    assert_equal(len(got), 1)
    assert_equal(got[0].path_text(), path)
    assert_equal(got[0].link_text(), target)


def test_two_long_names_for_one_entry_are_refused() raises:
    var archive = _record(TarKind.GNU_LONG_NAME, "first\0")
    archive.extend(_record(TarKind.GNU_LONG_NAME, "second\0"))
    archive.extend(_plain("f"))
    write_end(archive)
    var e = _refusal(archive^, 8192)
    assert_equal(e.kind, TarErrorKind.DUPLICATE_RECORD)
    assert_equal(e.offset.value(), 1024)
    var links = _record(TarKind.GNU_LONG_LINK, "first\0")
    links.extend(_record(TarKind.GNU_LONG_LINK, "second\0"))
    links.extend(_plain("f"))
    write_end(links)
    assert_equal(_refusal(links^, 8192).kind, TarErrorKind.DUPLICATE_RECORD)


def test_a_record_with_no_entry_after_it_is_refused() raises:
    # Followed by the end blocks.
    var ended = _record(TarKind.GNU_LONG_NAME, "name\0")
    write_end(ended)
    var e = _refusal(ended^, 8192)
    assert_equal(e.kind, TarErrorKind.ORPHAN_RECORD)
    assert_equal(e.offset.value(), 0)
    # The last bytes of the archive, with no end blocks.
    var cut = _record(TarKind.GNU_LONG_LINK, "target\0")
    assert_equal(_refusal(cut^, 8192).kind, TarErrorKind.ORPHAN_RECORD)


def test_a_record_over_the_limit_is_refused_and_one_at_it_is_read() raises:
    var at_limit = _record(TarKind.GNU_LONG_NAME, String("n") * 199 + "\0")
    at_limit.extend(_plain("short"))
    write_end(at_limit)
    var reader = TarReader(at_limit^, max_record_bytes=200)
    var first = reader.next()
    assert_true(Bool(first))
    assert_equal(first.value().path_text(), String("n") * 199)
    var over = _record(TarKind.GNU_LONG_NAME, String("n") * 200 + "\0")
    over.extend(_plain("short"))
    write_end(over)
    var e = _refusal(over^, 200)
    assert_equal(e.kind, TarErrorKind.RECORD_TOO_LARGE)
    assert_equal(e.offset.value(), 0)
    assert_equal(
        String(e),
        "tar: a long-name record of 201 bytes is over the limit of 200, at byte 0",
    )


def test_a_record_body_without_a_final_nul_is_kept_whole() raises:
    var archive = _record(TarKind.GNU_LONG_NAME, "whole")
    archive.extend(_plain("cut"))
    write_end(archive)
    var got = _entries(archive^)
    assert_equal(len(got), 1)
    assert_equal(got[0].path_text(), "whole")
    # Only one NUL is taken off: a second stays in the path.
    var two = _record(TarKind.GNU_LONG_NAME, "two\0\0")
    two.extend(_plain("cut"))
    write_end(two)
    var kept = _entries(two^)
    assert_equal(len(kept[0].path), 4)
    assert_equal(Int(kept[0].path[3]), 0)
    # A record with no data gives an empty path.
    var empty = _record(TarKind.GNU_LONG_NAME, "")
    empty.extend(_plain("header-name"))
    write_end(empty)
    var none = _entries(empty^)
    assert_equal(len(none), 1)
    assert_equal(len(none[0].path), 0)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
