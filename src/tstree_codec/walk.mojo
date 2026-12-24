# =============================================================================
# tstree_codec/walk.mojo — the one walk of the entry records of a version 2
# or an L2 list: each directory's children checked in the breadth-first
# order the format says, and the spans of the files handed to the caller as
# the walk meets them.
# =============================================================================
#
# Both binary lists hold the same 32-byte entry records, a digest per entry
# and a blob of names (`crates/tierstore/src/tree_list_v2_build.rs` and
# `crates/tierstore-list/src/walk.rs` of komira-ai/tierstore):
#
#   parent u32 | name offset u32 | x u32 | kind and mode u16 | name length u8
#   | flags u8 (ignored) | a u64 | b u64
#
# A file's `x` is its key (version 2) or pack (L2) number, `a` its offset and
# `b` its size; a directory's `x` is its first child and `a` its number of
# children; a link's `a` and `b` are where its target is in the names. The
# walk reads each record once, directory by directory, and refuses what the
# format does not allow; a list it accepts may be read in place: every
# directory's children are the entries `first..first + count`, sorted by
# name, and every name, target, key or pack number and file span is within
# the list.
# =============================================================================

from std.collections import Set

from tstr_codec import TreeDigest, TreeLimits

from tstree_codec.error import TstreeError, TstreeRefusal
from tstree_codec.list_v1 import MAX_PATH_BYTES, MAX_TARGET_BYTES, MAX_TREE_LIST_BYTES
from tstree_codec.util import (
    _add_fits,
    _compare,
    _digest_at,
    _is_empty_sha256,
    _is_utf8,
    _is_valid_name,
    _le_u16,
    _le_u32,
    _le_u64,
    _quoted,
    _text,
)


comptime _RECORD_LEN: Int = 32
"""The length of an entry record, and of a digest."""
comptime _KIND_FILE: UInt8 = 0
comptime _KIND_DIR: UInt8 = 1
comptime _KIND_SYMLINK: UInt8 = 2

comptime _SPANS_NONE: Int = 0
"""Hand out no span: the list is only checked."""
comptime _SPANS_PER_DIGEST: Int = 1
"""One span per digest, its first file's: the span a tree of records keeps
for a digest."""
comptime _SPANS_PER_FILE: Int = 2
"""One span per file of size above 0: a tree served from its list reads each
file at its own span."""


@fieldwise_init
struct ListSpan(Equatable, ImplicitlyCopyable, Writable):
    """A span of a pack to read: the bytes of a file of a list. It writes
    `key offset+size sha256`."""

    var key: UInt32
    """The number of the key (version 2) or pack (L2) of the object that
    holds the bytes."""
    var offset: UInt64
    """The offset of the first byte in that object."""
    var size: UInt64
    """The length, above 0."""
    var sha256: TreeDigest
    """The SHA-256 of the bytes."""

    def __eq__(self, other: Self) -> Bool:
        return (
            self.key == other.key
            and self.offset == other.offset
            and self.size == other.size
            and self.sha256 == other.sha256
        )

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            self.key, " ", self.offset, "+", self.size, " ", self.sha256
        )


trait SpanSink:
    """Where a walk hands the spans of the files it checks, as it checks
    them: a caller starts each read before the walk ends. A span handed out
    before a refusal is not taken back; each read is checked against its own
    digest, so a refused list costs reads, never a wrong byte."""

    def span(mut self, span: ListSpan):
        """Takes the span of one file."""
        ...


struct NoSpans(Movable, SpanSink):
    """A `SpanSink` that drops every span: for a caller that only checks a
    list."""

    def __init__(out self):
        pass

    def span(mut self, span: ListSpan):
        pass


@fieldwise_init
struct _Record(ImplicitlyCopyable):
    """The fields of one 32-byte entry record."""

    var parent: UInt32
    var name_off: UInt32
    var x: UInt32
    """A file's key or pack number, a directory's first child."""
    var kind: UInt8
    var mode: UInt16
    var name_len: UInt8
    var a: UInt64
    """A file's offset, a directory's child count, a link target's offset."""
    var b: UInt64
    """A file's size, a link target's length."""

    @staticmethod
    def of(bytes: Span[UInt8, _], at: Int) -> _Record:
        """The record of the 32 bytes at `at`, which the caller has
        bounded."""
        var kind_mode = _le_u16(bytes, at + 12)
        return _Record(
            _le_u32(bytes, at),
            _le_u32(bytes, at + 4),
            _le_u32(bytes, at + 8),
            UInt8(kind_mode >> 12),
            kind_mode & 0o7777,
            bytes[at + 14],
            _le_u64(bytes, at + 16),
            _le_u64(bytes, at + 24),
        )


@fieldwise_init
struct _Shape(ImplicitlyCopyable):
    """What a walk learnt of a tree: what a caller holds it to its own limits
    by."""

    var entries: UInt64
    """The entries, the root included."""
    var files: UInt64
    """The files, of any size."""
    var file_bytes: UInt64
    """Their bytes together, at most 2^64 - 1."""
    var max_depth: UInt64
    """The depth of the deepest entry (the root's children are at 1)."""
    var max_children: UInt64
    """The most children of one directory."""
    var path_bytes: UInt64
    """The bytes of every entry's path together."""


@fieldwise_init
struct _Format(ImplicitlyCopyable):
    """What the walk of one format differs in: its messages, what a file's
    number names, and the limits it holds."""

    var l2: Bool
    """An L2 list: a file names a pack and lies within it; no limits and no
    bound on the paths together."""
    var keys: Int
    """A version 2 list's number of keys."""
    var spans: Int
    """Which spans to hand out (`_SPANS_*`)."""


struct _Walk[eo: ImmOrigin, do: ImmOrigin, no: ImmOrigin, po: ImmOrigin]:
    """The sections a walk reads."""

    var entries: Span[UInt8, Self.eo]
    var digests: Span[UInt8, Self.do]
    var names: Span[UInt8, Self.no]
    var packs: Span[UInt8, Self.po]
    """An L2 list's PACKS records, 48 bytes each; empty for version 2."""
    var format: _Format

    def __init__(
        out self,
        entries: Span[UInt8, Self.eo],
        digests: Span[UInt8, Self.do],
        names: Span[UInt8, Self.no],
        packs: Span[UInt8, Self.po],
        format: _Format,
    ):
        self.entries = entries
        self.digests = digests
        self.names = names
        self.packs = packs
        self.format = format

    def record(self, index: Int) -> _Record:
        return _Record.of(self.entries, index * _RECORD_LEN)

    def name(self, record: _Record) -> String:
        """The name of a record the walk has checked."""
        var start = Int(record.name_off)
        return _text(self.names[start : start + Int(record.name_len)])

    def path(self, index: Int) -> String:
        """The path of entry `index`, whose ancestors' names the walk has
        checked: for a refusal."""
        var names = List[String]()
        var at = index
        while at != 0:
            var record = self.record(at)
            names.append(self.name(record))
            at = Int(record.parent)
        var out = String()
        for i in range(len(names)):
            if i > 0:
                out += "/"
            out += names[len(names) - 1 - i]
        return out^

    def entry_error(
        self, index: Int, refusal: TstreeRefusal, fault: String
    ) -> TstreeError:
        var prefix = "tree list L2: entry " if self.format.l2 else (
            "tree list entry "
        )
        return TstreeError(refusal, index, prefix + String(index) + ": " + fault)

    def run[
        S: SpanSink
    ](
        self, limits: Optional[TreeLimits], mut sink: S
    ) raises TstreeError -> _Shape:
        """Walks the entries once, each directory's children in order, and
        checks each child; hands `sink` the spans `format.spans` asks for as
        each file is checked. `limits`, for a version 2 list, are the
        caller's: the entries below the root, the children of a directory,
        the names of a path."""
        var count = len(self.entries) // _RECORD_LEN
        if limits and UInt64(count - 1) > limits.value().max_entries:
            raise _tree_refused(
                TstreeRefusal.TOO_MANY_ENTRIES,
                "tree too large: more than "
                + String(limits.value().max_entries)
                + " entries",
            )
        var root = self.record(0)
        if root.kind != _KIND_DIR or root.parent != 0 or root.name_len != 0:
            raise self.entry_error(
                0,
                TstreeRefusal.ROOT,
                "the root is not a directory with no name and parent 0",
            )
        var shape = _Shape(UInt64(count), 0, 0, 0, 0, 0)
        # The depth and path length of each entry, pushed as its directory is
        # walked: the children of the directories in order are the entries
        # in order.
        var depths = List[UInt32](capacity=count)
        var lengths = List[UInt32](capacity=count)
        depths.append(0)
        lengths.append(0)
        # For each offset of the names, the length of the name checked there,
        # or 0: a list's names are each stored once and shared, so most
        # entries name one already checked.
        var checked = List[UInt8](length=len(self.names), fill=0)
        var spanned = Set[String]()
        var next = 1
        for dir in range(count):
            var record = self.record(dir)
            if record.kind != _KIND_DIR:
                continue
            if next <= dir:
                raise self.entry_error(
                    dir,
                    TstreeRefusal.UNREACHABLE,
                    "a directory before the children of the directories"
                    + " before it",
                )
            if Int(record.x) != next or record.a > UInt64(count - next):
                raise self.entry_error(
                    dir,
                    TstreeRefusal.CHILDREN,
                    "children not where the breadth-first order puts them",
                )
            var first = next
            next += Int(record.a)
            shape.max_children = max(shape.max_children, record.a)
            if limits and next - first > limits.value().max_dir_entries:
                raise _tree_refused(
                    TstreeRefusal.DIRECTORY_TOO_LARGE,
                    "directory too large at " + _quoted(self.path(dir)),
                )
            var previous_at = 0
            var previous_len = 0
            for child in range(first, next):
                self.child(
                    dir, child, previous_at, previous_len, depths, lengths, checked
                )
                var depth = depths[child]
                shape.path_bytes += UInt64(lengths[child])
                if not self.format.l2 and shape.path_bytes > UInt64(
                    MAX_TREE_LIST_BYTES
                ):
                    raise TstreeError(
                        TstreeRefusal.PATH_BYTES,
                        -1,
                        "tree list paths over "
                        + String(MAX_TREE_LIST_BYTES)
                        + " bytes together",
                    )
                if limits and Int(depth) > limits.value().max_depth:
                    raise _tree_refused(
                        TstreeRefusal.TOO_DEEP,
                        "tree too deep at " + _quoted(self.path(child)),
                    )
                shape.max_depth = max(shape.max_depth, UInt64(depth))
                var file = self.record(child)
                if file.kind != _KIND_FILE:
                    continue
                shape.files += 1
                shape.file_bytes = (
                    file.b + shape.file_bytes if _add_fits(
                        shape.file_bytes, file.b
                    ) else UInt64.MAX
                )
                if file.b == 0 or self.format.spans == _SPANS_NONE:
                    continue
                var digest = _digest_at(self.digests, child * _RECORD_LEN)
                if self.format.spans == _SPANS_PER_DIGEST:
                    var key = digest.hex()
                    if key in spanned:
                        continue
                    spanned.add(key^)
                sink.span(ListSpan(file.x, file.a, file.b, digest))
        if next != count:
            var prefix = "tree list L2: entries from " if self.format.l2 else (
                "tree list entries from "
            )
            raise TstreeError(
                TstreeRefusal.ORPHANS,
                next,
                prefix + String(next) + " on are in no directory",
            )
        return shape

    def child(
        self,
        dir: Int,
        child: Int,
        mut previous_at: Int,
        mut previous_len: Int,
        mut depths: List[UInt32],
        mut lengths: List[UInt32],
        mut checked: List[UInt8],
    ) raises TstreeError:
        """Checks entry `child` of directory `dir`, whose name must sort
        after the one at `previous_at` of `previous_len` bytes in the names,
        and pushes its depth and path length."""
        var record = self.record(child)
        if Int(record.parent) != dir:
            raise self.entry_error(
                child,
                TstreeRefusal.PARENT,
                "parent "
                + String(record.parent)
                + " is not the directory that holds it",
            )
        if record.kind > _KIND_SYMLINK:
            raise self.entry_error(
                child,
                TstreeRefusal.UNKNOWN_KIND,
                "unknown kind " + String(Int(record.kind)),
            )
        var start = Int(record.name_off)
        var length = Int(record.name_len)
        if start + length > len(self.names):
            raise self.entry_error(
                child, TstreeRefusal.NAME_BOUNDS, "name past the end of the names"
            )
        var name = self.names[start : start + length]
        if length == 0 or Int(checked[start]) != length:
            if not _is_utf8(name) or not _is_valid_name(name):
                raise self.entry_error(child, TstreeRefusal.BAD_NAME, "bad name")
            # Not empty: a valid name has a byte, so `start` is within the
            # names.
            checked[start] = UInt8(length)
        var before = self.names[previous_at : previous_at + previous_len]
        if _compare(before, name) >= 0:
            raise self.entry_error(
                child, TstreeRefusal.NOT_ASCENDING, "name not after its sibling's"
            )
        previous_at = start
        previous_len = length
        # A path is at most 4096 bytes and a name 255, so neither sum
        # overflows.
        var path_len = length
        if dir != 0:
            path_len += Int(lengths[dir]) + 1
        if path_len > MAX_PATH_BYTES:
            raise self.entry_error(
                child, TstreeRefusal.PATH_TOO_LONG, "path over 4096 bytes"
            )
        depths.append(depths[dir] + 1)
        lengths.append(UInt32(path_len))
        if record.kind == _KIND_FILE:
            self.file(child, record)
        elif record.kind == _KIND_SYMLINK:
            var fits = (
                record.b >= 1
                and record.b <= UInt64(MAX_TARGET_BYTES)
                and record.a <= UInt64(len(self.names))
                and record.b <= UInt64(len(self.names)) - record.a
            )
            if not fits:
                raise self.entry_error(child, TstreeRefusal.TARGET, "bad target")
            var target = self.names[Int(record.a) : Int(record.a + record.b)]
            var nul = False
            for i in range(len(target)):
                if target[i] == 0:
                    nul = True
            if nul or not _is_utf8(target):
                raise self.entry_error(child, TstreeRefusal.TARGET, "bad target")

    def file(self, child: Int, record: _Record) raises TstreeError:
        """Checks the bytes of file `child`: a file of size 0 has the digest of
        no bytes; a larger one names a key (or a pack it lies within)."""
        if record.b == 0:
            if not _is_empty_sha256(self.digests, child * _RECORD_LEN):
                raise self.entry_error(
                    child,
                    TstreeRefusal.EMPTY_DIGEST,
                    "a file of size 0 has the digest of no bytes",
                )
            return
        if not self.format.l2:
            if Int(record.x) >= self.format.keys:
                raise self.entry_error(
                    child, TstreeRefusal.NO_KEY, "no key " + String(record.x)
                )
            if not _add_fits(record.a, record.b):
                raise self.entry_error(
                    child, TstreeRefusal.RANGE_OVERFLOW, "range overflow"
                )
            return
        if Int(record.x) >= len(self.packs) // 48:
            raise self.entry_error(
                child, TstreeRefusal.NO_PACK, "no pack " + String(record.x)
            )
        var size = _le_u64(self.packs, Int(record.x) * 48 + 8)
        if not _add_fits(record.a, record.b) or record.a + record.b > size:
            raise self.entry_error(
                child,
                TstreeRefusal.OUTSIDE_PACK,
                "bytes past the end of its pack",
            )


def _tree_refused(refusal: TstreeRefusal, fault: String) -> TstreeError:
    """The entries are well formed, but not a tree under the caller's
    limits."""
    return TstreeError(refusal, -1, "the tree is refused: " + fault)
