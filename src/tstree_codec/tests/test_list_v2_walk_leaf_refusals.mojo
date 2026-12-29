# =============================================================================
# tstree_codec/tests/test_list_v2_walk_leaf_refusals.mojo — the refusals of the walk
# `TreeListV2.build` (and `ListImage`) makes over files and links, the total of
# the paths, the order of the checks, and the spans kept before a refusal.
# =============================================================================
#
# The objects are small ones laid out by `Parts` (sections each at the next
# multiple of 8), copies of tierstore's `tree_list_v2.bin` (tests/fixtures/
# README.md names its origin) with an entry field edited, and one large tree.
# Each refusal is held by its `TstreeRefusal`, its index and its whole
# message. Each test holds that:
#   * a file of size above 0 with a key number past the keys is `NO_KEY` (the
#     last key is accepted, and so is a file of size 0 of any key or offset);
#   * a range ending past 2^64 - 1 is `RANGE_OVERFLOW` while one ending at it
#     is accepted, and the key is checked first;
#   * a file of size 0 whose digest is not that of no bytes (zero, another,
#     one bit off) is `EMPTY_DIGEST`; a file of size above 0 has any digest;
#   * a link target of length 0, 4097, past the names (by one byte, at their
#     end, after it, from 2^64 - 1, of length 2^64 - 1), with a NUL or not
#     UTF-8 is `TARGET`, while targets of 1 and 4096 bytes, `..`, `/x`, `.`
#     and a two-byte letter are accepted;
#   * the paths of a tree of exactly 268435456 bytes together are accepted
#     and one byte more is `PATH_BYTES` (index -1), by build and by image;
#   * the checks of a child run in the order the format gives (parent, kind,
#     name bounds, name, order, key, range), and an earlier entry is refused
#     before a later one;
#   * the root is checked before the children and the children before the
#     orphans, and the children before the directory limit;
#   * spans handed to the sink before a refusal are kept (by build and by
#     image, also for a refusal in a later directory), and none is handed for
#     the entry that is refused;
#   * `ListImage` refuses the same lists with the same errors, and a version 1
#     list as bad magic.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from tstr_codec import TreeDigest, TreeLimits
from tstree_codec import (
    ListImage,
    ListSpan,
    NoSpans,
    SpanSink,
    TreeListV2,
    TstreeError,
)


comptime FIXTURE = "src/tstree_codec/tests/fixtures/tree_list_v2.bin"
comptime V1_FIXTURE = "src/tstree_codec/tests/fixtures/tree_list_v1.jsonl"
comptime U64_MAX: UInt64 = 0xFFFFFFFFFFFFFFFF


comptime DIR_MODE = 0x11ED
comptime FILE_MODE = 0x01A4
comptime LINK_MODE = 0x2000

# The fields of an entry record: parent u32 @0, name_off u32 @4, x u32 @8,
# kind_mode u16 @12, name_len u8 @14, flags u8 @15, a u64 @16, b u64 @24.
comptime PARENT = 0
comptime NAME_OFF = 4
comptime X = 8
comptime KIND_MODE = 12
comptime NAME_LEN = 14
comptime A = 16
comptime B = 24

comptime ROOT_TAIL = "the root is not a directory with no name and parent 0"
comptime PATH_BYTES = "tree list paths over 268435456 bytes together"


def _read(path: String) raises -> List[UInt8]:
    with open(path, "r") as f:
        return f.read_bytes()


def _repeat(text: String, count: Int) -> String:
    var out = String()
    for _ in range(count):
        out += text
    return out^


def _put_le(mut b: List[UInt8], at: Int, v: UInt64, width: Int):
    for i in range(width):
        b[at + i] = UInt8(Int((v >> UInt64(8 * i)) & UInt64(0xFF)))


def _append_le(mut b: List[UInt8], v: UInt64, width: Int):
    for i in range(width):
        b.append(UInt8(Int((v >> UInt64(8 * i)) & UInt64(0xFF))))


def _fill(mut out: List[UInt8], byte: Int, count: Int):
    for _ in range(count):
        out.append(UInt8(byte))


def _empty_digest() -> TreeDigest:
    var empty = String()
    return TreeDigest.of(empty.as_bytes())


def _digest_of(byte_hex: String) raises -> TreeDigest:
    return TreeDigest.from_hex(_repeat(byte_hex, 32))


def _append_digest(mut out: List[UInt8], digest: TreeDigest):
    var raw = digest.to_bytes()
    out.extend(Span(raw))


def _m(index: Int, tail: String) -> String:
    return "tree list entry " + String(index) + ": " + tail


struct Parts(Movable):
    """The six sections of an object; `object` lays them out after a header,
    each at the next multiple of 8, so that a test changes one part."""

    var entries: List[UInt8]
    var digests: List[UInt8]
    var key_offsets: List[UInt8]
    var keys: List[UInt8]
    var names: List[UInt8]
    var ranges: List[UInt8]

    def __init__(out self):
        self.entries = List[UInt8]()
        self.digests = List[UInt8]()
        self.key_offsets = List[UInt8]()
        self.keys = List[UInt8]()
        self.names = List[UInt8]()
        self.ranges = List[UInt8]()

    def object(self) -> List[UInt8]:
        var header = List[UInt8]()
        # The magic "TSTREE\0\0", major 1, minor 0, no required flags.
        var magic: List[UInt8] = [0x54, 0x53, 0x54, 0x52, 0x45, 0x45, 0, 0]
        header.extend(Span(magic))
        _append_le(header, 1, 2)
        _append_le(header, 0, 2)
        _append_le(header, 0, 4)
        for _ in range(48):
            header.append(0)
        var body = List[UInt8]()
        _place(header, body, 0, self.entries, len(self.entries) // 32)
        _place(header, body, 1, self.digests, len(self.digests) // 32)
        _place(header, body, 2, self.key_offsets, len(self.key_offsets) // 4 - 1)
        _place(header, body, 3, self.keys, len(self.keys))
        _place(header, body, 4, self.names, len(self.names))
        _place(header, body, 5, self.ranges, len(self.ranges) // 24)
        header.extend(Span(body))
        return header^

    def set(mut self, entry: Int, field: Int, v: UInt64):
        """Sets a field of an entry record."""
        var width = 4
        if field == KIND_MODE:
            width = 2
        elif field == NAME_LEN:
            width = 1
        elif field == A or field == B:
            width = 8
        _put_le(self.entries, 32 * entry + field, v, width)

    def one_key(mut self):
        """The one key `k`."""
        _append_le(self.key_offsets, 0, 4)
        _append_le(self.key_offsets, 1, 4)
        self.keys.append(0x6B)


def _place(
    mut header: List[UInt8],
    mut body: List[UInt8],
    section: Int,
    data: List[UInt8],
    count: Int,
):
    while len(body) % 8 != 0:
        body.append(0)
    _put_le(header, 16 + 8 * section, UInt64(64 + len(body)), 4)
    _put_le(header, 20 + 8 * section, UInt64(count), 4)
    body.extend(Span(data))


def _entry(
    mut out: List[UInt8],
    parent: Int,
    name_off: Int,
    x: Int,
    kind_mode: Int,
    name_len: Int,
    a: UInt64,
    b: UInt64,
):
    _append_le(out, UInt64(parent), 4)
    _append_le(out, UInt64(name_off), 4)
    _append_le(out, UInt64(x), 4)
    _append_le(out, UInt64(kind_mode), 2)
    out.append(UInt8(name_len))
    out.append(0)
    _append_le(out, a, 8)
    _append_le(out, b, 8)


def _base() raises -> Parts:
    """The root and two files, `a` (key 0, offset 0, 4 bytes) and `b` (key 0,
    offset 8, 4 bytes), one key `k`, names `ab`."""
    var p = Parts()
    _entry(p.entries, 0, 0, 1, DIR_MODE, 0, 2, 0)
    _entry(p.entries, 0, 0, 0, FILE_MODE, 1, 0, 4)
    _entry(p.entries, 0, 1, 0, FILE_MODE, 1, 8, 4)
    _fill(p.digests, 0, 32)
    _append_digest(p.digests, _digest_of("11"))
    _append_digest(p.digests, _digest_of("22"))
    p.one_key()
    p.names.append(0x61)
    p.names.append(0x62)
    return p^


def _one_file(key: Int, offset: UInt64, size: UInt64, digest: TreeDigest) -> Parts:
    """The root and one file `a`."""
    var p = Parts()
    _entry(p.entries, 0, 0, 1, DIR_MODE, 0, 1, 0)
    _entry(p.entries, 0, 0, key, FILE_MODE, 1, offset, size)
    _fill(p.digests, 0, 32)
    _append_digest(p.digests, digest)
    p.one_key()
    p.names.append(0x61)
    return p^


def _link(names: List[UInt8], target_off: UInt64, target_len: UInt64) -> Parts:
    """The root and one link whose name is `names[0]`."""
    var p = Parts()
    _entry(p.entries, 0, 0, 1, DIR_MODE, 0, 1, 0)
    _entry(p.entries, 0, 0, 0, LINK_MODE, 1, target_off, target_len)
    _fill(p.digests, 0, 64)
    p.one_key()
    p.names = names.copy()
    return p^


def _two_files(names: List[UInt8], off1: Int, len1: Int, off2: Int, len2: Int) -> Parts:
    """The root and two empty files with the names the offsets pick."""
    var p = Parts()
    _entry(p.entries, 0, 0, 1, DIR_MODE, 0, 2, 0)
    _entry(p.entries, 0, off1, 0, FILE_MODE, len1, 0, 0)
    _entry(p.entries, 0, off2, 0, FILE_MODE, len2, 0, 0)
    _fill(p.digests, 0, 32)
    _append_digest(p.digests, _empty_digest())
    _append_digest(p.digests, _empty_digest())
    p.one_key()
    p.names = names.copy()
    return p^


def _bytes_of(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    for b in text.as_bytes():
        out.append(b)
    return out^


struct _Spans(SpanSink, Movable):
    var seen: List[ListSpan]

    def __init__(out self):
        self.seen = List[ListSpan]()

    def span(mut self, span: ListSpan):
        self.seen.append(span)


def _build_error_into[
    S: SpanSink
](bytes: List[UInt8], limits: TreeLimits, mut sink: S) -> Optional[TstreeError]:
    try:
        var list = TreeListV2.open(Span(bytes))
        _ = list.build(limits, sink)
    except e:
        return Optional[TstreeError](e.copy())
    return None


def _build_error(bytes: List[UInt8], limits: TreeLimits) -> Optional[TstreeError]:
    var sink = NoSpans()
    return _build_error_into(bytes, limits, sink)


def _image_error_into[
    S: SpanSink
](bytes: List[UInt8], limits: TreeLimits, mut sink: S) -> Optional[TstreeError]:
    try:
        _ = ListImage.open(Span(bytes), limits, sink)
    except e:
        return Optional[TstreeError](e.copy())
    return None


def _image_error(bytes: List[UInt8], limits: TreeLimits) -> Optional[TstreeError]:
    var sink = NoSpans()
    return _image_error_into(bytes, limits, sink)


def _expect(
    err: Optional[TstreeError],
    refusal: StaticString,
    index: Int,
    message: String,
    note: String,
) raises:
    assert_true(Bool(err), note + ": accepted")
    ref e = err.value()
    assert_equal(String(e.refusal), String(refusal), note)
    assert_equal(e.index, index, note)
    assert_equal(e.message, message, note)
    assert_equal(String(e), message, note)


def _expect_walk(
    bytes: List[UInt8],
    refusal: StaticString,
    index: Int,
    message: String,
    note: String,
) raises:
    _expect(_build_error(bytes, TreeLimits()), refusal, index, message, note)


def _assert_builds(bytes: List[UInt8], note: String) raises:
    var err = _build_error(bytes, TreeLimits())
    if err:
        assert_true(False, note + ": refused " + err.value().message)




# -----------------------------------------------------------------------------
# Files
# -----------------------------------------------------------------------------


def test_key_past_the_keys_refused_no_key_and_the_last_key_accepted() raises:
    var ok = _one_file(0, 0, 4, _digest_of("11"))
    _assert_builds(ok.object(), "key 0 of 1")
    var past = _one_file(1, 0, 4, _digest_of("11"))
    _expect_walk(past.object(), "NO_KEY", 1, _m(1, "no key 1"), "key 1 of 1")
    var max = _one_file(0xFFFFFFFF, 0, 4, _digest_of("11"))
    _expect_walk(
        max.object(), "NO_KEY", 1, _m(1, "no key 4294967295"), "key 2^32 - 1"
    )


def test_empty_file_names_no_key_and_no_range() raises:
    var p = _one_file(99, 12345, 0, _empty_digest())
    _assert_builds(p.object(), "an empty file with key 99 and offset 12345")


def test_range_ending_past_2_to_the_64_minus_1_refused_range_overflow() raises:
    var tail = "range overflow"
    var one = _one_file(0, U64_MAX, 1, _digest_of("11"))
    _expect_walk(one.object(), "RANGE_OVERFLOW", 1, _m(1, tail), "offset 2^64 - 1, size 1")
    var big = _one_file(0, 1, U64_MAX, _digest_of("11"))
    _expect_walk(big.object(), "RANGE_OVERFLOW", 1, _m(1, tail), "offset 1, size 2^64 - 1")
    var halves = _one_file(0, 0x8000000000000000, 0x8000000000000000, _digest_of("11"))
    _expect_walk(halves.object(), "RANGE_OVERFLOW", 1, _m(1, tail), "two halves")
    var ends_at = _one_file(0, 0, U64_MAX, _digest_of("11"))
    _assert_builds(ends_at.object(), "offset 0, size 2^64 - 1")
    var last = _one_file(0, U64_MAX - 1, 1, _digest_of("11"))
    _assert_builds(last.object(), "offset 2^64 - 2, size 1")


def test_missing_key_checked_before_the_range() raises:
    var p = _one_file(5, U64_MAX, 2, _digest_of("11"))
    _expect_walk(p.object(), "NO_KEY", 1, _m(1, "no key 5"), "key before range")


def test_empty_file_with_another_digest_refused_empty_digest() raises:
    var tail = "a file of size 0 has the digest of no bytes"
    var zeros = _one_file(0, 0, 0, TreeDigest())
    _expect_walk(zeros.object(), "EMPTY_DIGEST", 1, _m(1, tail), "zero digest")
    var other = _one_file(0, 0, 0, _digest_of("11"))
    _expect_walk(other.object(), "EMPTY_DIGEST", 1, _m(1, tail), "another digest")
    var near = _one_file(0, 0, 0, _empty_digest())
    near.digests[63] = near.digests[63] ^ 1
    _expect_walk(near.object(), "EMPTY_DIGEST", 1, _m(1, tail), "one bit off")
    _assert_builds(_one_file(0, 0, 0, _empty_digest()).object(), "the digest of no bytes")


def test_file_of_size_above_0_may_have_any_digest() raises:
    _assert_builds(_one_file(0, 0, 1, TreeDigest()).object(), "size 1, zero digest")
    _assert_builds(_one_file(0, 0, 1, _empty_digest()).object(), "size 1, empty digest")


# -----------------------------------------------------------------------------
# Links
# -----------------------------------------------------------------------------


def _target_names(target: List[UInt8]) -> List[UInt8]:
    """The names of a link `x` whose target is `target`: `x` then the target."""
    var out = List[UInt8]()
    out.append(0x78)
    out.extend(Span(target))
    return out^


def _bad_target(i: Int) -> List[UInt8]:
    """0xff, a cut two-byte sequence, an overlong form and a surrogate."""
    var out = List[UInt8]()
    if i == 0:
        out.append(0xFF)
    elif i == 1:
        out.append(0x61)
        out.append(0xC3)
    elif i == 2:
        out.append(0xC0)
        out.append(0x80)
    else:
        out.append(0xED)
        out.append(0xA0)
        out.append(0x80)
    return out^


def test_bad_link_target_refused_target() raises:
    var tail = "bad target"
    var names = _target_names(_bytes_of("abc"))
    var n = len(names)
    # Length 0, past the names by one byte, at the end, from 2^64 - 1, and a
    # length of 2^64 - 1.
    _expect_walk(_link(names, 1, 0).object(), "TARGET", 1, _m(1, tail), "length 0")
    _expect_walk(_link(names, 1, 4).object(), "TARGET", 1, _m(1, tail), "one past")
    _expect_walk(_link(names, UInt64(n), 1).object(), "TARGET", 1, _m(1, tail), "at the end")
    _expect_walk(_link(names, UInt64(n + 1), 1).object(), "TARGET", 1, _m(1, tail), "after")
    _expect_walk(_link(names, U64_MAX, 1).object(), "TARGET", 1, _m(1, tail), "offset 2^64 - 1")
    _expect_walk(_link(names, 1, U64_MAX).object(), "TARGET", 1, _m(1, tail), "length 2^64 - 1")
    _expect_walk(
        _link(names, 0x8000000000000000, 0x8000000000000001).object(),
        "TARGET",
        1,
        _m(1, tail),
        "halves",
    )


def test_link_target_of_4096_bytes_accepted_and_4097_refused() raises:
    var tail = "bad target"
    var long = _target_names(_bytes_of(_repeat("a", 4097)))
    _assert_builds(_link(long, 1, 4096).object(), "4096 bytes")
    _expect_walk(_link(long, 1, 4097).object(), "TARGET", 1, _m(1, tail), "4097 bytes")
    _assert_builds(_link(long, 4098 - 4096, 4096).object(), "the last 4096 bytes")


def test_link_target_with_nul_or_not_utf8_refused() raises:
    var tail = "bad target"
    var nul = List[UInt8]()
    nul.append(0x61)
    nul.append(0)
    nul.append(0x62)
    _expect_walk(_link(_target_names(nul), 1, 3).object(), "TARGET", 1, _m(1, tail), "NUL")
    for i in range(4):
        var form = _bad_target(i)
        _expect_walk(
            _link(_target_names(form), 1, UInt64(len(form))).object(),
            "TARGET",
            1,
            _m(1, tail),
            "form " + String(i),
        )


def test_link_targets_that_are_paths_or_dots_accepted() raises:
    var targets: List[String] = ["a", "..", "/x", "../y/z", ".", "a b"]
    for i in range(len(targets)):
        var names = _target_names(_bytes_of(targets[i]))
        var p = _link(names, 1, UInt64(len(names) - 1))
        _assert_builds(p.object(), "target " + targets[i])
    var letter = List[UInt8]()
    letter.append(0xC3)
    letter.append(0xA9)
    var names = _target_names(letter)
    _assert_builds(_link(names, 1, 2).object(), "a two-byte letter")


# -----------------------------------------------------------------------------
# Total path bytes
# -----------------------------------------------------------------------------


comptime BIG_FILES = 65527
"""The files of the deepest directory of the large tree."""


def _large_tree(extra_file: Bool) raises -> List[UInt8]:
    """A tree whose paths total 268435456 bytes, or one byte more with
    `extra_file`. One chain of 16 directories (the names of 255 `a`, the 16th
    of 252, so the 16th's path is 4092 bytes) holds 65527 empty files of 3-byte
    names, each of a path of 4096 bytes; the root also holds nine files named
    `b` repeated 55, 248, 249, ..., 255 times, and with `extra_file` one named
    `c`. The paths of the chain are 34797 bytes, those of the nine files
    2067, those of the 65527 files 268398592."""
    var root_children = 10
    if extra_file:
        root_children = 11
    var r = root_children
    var p = Parts()
    var empty = _empty_digest()
    var empty_raw = empty.to_bytes()
    var zero = _zero_digest()
    # The root and its children: the first chain directory, nine files, `c`.
    _entry(p.entries, 0, 0, 1, DIR_MODE, 0, UInt64(r), 0)
    p.digests.extend(Span(zero))
    _entry(p.entries, 0, 0, r + 1, DIR_MODE, 255, 1, 0)
    p.digests.extend(Span(zero))
    var b_lens = List[Int]()
    b_lens.append(55)
    for k in range(248, 256):
        b_lens.append(k)
    for i in range(9):
        _entry(p.entries, 0, 255, 0, FILE_MODE, b_lens[i], 0, 0)
        p.digests.extend(Span(empty_raw))
    if extra_file:
        _entry(p.entries, 0, 510, 0, FILE_MODE, 1, 0, 0)
        p.digests.extend(Span(empty_raw))
    # The chain directories 2 to 16, at entries r + 1 to r + 15.
    for k in range(2, 17):
        var parent = 1 if k == 2 else r + k - 2
        var name_len = 255 if k < 16 else 252
        var count = 1 if k < 16 else BIG_FILES
        _entry(p.entries, parent, 0, r + k, DIR_MODE, name_len, UInt64(count), 0)
        p.digests.extend(Span(zero))
    # The files of the deepest directory, in the order of their names.
    for i in range(BIG_FILES):
        _entry(p.entries, r + 15, 511 + 3 * i, 0, FILE_MODE, 3, 0, 0)
        p.digests.extend(Span(empty_raw))
    p.one_key()
    _fill(p.names, 0x61, 255)
    _fill(p.names, 0x62, 255)
    p.names.append(0x63)
    for i in range(BIG_FILES):
        p.names.append(UInt8(0x30 + i // 6241))
        p.names.append(UInt8(0x30 + (i // 79) % 79))
        p.names.append(UInt8(0x30 + i % 79))
    return p.object()


def _zero_digest() -> List[UInt8]:
    var out = List[UInt8]()
    _fill(out, 0, 32)
    return out^


def test_paths_of_268435456_bytes_together_accepted() raises:
    var bytes = _large_tree(False)
    var sink = NoSpans()
    var image = ListImage.open(Span(bytes), TreeLimits(), sink)
    assert_equal(image.files(), UInt64(9 + BIG_FILES))
    assert_equal(image.len(), 1 + 1 + 9 + 15 + BIG_FILES)


def test_one_path_byte_more_refused_path_bytes() raises:
    var bytes = _large_tree(True)
    _expect(
        _build_error(bytes, TreeLimits()),
        "PATH_BYTES",
        -1,
        PATH_BYTES,
        "build",
    )
    _expect(
        _image_error(bytes, TreeLimits()),
        "PATH_BYTES",
        -1,
        PATH_BYTES,
        "image",
    )


# -----------------------------------------------------------------------------
# Order of the checks, spans kept, the image
# -----------------------------------------------------------------------------


def test_checks_of_a_child_run_in_the_order_of_the_format() raises:
    # Entry 2 of the base, given one fault more at each step: parent, kind,
    # name bounds, bad name, order, and, for a file, key then range.
    var p = _base()
    p.names = _bytes_of("a/")
    p.set(2, PARENT, 1)
    p.set(2, KIND_MODE, UInt64(0x31A4))
    p.set(2, NAME_OFF, 99)
    _expect_walk(
        p.object(), "PARENT", 2, _m(2, "parent 1 is not the directory that holds it"), "parent"
    )
    p.set(2, PARENT, 0)
    _expect_walk(p.object(), "UNKNOWN_KIND", 2, _m(2, "unknown kind 3"), "kind")
    p.set(2, KIND_MODE, UInt64(FILE_MODE))
    _expect_walk(
        p.object(), "NAME_BOUNDS", 2, _m(2, "name past the end of the names"), "bounds"
    )
    p.set(2, NAME_OFF, 1)
    _expect_walk(p.object(), "BAD_NAME", 2, _m(2, "bad name"), "bad name")
    p.set(2, NAME_OFF, 0)
    _expect_walk(
        p.object(), "NOT_ASCENDING", 2, _m(2, "name not after its sibling's"), "order"
    )
    p.names = _bytes_of("ab")
    p.set(2, NAME_OFF, 1)
    p.set(2, X, 5)
    p.set(2, A, U64_MAX)
    _expect_walk(p.object(), "NO_KEY", 2, _m(2, "no key 5"), "key")
    p.set(2, X, 0)
    _expect_walk(p.object(), "RANGE_OVERFLOW", 2, _m(2, "range overflow"), "range")


def test_walk_checks_the_root_before_the_children_and_the_children_before_orphans() raises:
    var root = _base()
    root.set(0, KIND_MODE, UInt64(FILE_MODE))
    root.set(0, X, 9)
    _expect_walk(root.object(), "ROOT", 0, _m(0, ROOT_TAIL), "root before children")
    var fault = _base()
    fault.set(0, A, 1)
    fault.set(1, X, 5)
    _expect_walk(fault.object(), "NO_KEY", 1, _m(1, "no key 5"), "entry before orphans")


def test_earlier_entry_refused_before_a_later_one() raises:
    var p = _base()
    p.set(1, X, 5)
    p.set(2, PARENT, 1)
    _expect_walk(p.object(), "NO_KEY", 1, _m(1, "no key 5"), "entry 1 before 2")


def test_children_checked_before_directory_limit() raises:
    var p = _base()
    p.set(0, A, 3)
    _expect(
        _build_error(p.object(), TreeLimits(max_dir_entries=1)),
        "CHILDREN",
        0,
        _m(0, "children not where the breadth-first order puts them"),
        "children before the directory limit",
    )


def test_spans_handed_out_before_a_refusal_are_kept() raises:
    var first = ListSpan(UInt32(0), UInt64(0), UInt64(4), _digest_of("11"))
    var p = _base()
    p.set(2, X, 5)
    var bytes = p.object()
    var sink = _Spans()
    _expect(
        _build_error_into(bytes, TreeLimits(), sink),
        "NO_KEY",
        2,
        _m(2, "no key 5"),
        "build",
    )
    assert_equal(len(sink.seen), 1)
    assert_true(sink.seen[0] == first)
    var image_sink = _Spans()
    _expect(
        _image_error_into(bytes, TreeLimits(), image_sink),
        "NO_KEY",
        2,
        _m(2, "no key 5"),
        "image",
    )
    assert_equal(len(image_sink.seen), 1)
    assert_true(image_sink.seen[0] == first)


def test_span_of_an_entry_refused_is_not_handed_out() raises:
    var p = _base()
    p.set(1, X, 5)
    var sink = _Spans()
    _expect(
        _build_error_into(p.object(), TreeLimits(), sink),
        "NO_KEY",
        1,
        _m(1, "no key 5"),
        "first entry",
    )
    assert_equal(len(sink.seen), 0)


def test_spans_before_a_refusal_in_a_later_directory_are_kept() raises:
    # The root holds the file `a` (key 0, 4 bytes) and the directory `d`, whose
    # one file is named `/`.
    var p = Parts()
    _entry(p.entries, 0, 0, 1, DIR_MODE, 0, 2, 0)
    _entry(p.entries, 0, 0, 0, FILE_MODE, 1, 0, 4)
    _entry(p.entries, 0, 1, 3, DIR_MODE, 1, 1, 0)
    _entry(p.entries, 2, 2, 0, FILE_MODE, 1, 8, 4)
    _fill(p.digests, 0, 32)
    _append_digest(p.digests, _digest_of("11"))
    _fill(p.digests, 0, 32)
    _append_digest(p.digests, _digest_of("33"))
    p.one_key()
    p.names = _bytes_of("ad/")
    var sink = _Spans()
    _expect(
        _build_error_into(p.object(), TreeLimits(), sink),
        "BAD_NAME",
        3,
        _m(3, "bad name"),
        "bad name in d",
    )
    assert_equal(len(sink.seen), 1)
    assert_true(
        sink.seen[0] == ListSpan(UInt32(0), UInt64(0), UInt64(4), _digest_of("11"))
    )


def test_list_image_refuses_what_build_refuses() raises:
    var root = _base()
    root.set(0, PARENT, 1)
    _expect(_image_error(root.object(), TreeLimits()), "ROOT", 0, _m(0, ROOT_TAIL), "root")
    var key = _base()
    key.set(1, X, 7)
    _expect(_image_error(key.object(), TreeLimits()), "NO_KEY", 1, _m(1, "no key 7"), "key")
    var order = _two_files(_bytes_of("ba"), 0, 1, 1, 1)
    _expect(
        _image_error(order.object(), TreeLimits()),
        "NOT_ASCENDING",
        2,
        _m(2, "name not after its sibling's"),
        "order",
    )
    var bytes = _read(FIXTURE)
    _expect(
        _image_error(bytes, TreeLimits(max_dir_entries=4)),
        "DIRECTORY_TOO_LARGE",
        -1,
        'the tree is refused: directory too large at ""',
        "directory limit",
    )
    _expect(
        _image_error(bytes, TreeLimits(max_entries=UInt64(7))),
        "TOO_MANY_ENTRIES",
        -1,
        "the tree is refused: tree too large: more than 7 entries",
        "entry limit",
    )
    _expect(
        _image_error(bytes, TreeLimits(max_depth=1)),
        "TOO_DEEP",
        -1,
        'the tree is refused: tree too deep at "bin/cc"',
        "depth limit",
    )
    var v1 = _read(V1_FIXTURE)
    _expect(
        _image_error(v1, TreeLimits()),
        "BAD_MAGIC",
        -1,
        "not a version 2 tree list: bad magic",
        "a version 1 list",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
