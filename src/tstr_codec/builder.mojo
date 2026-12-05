# =============================================================================
# tstr_codec/builder.mojo — the builder: the folder records of a whole tree,
# bottom-up, from the entries of a request.
# =============================================================================
#
# The builder is tierstore's `build_tree` (`crates/tierstore/src/tree_record.rs`
# of komira-ai/tierstore, and `docs/design/node-local-trees.md`, section 3.2).
# An entry is a path below the root and what is there: a file (its SHA-256,
# size, and optionally its mode and where to fetch its bytes from), a
# directory (optionally its mode), a symbolic link (its target), or a tree
# made before, shared by its root's digest. `build_tree` places every entry,
# making the directories its path implies, then makes each directory's record,
# children before the directories that hold them, the root's last.
#
# What a digest depends on, and what it does not:
#   * the names, kinds, modes, sizes, SHA-256s, link targets and child trees'
#     digests;
#   * not the order of the entries, not whether a subtree is sent as entries
#     or as a tree entry by its digest, and not where a file's bytes come from
#     (a source is in no record).
# A mode left out is the default before hashing: 0644 for a file, 0755 for a
# directory and for the root.
#
# Refused, each by name and with tierstore's message for the same input, in
# the order tierstore's builder checks an entry: a tree entry at the root
# (`ROOT_TREE`); a path of more than `max_depth` names (`TOO_DEEP`); a name
# that is not one path component (`UNSUPPORTED_NAME`, with the entry's path);
# a path below a file, a link or a tree entry (`FILE_AND_DIRECTORY`); a second
# entry at one path (`DUPLICATE`; a directory the paths imply may be named once
# by a directory entry, which sets its mode); a source of an empty file
# (`EMPTY_FILE_WITH_SOURCE`) or one whose range ends past 2^64
# (`RANGE_OVERFLOW`); more entries than `max_entries`, counting the
# directories the paths imply (`TOO_MANY_ENTRIES`); a directory of more than
# `max_dir_entries` children (`DIRECTORY_TOO_LARGE`). A mode with a bit above
# 07777 (`MODE_TOO_LARGE`) and an entry kind other than the four
# (`UNKNOWN_KIND`, only for an entry made field by field) are refused too.
#
# Pure, like the codec: it reads no file, opens no connection and reads no
# clock. Walking a folder on disk into entries, and storing the records as
# `trees/<digest>`, are the caller's.
# =============================================================================

from std.collections import Dict, Set

from tstr_codec.digest import TreeDigest
from tstr_codec.error import TstrError, TstrRefusal
from tstr_codec.record import (
    MAX_DIR_ENTRIES,
    FolderChild,
    FolderRecord,
    _check_mode,
    _is_valid_name,
    _quoted,
    _sorts_before,
)


comptime MAX_ENTRIES: UInt64 = (1 << 24) - 1
"""The most entries below a tree's root, counting the directories the paths
imply: the default of `TreeLimits.max_entries` (tierstore's `MAX_ENTRIES`;
a tree's inode index is 24 bits)."""
comptime MAX_DEPTH: Int = 4096
"""The most names on one path from the root: the default of
`TreeLimits.max_depth` (tierstore's `MAX_DEPTH`)."""

comptime _FILE_MODE: UInt16 = 0o644
"""The mode of a file entry that gives none."""
comptime _DIR_MODE: UInt16 = 0o755
"""The mode of a directory that no entry gives one: the root's included."""
comptime _NO_DIR: Int = -1
"""A child slot that is not a directory this build makes."""


@fieldwise_init
struct NewKind(Equatable, ImplicitlyCopyable):
    """What an entry of a request is: `FILE`, `DIR`, `SYMLINK` or `TREE`."""

    var _value: UInt8

    comptime FILE = NewKind(1)
    """A file: its SHA-256 and size, optionally its mode and its source."""
    comptime DIR = NewKind(2)
    """A directory: how an empty one is made, or a mode given to one the
    paths imply."""
    comptime SYMLINK = NewKind(3)
    """A symbolic link: its target, kept as written."""
    comptime TREE = NewKind(4)
    """A tree made before, shared by the digest of its root record: the path
    is a directory with that record."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value


struct BlobSource(Equatable, ImplicitlyCopyable, Movable):
    """Where a file's bytes are fetched from: the file's `size` bytes of the
    object `key` from `offset`. It is in no record, so in no digest."""

    var key: String
    """The object key."""
    var offset: UInt64
    """The offset of the file's first byte in that object."""

    def __init__(out self, var key: String, offset: UInt64):
        self.key = key^
        self.offset = offset

    def __eq__(self, other: Self) -> Bool:
        return self.key == other.key and self.offset == other.offset


struct NewEntry(Copyable, Movable):
    """An entry of a request, below the root: its `/`-separated path and what
    it is. Made by `file`, `dir`, `symlink` or `tree`; a field its kind does
    not carry is empty, none, zero or the zero digest."""

    var kind: NewKind
    var path: String
    """The names from the root, joined by `/`."""
    var mode: Optional[UInt16]
    """A file's or a directory's permission bits, if the request gave any."""
    var digest: TreeDigest
    """A file's SHA-256, or a tree entry's root record digest."""
    var size: UInt64
    """A file's length in bytes."""
    var source: Optional[BlobSource]
    """Where a file's bytes come from, if the request said."""
    var target: String
    """A symbolic link's target."""

    def __init__(
        out self,
        kind: NewKind,
        var path: String,
        mode: Optional[UInt16],
        digest: TreeDigest,
        size: UInt64,
        source: Optional[BlobSource],
        var target: String,
    ):
        self.kind = kind
        self.path = path^
        self.mode = mode
        self.digest = digest
        self.size = size
        self.source = source
        self.target = target^

    @staticmethod
    def file(
        var path: String,
        sha256: TreeDigest,
        size: UInt64,
        mode: Optional[UInt16] = None,
        source: Optional[BlobSource] = None,
    ) raises TstrError -> NewEntry:
        """A file of `size` bytes whose contents hash to `sha256`; with no
        `mode` it is 0644. A mode with a bit above 07777 is refused
        `MODE_TOO_LARGE`."""
        if mode:
            _check_mode(mode.value())
        return NewEntry(
            NewKind.FILE, path^, mode, sha256, size, source, String()
        )

    @staticmethod
    def dir(
        var path: String, mode: Optional[UInt16] = None
    ) raises TstrError -> NewEntry:
        """A directory; with no `mode` it is 0755. A mode with a bit above
        07777 is refused `MODE_TOO_LARGE`."""
        if mode:
            _check_mode(mode.value())
        return NewEntry(
            NewKind.DIR, path^, mode, TreeDigest(), 0, None, String()
        )

    @staticmethod
    def symlink(var path: String, var target: String) -> NewEntry:
        """A symbolic link to `target`."""
        return NewEntry(
            NewKind.SYMLINK, path^, None, TreeDigest(), 0, None, target^
        )

    @staticmethod
    def tree(var path: String, digest: TreeDigest) -> NewEntry:
        """The tree whose root record has the digest `digest`, as the
        directory at `path`."""
        return NewEntry(NewKind.TREE, path^, None, digest, 0, None, String())


struct TreeLimits(ImplicitlyCopyable, Movable):
    """The limits `build_tree` holds a request to. The defaults are the
    format's; a caller may set stricter ones (tierstore's
    `trees.max_entries`, `trees.max_depth`, `trees.max_dir_entries`)."""

    var max_entries: UInt64
    """The most entries below the root, counting the directories the paths
    imply (not what a tree entry holds)."""
    var max_depth: Int
    """The most names on one path."""
    var max_dir_entries: Int
    """The most children of one directory."""

    def __init__(
        out self,
        max_entries: UInt64 = MAX_ENTRIES,
        max_depth: Int = MAX_DEPTH,
        max_dir_entries: Int = MAX_DIR_ENTRIES,
    ):
        self.max_entries = max_entries
        self.max_depth = max_depth
        self.max_dir_entries = max_dir_entries


struct BuiltFile(Copyable, Equatable, Movable):
    """A file of a built tree, for the fetch that follows: its path, SHA-256,
    size and source."""

    var path: String
    var sha256: TreeDigest
    var size: UInt64
    var source: Optional[BlobSource]

    def __init__(
        out self,
        var path: String,
        sha256: TreeDigest,
        size: UInt64,
        source: Optional[BlobSource],
    ):
        self.path = path^
        self.sha256 = sha256
        self.size = size
        self.source = source

    def __eq__(self, other: Self) -> Bool:
        if self.path != other.path or self.sha256 != other.sha256:
            return False
        if self.size != other.size or Bool(self.source) != Bool(other.source):
            return False
        return not self.source or self.source.value() == other.source.value()


struct BuiltRecord(Copyable, Movable):
    """One directory's record in a built tree, with its digest."""

    var digest: TreeDigest
    """The SHA-256 of `record.encode()`: the object key `trees/<digest>`."""
    var record: FolderRecord

    def __init__(out self, digest: TreeDigest, var record: FolderRecord):
        self.digest = digest
        self.record = record^


struct BuiltTree(Movable):
    """What `build_tree` returns: the tree's digest, its records and its
    files."""

    var root: TreeDigest
    """The digest of the tree: that of the root's record."""
    var records: List[BuiltRecord]
    """The record of every directory the entries made, each distinct record
    once, children before the directories that hold them and the root's
    last. A tree entry's record is not among them."""
    var files: List[BuiltFile]
    """The file entries, sorted by path, bytewise."""

    def __init__(
        out self,
        root: TreeDigest,
        var records: List[BuiltRecord],
        var files: List[BuiltFile],
    ):
        self.root = root
        self.records = records^
        self.files = files^


def build_tree(
    root_mode: Optional[UInt16], entries: List[NewEntry], limits: TreeLimits
) raises TstrError -> BuiltTree:
    """The records of the tree that `entries` describe, bottom-up, and its
    digest. The root's mode is `root_mode`, 0755 when it is none; a mode
    with a bit above 07777 is refused `MODE_TOO_LARGE`. The module header
    lists every other refusal. The order of `entries`, the grouping of a
    subtree as entries or as a tree entry, and every source leave each digest
    as it is."""
    if root_mode:
        _check_mode(root_mode.value())
    var dirs = List[_Node]()
    dirs.append(_Node(root_mode, True))
    var files = List[BuiltFile]()
    var count = UInt64(0)
    for i in range(len(entries)):
        _place(dirs, files, count, entries[i], limits)

    var paths = List[String](capacity=len(files))
    for i in range(len(files)):
        paths.append(files[i].path)
    var file_order = _order(paths)
    var sorted_files = List[BuiltFile](capacity=len(files))
    for i in range(len(file_order)):
        sorted_files.append(files[file_order[i]].copy())

    # A directory's number is below its children's, so from the last number
    # down every child's digest is known before its parent's record is made.
    var digests = List[TreeDigest](length=len(dirs), fill=TreeDigest())
    var records = List[BuiltRecord]()
    var seen = Set[String]()
    for k in range(len(dirs)):
        var index = len(dirs) - 1 - k
        var record = _record_of(dirs[index], digests)
        var digest = record.digest()
        digests[index] = digest
        var key = digest.hex()
        if key not in seen:
            seen.add(key)
            records.append(BuiltRecord(digest, record^))
    return BuiltTree(digests[0], records^, sorted_files^)


# --- the directories while a tree is built -----------------------------------


struct _Slot(Copyable, Movable):
    """A child of a directory while a tree is built: the child as its record
    holds it, and the number of the directory it is when this build makes
    that directory (else `_NO_DIR`; such a child's digest is filled in when
    its record is made)."""

    var child: FolderChild
    var dir: Int

    def __init__(out self, var child: FolderChild, dir: Int):
        self.child = child^
        self.dir = dir


struct _Node(Copyable, Movable):
    """A directory while a tree is built: its mode if an entry gave one,
    whether an entry named it (the root counts as named), and its children,
    found by name."""

    var mode: Optional[UInt16]
    var explicit: Bool
    var names: Dict[String, Int]
    var slots: List[_Slot]

    def __init__(out self, mode: Optional[UInt16], explicit: Bool):
        self.mode = mode
        self.explicit = explicit
        self.names = Dict[String, Int]()
        self.slots = List[_Slot]()


def _place(
    mut dirs: List[_Node],
    mut files: List[BuiltFile],
    mut count: UInt64,
    entry: NewEntry,
    limits: TreeLimits,
) raises TstrError:
    """Puts one entry in the directories, making those its path implies."""
    if entry.path == "" and entry.kind == NewKind.TREE:
        raise TstrError(
            TstrRefusal.ROOT_TREE, "a tree entry may not be the root"
        )
    var names = _split(entry.path)
    if len(names) - 1 >= limits.max_depth:
        raise TstrError(
            TstrRefusal.TOO_DEEP, "tree too deep at " + _quoted(entry.path)
        )
    for i in range(len(names)):
        if not _is_valid_name(names[i]):
            raise TstrError(
                TstrRefusal.UNSUPPORTED_NAME,
                "unsupported entry name in " + _quoted(entry.path),
            )
    var dir = 0
    for i in range(len(names) - 1):
        var found = dirs[dir].names.get(names[i])
        if found:
            var next = dirs[dir].slots[found.value()].dir
            if next == _NO_DIR:
                raise _file_and_directory(entry.path)
            dir = next
        else:
            var next = len(dirs)
            _add(
                dirs,
                dir,
                _Slot(FolderChild.dir(names[i], TreeDigest()), next),
                count,
                entry.path,
                limits,
            )
            dirs.append(_Node(None, False))
            dir = next
    ref leaf = names[len(names) - 1]
    var existing = dirs[dir].names.get(leaf)
    if existing:
        var made = dirs[dir].slots[existing.value()].dir
        if made == _NO_DIR:
            raise TstrError(
                TstrRefusal.DUPLICATE, "duplicate path " + _quoted(entry.path)
            )
        if entry.kind != NewKind.DIR:
            raise _file_and_directory(entry.path)
        if dirs[made].explicit:
            raise TstrError(
                TstrRefusal.DUPLICATE, "duplicate path " + _quoted(entry.path)
            )
        dirs[made].explicit = True
        dirs[made].mode = entry.mode
        return
    if entry.kind == NewKind.DIR:
        dirs.append(_Node(entry.mode, True))
        var slot = _Slot(FolderChild.dir(leaf, TreeDigest()), len(dirs) - 1)
        _add(dirs, dir, slot^, count, entry.path, limits)
    elif entry.kind == NewKind.SYMLINK:
        var slot = _Slot(FolderChild.symlink(leaf, entry.target), _NO_DIR)
        _add(dirs, dir, slot^, count, entry.path, limits)
    elif entry.kind == NewKind.TREE:
        var slot = _Slot(FolderChild.dir(leaf, entry.digest), _NO_DIR)
        _add(dirs, dir, slot^, count, entry.path, limits)
    elif entry.kind == NewKind.FILE:
        if entry.source:
            if entry.size == 0:
                raise TstrError(
                    TstrRefusal.EMPTY_FILE_WITH_SOURCE,
                    "file " + _quoted(entry.path) + " has size 0 and a source",
                )
            if entry.source.value().offset > UInt64.MAX - entry.size:
                raise TstrError(
                    TstrRefusal.RANGE_OVERFLOW,
                    "range overflow in the source of " + _quoted(entry.path),
                )
        var mode = entry.mode.value() if entry.mode else _FILE_MODE
        var child = FolderChild.file(leaf, mode, entry.size, entry.digest)
        files.append(
            BuiltFile(entry.path, entry.digest, entry.size, entry.source)
        )
        _add(dirs, dir, _Slot(child^, _NO_DIR), count, entry.path, limits)
    else:
        raise TstrError(
            TstrRefusal.UNKNOWN_KIND,
            "unsupported entry kind " + String(Int(entry.kind._value)),
        )


def _add(
    mut dirs: List[_Node],
    dir: Int,
    var slot: _Slot,
    mut count: UInt64,
    path: String,
    limits: TreeLimits,
) raises TstrError:
    """Adds `slot` to directory `dir`, counting it against the limits."""
    count += 1
    if count > limits.max_entries:
        raise TstrError(
            TstrRefusal.TOO_MANY_ENTRIES,
            "tree too large: more than "
            + String(limits.max_entries)
            + " entries",
        )
    if len(dirs[dir].slots) >= limits.max_dir_entries:
        raise TstrError(
            TstrRefusal.DIRECTORY_TOO_LARGE,
            "directory too large at " + _quoted(path),
        )
    dirs[dir].names[slot.child.name] = len(dirs[dir].slots)
    dirs[dir].slots.append(slot^)


def _file_and_directory(path: String) -> TstrError:
    return TstrError(
        TstrRefusal.FILE_AND_DIRECTORY,
        "file and directory at one path " + _quoted(path),
    )


def _record_of(
    node: _Node, digests: List[TreeDigest]
) raises TstrError -> FolderRecord:
    """The record of `node`: its children sorted by name, bytewise, each
    directory this build made by the digest of its record (already in
    `digests`), and its mode or 0755."""
    var names = List[String](capacity=len(node.slots))
    for i in range(len(node.slots)):
        names.append(node.slots[i].child.name)
    var order = _order(names)
    var children = List[FolderChild](capacity=len(order))
    for i in range(len(order)):
        ref slot = node.slots[order[i]]
        if slot.dir == _NO_DIR:
            children.append(slot.child.copy())
        else:
            children.append(FolderChild.dir(slot.child.name, digests[slot.dir]))
    var mode = node.mode.value() if node.mode else _DIR_MODE
    return FolderRecord(mode, children^)


def _split(path: String) -> List[String]:
    """The names of `path`, split at every `/`: an empty name where two
    slashes meet or at either end."""
    var out = List[String]()
    var b = path.as_bytes()
    var start = 0
    for i in range(len(b)):
        if b[i] == 47:
            out.append(String(StringSlice(unsafe_from_utf8=b[start:i])))
            start = i + 1
    out.append(String(StringSlice(unsafe_from_utf8=b[start : len(b)])))
    return out^


def _order(keys: List[String]) -> List[Int]:
    """The indexes of `keys` in bytewise order of the keys (a prefix first),
    by a bottom-up merge sort: n log n steps for a directory of a million
    children. Equal keys keep their order."""
    var n = len(keys)
    var current = List[Int](capacity=n)
    for i in range(n):
        current.append(i)
    var merged = List[Int](length=n, fill=0)
    var width = 1
    while width < n:
        var lo = 0
        while lo < n:
            var mid = min(lo + width, n)
            var hi = min(lo + 2 * width, n)
            var left = lo
            var right = mid
            for k in range(lo, hi):
                if right < hi and (
                    left == mid
                    or _sorts_before(keys[current[right]], keys[current[left]])
                ):
                    merged[k] = current[right]
                    right += 1
                else:
                    merged[k] = current[left]
                    left += 1
            lo = hi
        var done = merged^
        merged = current^
        current = done^
        width *= 2
    return current^
