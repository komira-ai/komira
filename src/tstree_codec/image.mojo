# =============================================================================
# tstree_codec/image.mojo — `ListImage`, a version 2 tree list read in place:
# the tree a node serves from its list, an entry's number its inode, a
# directory's children a run of entries found by a binary search.
# =============================================================================
#
# The logic is tierstore's `ListImage` (`crates/tierstore/src/
# tree_image_list.rs` of komira-ai/tierstore) over a span of the list's
# bytes: a `List`, or a `ByteView` of a mapping through its span. Opening an
# image opens the list (`TreeListV2`) and walks it once under the caller's
# limits, handing the caller the span of every file of size above 0, each
# file its own (a tree served from its list reads each file at its own span,
# where a tree of records keeps one span per digest). The span is immutable
# while the image lives, so what the walk checked holds for every read: a
# directory's children are within the entries, every name and target is
# UTF-8 within the names, every file of size above 0 names a key. A number
# past the last entry reads as none.
# =============================================================================

from tstr_codec import BlobSource, TreeDigest, TreeLimits

from tstree_codec.error import TstreeError, TstreeRefusal
from tstree_codec.list_v2 import TreeListV2
from tstree_codec.util import _compare, _digest_at, _quoted, _text
from tstree_codec.walk import (
    SpanSink,
    _KIND_DIR,
    _KIND_FILE,
    _RECORD_LEN,
    _Record,
    _SPANS_PER_FILE,
)


comptime _LINK_MODE: UInt16 = 0o777
"""The mode a symbolic link is served with."""


@fieldwise_init
struct ImageKind(Equatable, ImplicitlyCopyable, Writable):
    """What an entry of a `ListImage` is: `DIR`, `FILE` or `SYMLINK`. It
    writes `dir`, `file` or `symlink`."""

    var _value: UInt8

    comptime FILE = ImageKind(0)
    comptime DIR = ImageKind(1)
    comptime SYMLINK = ImageKind(2)

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("file")
        elif self._value == 1:
            writer.write("dir")
        else:
            writer.write("symlink")


@fieldwise_init
struct ImageRange(Equatable, ImplicitlyCopyable, Writable):
    """The entries `start..end` of a `ListImage`: a directory's children, or
    the part of them a listing has still to give. It writes
    `start..end`."""

    var start: UInt32
    var end: UInt32

    def __eq__(self, other: Self) -> Bool:
        return self.start == other.start and self.end == other.end

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.start, "..", self.end)


@fieldwise_init
struct ImageEntry(Copyable, Equatable, Movable, Writable):
    """One entry of a `ListImage`. A field its kind does not carry is zero,
    none or empty. It writes its kind, number and name."""

    var index: UInt32
    """Its number: the root is 0."""
    var parent: Optional[UInt32]
    """Its directory's number; none for the root."""
    var name: String
    """Its name: empty for the root."""
    var kind: ImageKind
    var mode: UInt16
    """A directory's or a file's mode; 0777 for a link."""
    var first: UInt32
    """A directory's first child."""
    var end: UInt32
    """The entry after a directory's last child, cut to the entries."""
    var size: UInt64
    """A file's length."""
    var sha256: TreeDigest
    """A file's contents' SHA-256."""
    var source: Optional[BlobSource]
    """Where a file's bytes are: none for a file of size 0."""
    var target: String
    """What a link says."""

    def __eq__(self, other: Self) -> Bool:
        if self.index != other.index or self.name != other.name:
            return False
        if self.kind != other.kind or self.mode != other.mode:
            return False
        if self.first != other.first or self.end != other.end:
            return False
        if self.size != other.size or self.sha256 != other.sha256:
            return False
        if self.target != other.target:
            return False
        if Bool(self.parent) != Bool(other.parent):
            return False
        if self.parent and self.parent.value() != other.parent.value():
            return False
        if Bool(self.source) != Bool(other.source):
            return False
        return not self.source or self.source.value() == other.source.value()

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.kind, " ", self.index, " ", _quoted(self.name))


struct ListImage[o: ImmOrigin](Movable):
    """A version 2 tree list, opened and walked, read in place."""

    var _entries: Span[UInt8, Self.o]
    var _digests: Span[UInt8, Self.o]
    var _names: Span[UInt8, Self.o]
    var _keys: List[String]
    var _files: UInt64
    var _file_bytes: UInt64

    def __init__(
        out self,
        *,
        _list: TreeListV2[Self.o],
        _files: UInt64,
        _file_bytes: UInt64,
    ):
        """Holds a list `open` has walked; use `open`."""
        self._entries = _list._entries
        self._digests = _list._digests
        self._names = _list._names
        self._keys = _list._keys.copy()
        self._files = _files
        self._file_bytes = _file_bytes

    # A static `open` rather than a raising constructor, as `TreeListV2.open`
    # (Mojo 1.2 crashes compiling a call to a typed-raising constructor of a
    # struct with an origin parameter).
    @staticmethod
    def open[
        S: SpanSink
    ](
        bytes: Span[UInt8, Self.o], limits: TreeLimits, mut sink: S
    ) raises TstreeError -> Self:
        """Opens the list in `bytes` and walks it under `limits`, handing
        `sink` the span of every file of size above 0, in the order of the
        entries. Refused as `TreeListV2.open` and its walk refuse."""
        var list = TreeListV2.open(bytes)
        var shape = list._check(limits, _SPANS_PER_FILE, sink)
        return Self(_list=list, _files=shape.files, _file_bytes=shape.file_bytes)

    def len(self) -> Int:
        """How many entries, the root included."""
        return len(self._entries) // _RECORD_LEN

    def files(self) -> UInt64:
        """How many files, of any size."""
        return self._files

    def file_bytes(self) -> UInt64:
        """The bytes of the files together, at most 2^64 - 1."""
        return self._file_bytes

    def keys(self) -> List[String]:
        """The keys of the objects that hold the files' bytes."""
        return self._keys.copy()

    def _record(self, index: UInt32) -> Optional[_Record]:
        var at = Int(index) * _RECORD_LEN
        if at + _RECORD_LEN > len(self._entries):
            return None
        return _Record.of(self._entries, at)

    def _text_at(self, start: UInt64, length: UInt64) -> String:
        """The text of `length` bytes at `start` of the names, which the walk
        checked to be UTF-8 within them."""
        return _text(self._names[Int(start) : Int(start + length)])

    def _name_bytes(self, record: _Record) -> Span[UInt8, Self.o]:
        var start = Int(record.name_off)
        return self._names[start : start + Int(record.name_len)]

    def entry(self, index: UInt32) -> Optional[ImageEntry]:
        """Entry `index`; none past the last."""
        var found = self._record(index)
        if not found:
            return None
        var record = found.value()
        var parent = Optional[UInt32](None)
        if index != 0:
            parent = record.parent
        var out = ImageEntry(
            index,
            parent,
            self._text_at(UInt64(record.name_off), UInt64(record.name_len)),
            ImageKind.SYMLINK,
            _LINK_MODE,
            0,
            0,
            0,
            TreeDigest(),
            None,
            String(),
        )
        if record.kind == _KIND_DIR:
            out.kind = ImageKind.DIR
            out.mode = record.mode
            out.first = record.x
            out.end = record.x + UInt32(record.a)
        elif record.kind == _KIND_FILE:
            out.kind = ImageKind.FILE
            out.mode = record.mode
            out.size = record.b
            out.sha256 = _digest_at(self._digests, Int(index) * _RECORD_LEN)
            if record.b > 0:
                out.source = BlobSource(self._keys[Int(record.x)], record.a)
        else:
            out.target = self._text_at(record.a, record.b)
        return out^

    def mode(self, index: UInt32) -> Optional[UInt16]:
        """Entry `index`'s mode (0777 for a link); none past the last."""
        var found = self._record(index)
        if not found:
            return None
        var record = found.value()
        if record.kind == _KIND_DIR or record.kind == _KIND_FILE:
            return record.mode
        return _LINK_MODE

    def is_dir(self, index: UInt32) -> Bool:
        """Whether entry `index` is a directory."""
        var found = self._record(index)
        return Bool(found) and found.value().kind == _KIND_DIR

    def children(self, dir: UInt32) -> ImageRange:
        """The children of directory `dir`; empty for any other entry."""
        var found = self._record(dir)
        if not found or found.value().kind != _KIND_DIR:
            return ImageRange(0, 0)
        var first = found.value().x
        return ImageRange(first, first + UInt32(found.value().a))

    def name_of(self, index: UInt32) -> String:
        """The name of entry `index`; empty past the last."""
        var found = self._record(index)
        if not found:
            return String()
        var record = found.value()
        return self._text_at(UInt64(record.name_off), UInt64(record.name_len))

    def _compare_name(self, index: UInt32, name: Span[UInt8, _]) -> Int:
        """How the name of entry `index`, a child the walk checked, sorts
        against `name`."""
        var record = _Record.of(self._entries, Int(index) * _RECORD_LEN)
        return _compare(self._name_bytes(record), name)

    def child(self, dir: UInt32, name: String) -> Optional[UInt32]:
        """The child of directory `dir` named `name`, by a binary search of
        its children; none when there is none."""
        var children = self.children(dir)
        var low = children.start
        var high = children.end
        while low < high:
            var middle = low + (high - low) // 2
            var order = self._compare_name(middle, name.as_bytes())
            if order < 0:
                low = middle + 1
            elif order > 0:
                high = middle
            else:
                return middle
        return None

    def children_after(self, dir: UInt32, after: String) -> ImageRange:
        """The children of directory `dir` whose names sort after `after`:
        where a listing that gave `after` last goes on."""
        var children = self.children(dir)
        var low = children.start
        var high = children.end
        while low < high:
            var middle = low + (high - low) // 2
            if self._compare_name(middle, after.as_bytes()) <= 0:
                low = middle + 1
            else:
                high = middle
        return ImageRange(low, children.end)

    def find(self, path: String) raises TstreeError -> UInt32:
        """The number of the entry at `path` (`/`-separated names from the
        root; empty for the root). Refused `NOT_A_DIRECTORY` when a name is
        below a file or a link, `NOT_FOUND` when a directory has no such
        name."""
        var at = UInt32(0)
        if path.byte_length() == 0:
            return at
        for part in path.split("/"):
            if not self.is_dir(at):
                raise TstreeError(
                    TstreeRefusal.NOT_A_DIRECTORY,
                    -1,
                    _quoted(path) + ": a name below a file or a link",
                )
            var found = self.child(at, String(part))
            if not found:
                raise _not_found(path)
            at = found.value()
        return at

    def find_entry(self, path: String) raises TstreeError -> ImageEntry:
        """The entry at `path`, refused as `find` refuses."""
        return self.entry(self.find(path)).value().copy()


def _not_found(path: String) -> TstreeError:
    return TstreeError(
        TstreeRefusal.NOT_FOUND, -1, _quoted(path) + ": no such entry"
    )
