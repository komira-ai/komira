# =============================================================================
# tstree_codec/tests/test_list_v2_walk_refusals.mojo — the refusals of the walk
# `TreeListV2.build` makes over the structure of the entries: the limits, the
# root, kinds, the breadth-first order, parents, names and paths.
# =============================================================================
#
# The objects are copies of tierstore's `tree_list_v2.bin` (tests/fixtures/
# README.md names its origin; its entries are 32 bytes each from 0x40: the
# root, `bin`, `include`, the link `lib`, `share`, `tmp`, then `bin/cc`,
# `include/empty.h` and `share/doc.txt`) with entry fields edited, or small
# objects laid out by `Parts` (sections each at the next multiple of 8). Each
# refusal is held by its `TstreeRefusal`, its index and its whole message. Each
# test holds that:
#   * the fixture builds under the default limits; 8 entries below the root
#     are accepted by `max_entries=8` and refused by 7 before any entry is
#     read, and that check is made before the root's;
#   * a directory of 5 children is accepted by `max_dir_entries=5` and refused
#     by 4 naming its path quoted (`""` for the root; a quote, a backslash and
#     a tab escaped); a directory of more children than a folder record
#     holds (`tstr_codec.MAX_DIR_ENTRIES`), which only a caller's limit above
#     it lets through the walk, is refused the same way when its record is
#     made, and one of exactly that many is built;
#   * a path of 2 names is accepted by `max_depth=2` and refused by 1, naming
#     the path of the first entry too deep, and by 0;
#   * a root that is a file, a link, of an unknown kind, of parent 1 (or
#     2^32 - 1) or with a name is `ROOT`; kind 3 and kind 15 are `UNKNOWN_KIND`
#     with the kind in the message;
#   * a directory no earlier directory's children reach is `UNREACHABLE`; a
#     first child other than the next entry, or a count past the last entry
#     (and 2^64 - 1), is `CHILDREN` while the count of exactly the entries
#     left is accepted; entries no directory holds are `ORPHANS` with the
#     number of the first;
#   * a child whose parent is not the directory is `PARENT` with the parent it
#     names;
#   * a name past the names (by one byte, and at offset 2^32 - 1) is
#     `NAME_BOUNDS`; `.`, `..`, a name with `/`, with NUL, not UTF-8 and the
#     empty name are `BAD_NAME` while `...`, a name of 255 bytes and a letter
#     of two or three bytes are names;
#   * a name equal to its sibling's, before it, or a longer name's prefix
#     after it is `NOT_ASCENDING` while a prefix before it, an upper case
#     letter before a lower case one and one name in two directories are
#     accepted;
#   * a path of 4096 bytes is accepted and one of 4097 is `PATH_TOO_LONG`.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from tstr_codec import MAX_DIR_ENTRIES, TreeDigest, TreeLimits
from tstree_codec import (
    ListEntry,
    ListSpan,
    NoSpans,
    SpanSink,
    TreeList,
    TreeListV2,
    TstreeError,
    encode_v2,
)


comptime FIXTURE = "src/tstree_codec/tests/fixtures/tree_list_v2.bin"
comptime U64_MAX: UInt64 = 0xFFFFFFFFFFFFFFFF

comptime ENTRIES_AT = 0x40

comptime DIR_MODE = 0x11ED
comptime FILE_MODE = 0x01A4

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


def _fixture_set(mut bytes: List[UInt8], entry: Int, field: Int, v: UInt64):
    var width = 4
    if field == KIND_MODE:
        width = 2
    elif field == NAME_LEN:
        width = 1
    elif field == A or field == B:
        width = 8
    _put_le(bytes, ENTRIES_AT + 32 * entry + field, v, width)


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


def _dirs() raises -> Parts:
    """The root, the directory `d` and its file `f` (names `df`)."""
    var p = Parts()
    _entry(p.entries, 0, 0, 1, DIR_MODE, 0, 1, 0)
    _entry(p.entries, 0, 0, 2, DIR_MODE, 1, 1, 0)
    _entry(p.entries, 1, 1, 0, FILE_MODE, 1, 0, 4)
    _fill(p.digests, 0, 64)
    _append_digest(p.digests, _digest_of("11"))
    p.one_key()
    p.names.append(0x64)
    p.names.append(0x66)
    return p^


def _named(names: List[UInt8], name_off: Int, name_len: Int) -> Parts:
    """The root and one empty file whose name is `names[name_off:][:name_len]`."""
    var p = Parts()
    _entry(p.entries, 0, 0, 1, DIR_MODE, 0, 1, 0)
    _entry(p.entries, 0, name_off, 0, FILE_MODE, name_len, 0, 0)
    _fill(p.digests, 0, 32)
    _append_digest(p.digests, _empty_digest())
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


def _chain(lens: List[Int]) -> Parts:
    """A chain of directories, one in each, the names of the lengths given,
    every name made of `a` (the names are 255 `a`)."""
    var n = len(lens)
    var p = Parts()
    _entry(p.entries, 0, 0, 1, DIR_MODE, 0, 1, 0)
    for k in range(1, n + 1):
        var count = 1 if k < n else 0
        _entry(p.entries, k - 1, 0, k + 1, DIR_MODE, lens[k - 1], UInt64(count), 0)
    _fill(p.digests, 0, 32 * (n + 1))
    p.one_key()
    _fill(p.names, 0x61, 255)
    return p^


def _dir_with_files(dir_name: List[UInt8], count: Int) -> Parts:
    """The root, a directory of the name given and `count` empty files in it
    named `a`, `b`, ..."""
    var p = Parts()
    _entry(p.entries, 0, 0, 1, DIR_MODE, 0, 1, 0)
    _entry(p.entries, 0, 0, 2, DIR_MODE, len(dir_name), UInt64(count), 0)
    _fill(p.digests, 0, 64)
    p.names = dir_name.copy()
    for i in range(count):
        _entry(p.entries, 1, len(dir_name) + i, 0, FILE_MODE, 1, 0, 0)
        _append_digest(p.digests, _empty_digest())
        p.names.append(UInt8(0x61 + i))
    p.one_key()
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
# The fixture and the limits
# -----------------------------------------------------------------------------


def test_fixture_builds_its_three_files_under_the_default_limits() raises:
    var bytes = _read(FIXTURE)
    var list = TreeListV2.open(Span(bytes))
    var sink = NoSpans()
    var tree = list.build(TreeLimits(), sink)
    assert_equal(len(tree.files), 3)


def test_entries_below_the_root_limit_refused_at_one_past_before_any_read() raises:
    var bytes = _read(FIXTURE)
    var sink = _Spans()
    var err = _build_error_into(bytes, TreeLimits(max_entries=UInt64(7)), sink)
    _expect(
        err,
        "TOO_MANY_ENTRIES",
        -1,
        "the tree is refused: tree too large: more than 7 entries",
        "7 of 8",
    )
    assert_equal(len(sink.seen), 0)
    assert_true(
        not Bool(_build_error(bytes, TreeLimits(max_entries=UInt64(8)))),
        "8 of 8",
    )
    _expect(
        _build_error(bytes, TreeLimits(max_entries=UInt64(0))),
        "TOO_MANY_ENTRIES",
        -1,
        "the tree is refused: tree too large: more than 0 entries",
        "0",
    )


def test_entry_limit_checked_before_the_root() raises:
    var bytes = _read(FIXTURE)
    _fixture_set(bytes, 0, KIND_MODE, UInt64(FILE_MODE))
    _expect(
        _build_error(bytes, TreeLimits(max_entries=UInt64(3))),
        "TOO_MANY_ENTRIES",
        -1,
        "the tree is refused: tree too large: more than 3 entries",
        "limit before root",
    )


def test_directory_over_the_limit_refused_with_its_quoted_path() raises:
    var bytes = _read(FIXTURE)
    _expect(
        _build_error(bytes, TreeLimits(max_dir_entries=4)),
        "DIRECTORY_TOO_LARGE",
        -1,
        'the tree is refused: directory too large at ""',
        "5 of 4 at the root",
    )
    assert_true(
        not Bool(_build_error(bytes, TreeLimits(max_dir_entries=5))), "5 of 5"
    )
    _expect(
        _build_error(bytes, TreeLimits(max_dir_entries=0)),
        "DIRECTORY_TOO_LARGE",
        -1,
        'the tree is refused: directory too large at ""',
        "limit 0",
    )


def _links(count: Int) raises -> List[UInt8]:
    """A version 2 list whose root holds `count` links, named by 7-digit
    numbers."""
    var entries = List[ListEntry](capacity=count)
    for i in range(count):
        var name = String(10_000_000 + i)
        entries.append(ListEntry.symlink(String(name[byte=1:]), "t"))
    return encode_v2(TreeList(entries^))


def test_directory_over_what_a_record_holds_refused_when_it_is_made() raises:
    var limits = TreeLimits(max_dir_entries=MAX_DIR_ENTRIES + 1)
    var over = _links(MAX_DIR_ENTRIES + 1)
    _expect(
        _build_error(over, limits),
        "DIRECTORY_TOO_LARGE",
        -1,
        'the tree is refused: directory too large at ""',
        "one child more than a record holds",
    )
    var at = _links(MAX_DIR_ENTRIES)
    assert_true(not Bool(_build_error(at, limits)), "as many as a record holds")


def test_nested_directory_over_the_limit_refused_with_its_path() raises:
    var p = _dir_with_files(_bytes_of("d"), 3)
    var bytes = p.object()
    _expect(
        _build_error(bytes, TreeLimits(max_dir_entries=2)),
        "DIRECTORY_TOO_LARGE",
        -1,
        'the tree is refused: directory too large at "d"',
        "3 of 2 in d",
    )
    assert_true(
        not Bool(_build_error(bytes, TreeLimits(max_dir_entries=3))), "3 of 3"
    )


def test_path_in_a_refusal_is_quoted_with_escapes() raises:
    # The directory is named: a " b \ c TAB.
    var name = _bytes_of('a"b')
    name.append(0x5C)
    name.append(0x63)
    name.append(0x09)
    var p = _dir_with_files(name, 2)
    _expect(
        _build_error(p.object(), TreeLimits(max_dir_entries=1)),
        "DIRECTORY_TOO_LARGE",
        -1,
        'the tree is refused: directory too large at "a\\"b\\\\c\\t"',
        "escapes",
    )


def test_depth_over_the_limit_refused_with_the_path_of_the_first_entry() raises:
    var bytes = _read(FIXTURE)
    _expect(
        _build_error(bytes, TreeLimits(max_depth=1)),
        "TOO_DEEP",
        -1,
        'the tree is refused: tree too deep at "bin/cc"',
        "depth 2 of 1",
    )
    assert_true(not Bool(_build_error(bytes, TreeLimits(max_depth=2))), "2 of 2")
    _expect(
        _build_error(bytes, TreeLimits(max_depth=0)),
        "TOO_DEEP",
        -1,
        'the tree is refused: tree too deep at "bin"',
        "depth 1 of 0",
    )


def test_chain_of_three_names_accepted_at_depth_3_and_refused_at_2() raises:
    var lens: List[Int] = [1, 1, 1]
    var p = _chain(lens)
    var bytes = p.object()
    assert_true(not Bool(_build_error(bytes, TreeLimits(max_depth=3))), "3 of 3")
    _expect(
        _build_error(bytes, TreeLimits(max_depth=2)),
        "TOO_DEEP",
        -1,
        'the tree is refused: tree too deep at "a/a/a"',
        "3 of 2",
    )


# -----------------------------------------------------------------------------
# The root, kinds, the order of the entries
# -----------------------------------------------------------------------------


def test_root_that_is_not_a_nameless_directory_of_parent_0_refused() raises:
    var as_file = _read(FIXTURE)
    _fixture_set(as_file, 0, KIND_MODE, UInt64(0x01ED))
    _expect_walk(as_file, "ROOT", 0, _m(0, ROOT_TAIL), "a file")
    var as_link = _read(FIXTURE)
    _fixture_set(as_link, 0, KIND_MODE, UInt64(0x21ED))
    _expect_walk(as_link, "ROOT", 0, _m(0, ROOT_TAIL), "a link")
    var unknown = _read(FIXTURE)
    _fixture_set(unknown, 0, KIND_MODE, UInt64(0x31ED))
    _expect_walk(unknown, "ROOT", 0, _m(0, ROOT_TAIL), "an unknown kind")
    var parent = _read(FIXTURE)
    _fixture_set(parent, 0, PARENT, 1)
    _expect_walk(parent, "ROOT", 0, _m(0, ROOT_TAIL), "parent 1")
    var parent_max = _read(FIXTURE)
    _fixture_set(parent_max, 0, PARENT, 0xFFFFFFFF)
    _expect_walk(parent_max, "ROOT", 0, _m(0, ROOT_TAIL), "parent 2^32 - 1")
    var named = _read(FIXTURE)
    _fixture_set(named, 0, NAME_LEN, 1)
    _expect_walk(named, "ROOT", 0, _m(0, ROOT_TAIL), "a name of 1 byte")


def test_unknown_entry_kind_refused_with_the_kind() raises:
    var three = _read(FIXTURE)
    _fixture_set(three, 3, KIND_MODE, UInt64(0x31A4))
    _expect_walk(three, "UNKNOWN_KIND", 3, _m(3, "unknown kind 3"), "kind 3")
    var fifteen = _read(FIXTURE)
    _fixture_set(fifteen, 6, KIND_MODE, UInt64(0xF1ED))
    _expect_walk(fifteen, "UNKNOWN_KIND", 6, _m(6, "unknown kind 15"), "kind 15")


def test_directory_no_children_reach_refused_unreachable() raises:
    # The root holds one entry, a file; entry 2 is a directory nobody holds.
    var p = Parts()
    _entry(p.entries, 0, 0, 1, DIR_MODE, 0, 1, 0)
    _entry(p.entries, 0, 0, 0, FILE_MODE, 1, 0, 0)
    _entry(p.entries, 0, 1, 3, DIR_MODE, 1, 0, 0)
    _fill(p.digests, 0, 32)
    _append_digest(p.digests, _empty_digest())
    _fill(p.digests, 0, 32)
    p.one_key()
    p.names = _bytes_of("ab")
    var message = _m(2, "a directory before the children of the directories before it")
    _expect_walk(p.object(), "UNREACHABLE", 2, message, "entry 2")
    # Its own children, wherever they are said to be, are not read first.
    p.set(2, X, 77)
    _expect_walk(p.object(), "UNREACHABLE", 2, message, "children not read")


def test_children_not_where_breadth_first_puts_them_refused() raises:
    var tail = "children not where the breadth-first order puts them"
    var starts: List[Int] = [0, 2, 3, 0xFFFFFFFF]
    for i in range(len(starts)):
        var p = _base()
        p.set(0, X, UInt64(starts[i]))
        _expect_walk(p.object(), "CHILDREN", 0, _m(0, tail), "root first " + String(starts[i]))
    var nested = _dirs()
    nested.set(1, X, 3)
    _expect_walk(nested.object(), "CHILDREN", 1, _m(1, tail), "d first 3")
    nested.set(1, X, 1)
    _expect_walk(nested.object(), "CHILDREN", 1, _m(1, tail), "d first 1")


def test_children_count_past_the_last_entry_refused_and_the_rest_accepted() raises:
    var tail = "children not where the breadth-first order puts them"
    var over = _base()
    over.set(0, A, 3)
    _expect_walk(over.object(), "CHILDREN", 0, _m(0, tail), "3 of 2 left")
    var huge = _base()
    huge.set(0, A, U64_MAX)
    _expect_walk(huge.object(), "CHILDREN", 0, _m(0, tail), "2^64 - 1")
    var nested = _dirs()
    nested.set(1, A, 2)
    _expect_walk(nested.object(), "CHILDREN", 1, _m(1, tail), "d of 2, 1 left")
    _assert_builds(_base().object(), "2 of 2 left")
    _assert_builds(_dirs().object(), "1 of 1 left")


def test_entries_no_directory_holds_refused_orphans_with_the_first() raises:
    var one = _base()
    one.set(0, A, 1)
    _expect_walk(
        one.object(),
        "ORPHANS",
        2,
        "tree list entries from 2 on are in no directory",
        "from 2",
    )
    var none = _base()
    none.set(0, A, 0)
    _expect_walk(
        none.object(),
        "ORPHANS",
        1,
        "tree list entries from 1 on are in no directory",
        "from 1",
    )


def test_orphans_in_the_fixture_name_the_first_after_the_last_directory() raises:
    # `share` (4) holds nothing and `tmp` (5) says its children begin at 8, so
    # the last entry, `share/doc.txt`, is held by none.
    var bytes = _read(FIXTURE)
    _fixture_set(bytes, 4, A, 0)
    _fixture_set(bytes, 5, X, 8)
    _expect_walk(
        bytes,
        "ORPHANS",
        8,
        "tree list entries from 8 on are in no directory",
        "from 8",
    )


def test_child_of_another_parent_refused_with_the_parent_it_names() raises:
    var file_parent = _base()
    file_parent.set(2, PARENT, 1)
    _expect_walk(
        file_parent.object(),
        "PARENT",
        2,
        _m(2, "parent 1 is not the directory that holds it"),
        "parent 1",
    )
    var past = _base()
    past.set(2, PARENT, 0xFFFFFFFF)
    _expect_walk(
        past.object(),
        "PARENT",
        2,
        _m(2, "parent 4294967295 is not the directory that holds it"),
        "parent 2^32 - 1",
    )
    var nested = _dirs()
    nested.set(2, PARENT, 0)
    _expect_walk(
        nested.object(),
        "PARENT",
        2,
        _m(2, "parent 0 is not the directory that holds it"),
        "f in the root",
    )
    var fixture = _read(FIXTURE)
    _fixture_set(fixture, 6, PARENT, 2)
    _expect_walk(
        fixture,
        "PARENT",
        6,
        _m(6, "parent 2 is not the directory that holds it"),
        "bin/cc held by include",
    )


# -----------------------------------------------------------------------------
# Names
# -----------------------------------------------------------------------------


def test_name_past_the_names_refused_name_bounds() raises:
    var tail = "name past the end of the names"
    var ok = _base()
    ok.set(2, NAME_OFF, 1)
    _assert_builds(ok.object(), "the last byte")
    var one_past = _base()
    one_past.set(2, NAME_OFF, 2)
    _expect_walk(one_past.object(), "NAME_BOUNDS", 2, _m(2, tail), "offset 2")
    var long = _base()
    long.set(2, NAME_LEN, 2)
    _expect_walk(long.object(), "NAME_BOUNDS", 2, _m(2, tail), "length 2 at 1")
    var far = _base()
    far.set(2, NAME_OFF, 0xFFFFFFFF)
    far.set(2, NAME_LEN, 255)
    _expect_walk(far.object(), "NAME_BOUNDS", 2, _m(2, tail), "offset 2^32 - 1")


def _bad_name(i: Int) -> List[UInt8]:
    """`.`, `..`, `a/b`, `/`, NUL, `a` NUL `b`, 0xff, a cut two-byte sequence,
    an overlong form and a surrogate."""
    var out = List[UInt8]()
    if i == 0:
        out.append(0x2E)
    elif i == 1:
        out.append(0x2E)
        out.append(0x2E)
    elif i == 2:
        out.append(0x61)
        out.append(0x2F)
        out.append(0x62)
    elif i == 3:
        out.append(0x2F)
    elif i == 4:
        out.append(0)
    elif i == 5:
        out.append(0x61)
        out.append(0)
        out.append(0x62)
    elif i == 6:
        out.append(0xFF)
    elif i == 7:
        out.append(0x61)
        out.append(0xC3)
    elif i == 8:
        out.append(0xC0)
        out.append(0x80)
    else:
        out.append(0xED)
        out.append(0xA0)
        out.append(0x80)
    return out^


def test_names_that_are_not_names_refused_bad_name() raises:
    for i in range(10):
        var name = _bad_name(i)
        var p = _named(name, 0, len(name))
        _expect_walk(p.object(), "BAD_NAME", 1, _m(1, "bad name"), "name " + String(i))
    # The empty name: a length of 0, in the middle of the names.
    var empty = _named(_bytes_of("x"), 0, 0)
    _expect_walk(empty.object(), "BAD_NAME", 1, _m(1, "bad name"), "empty")
    # The same bad name reached at an offset after a good one.
    var later = _named(_bytes_of("ok.."), 2, 2)
    _expect_walk(later.object(), "BAD_NAME", 1, _m(1, "bad name"), "`..` at 2")


def _good_name(i: Int) -> List[UInt8]:
    """`...`, `.a`, `a.`, `a b`, a backslash, a quote, a two-byte letter, a
    three-byte letter and 255 bytes."""
    var out = List[UInt8]()
    if i == 0:
        _fill(out, 0x2E, 3)
    elif i == 1:
        out.append(0x2E)
        out.append(0x61)
    elif i == 2:
        out.append(0x61)
        out.append(0x2E)
    elif i == 3:
        out.append(0x61)
        out.append(0x20)
        out.append(0x62)
    elif i == 4:
        out.append(0x5C)
    elif i == 5:
        out.append(0x22)
    elif i == 6:
        out.append(0xC3)
        out.append(0xA9)
    elif i == 7:
        out.append(0xE2)
        out.append(0x82)
        out.append(0xAC)
    else:
        _fill(out, 0x61, 255)
    return out^


def test_odd_but_valid_names_accepted() raises:
    for i in range(9):
        var name = _good_name(i)
        var p = _named(name, 0, len(name))
        _assert_builds(p.object(), "name " + String(i))


def _z_and_e_acute() -> List[UInt8]:
    """The names `z` (1 byte) and a two-byte letter e with an acute accent."""
    var out = List[UInt8]()
    out.append(0x7A)
    out.append(0xC3)
    out.append(0xA9)
    return out^


def test_name_not_after_its_sibling_refused_not_ascending() raises:
    var tail = "name not after its sibling's"
    var equal = _two_files(_bytes_of("a"), 0, 1, 0, 1)
    _expect_walk(equal.object(), "NOT_ASCENDING", 2, _m(2, tail), "equal")
    var descending = _two_files(_bytes_of("ba"), 0, 1, 1, 1)
    _expect_walk(descending.object(), "NOT_ASCENDING", 2, _m(2, tail), "b then a")
    var prefix_after = _two_files(_bytes_of("ab"), 0, 2, 0, 1)
    _expect_walk(prefix_after.object(), "NOT_ASCENDING", 2, _m(2, tail), "ab then a")
    var bytewise = _two_files(_z_and_e_acute(), 1, 2, 0, 1)
    _expect_walk(bytewise.object(), "NOT_ASCENDING", 2, _m(2, tail), "e-acute then z")


def test_names_in_bytewise_order_accepted() raises:
    var prefix_before = _two_files(_bytes_of("ab"), 0, 1, 0, 2)
    _assert_builds(prefix_before.object(), "a then ab")
    var upper_first = _two_files(_bytes_of("Ba"), 0, 1, 1, 1)
    _assert_builds(upper_first.object(), "B then a")
    var multibyte_last = _two_files(_z_and_e_acute(), 0, 1, 1, 2)
    _assert_builds(multibyte_last.object(), "z then e-acute")


def test_same_name_in_two_directories_accepted() raises:
    # Root: directories `d` and `e`, each holding a file `x` (names `dex`).
    var p = Parts()
    _entry(p.entries, 0, 0, 1, DIR_MODE, 0, 2, 0)
    _entry(p.entries, 0, 0, 3, DIR_MODE, 1, 1, 0)
    _entry(p.entries, 0, 1, 4, DIR_MODE, 1, 1, 0)
    _entry(p.entries, 1, 2, 0, FILE_MODE, 1, 0, 0)
    _entry(p.entries, 2, 2, 0, FILE_MODE, 1, 0, 0)
    _fill(p.digests, 0, 96)
    _append_digest(p.digests, _empty_digest())
    _append_digest(p.digests, _empty_digest())
    p.one_key()
    p.names = _bytes_of("dex")
    _assert_builds(p.object(), "x in d and in e")


def test_swapped_siblings_of_the_fixture_refused_not_ascending() raises:
    # `bin` before `include` is the fixture's order; `include` before `bin` is
    # not, though the first child has no sibling before it.
    var bytes = _read(FIXTURE)
    _fixture_set(bytes, 1, NAME_OFF, 3)
    _fixture_set(bytes, 1, NAME_LEN, 7)
    _fixture_set(bytes, 2, NAME_OFF, 0)
    _fixture_set(bytes, 2, NAME_LEN, 3)
    _expect_walk(
        bytes,
        "NOT_ASCENDING",
        2,
        _m(2, "name not after its sibling's"),
        "include then bin",
    )


# -----------------------------------------------------------------------------
# Paths
# -----------------------------------------------------------------------------


def _chain_with_last(last: Int) -> Parts:
    """Seventeen directories: fifteen names of 255 bytes, one of 254 and one of
    `last`; the path of the last is 4094 + 1 + `last` bytes."""
    var lens = List[Int]()
    for _ in range(15):
        lens.append(255)
    lens.append(254)
    lens.append(last)
    return _chain(lens)


def test_path_of_4096_bytes_accepted_and_4097_refused() raises:
    _assert_builds(_chain_with_last(1).object(), "4096 bytes")
    _expect_walk(
        _chain_with_last(2).object(),
        "PATH_TOO_LONG",
        17,
        _m(17, "path over 4096 bytes"),
        "4097 bytes",
    )
    _expect_walk(
        _chain_with_last(255).object(),
        "PATH_TOO_LONG",
        17,
        _m(17, "path over 4096 bytes"),
        "4350 bytes",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
