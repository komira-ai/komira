# =============================================================================
# tstree_codec/l2_types.mojo — the values an L2 tree list's reader gives: its
# shape, its nodes, a directory's children, its ranges and its pack records
# (`l2_read.mojo`).
# =============================================================================


@fieldwise_init
struct L2Shape(Equatable, ImplicitlyCopyable, Writable):
    """What the walk of an L2 list learnt of its tree. It writes its
    fields."""

    var entries: UInt32
    """The entries, the root included."""
    var files: UInt32
    """The files, of any size."""
    var file_bytes: UInt64
    """Their bytes together, at most 2^64 - 1."""
    var max_depth: UInt32
    """The depth of the deepest entry (the root's children are at 1)."""
    var max_children: UInt32
    """The most children of one directory."""
    var path_bytes: UInt64
    """The bytes of every entry's path together."""

    def __eq__(self, other: Self) -> Bool:
        return (
            self.entries == other.entries
            and self.files == other.files
            and self.file_bytes == other.file_bytes
            and self.max_depth == other.max_depth
            and self.max_children == other.max_children
            and self.path_bytes == other.path_bytes
        )

    def write_to(self, mut writer: Some[Writer]):
        writer.write(
            "entries ",
            self.entries,
            " files ",
            self.files,
            " file_bytes ",
            self.file_bytes,
            " max_depth ",
            self.max_depth,
            " max_children ",
            self.max_children,
            " path_bytes ",
            self.path_bytes,
        )


@fieldwise_init
struct NodeKind(Equatable, ImplicitlyCopyable, Writable):
    """What a node of an L2 list is: `DIR`, `FILE` or `SYMLINK`. It writes
    `dir`, `file` or `symlink`."""

    var _value: UInt8

    comptime FILE = NodeKind(0)
    comptime DIR = NodeKind(1)
    comptime SYMLINK = NodeKind(2)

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
struct Node(Copyable, Equatable, Movable, Writable):
    """One entry of an L2 list. Made by `dir`, `file` or `symlink`; a field
    its kind does not carry is zero, none or empty. It writes its kind and
    name."""

    var parent: UInt64
    """Its directory's number (the root's is 0)."""
    var name: String
    var mode: UInt16
    var kind: NodeKind
    var first: UInt64
    """A directory's first child."""
    var count: UInt64
    """A directory's number of children."""
    var pack: Optional[UInt32]
    """A file's pack: none for a file of size 0."""
    var offset: UInt64
    """A file's first byte in its pack: 0 for a file of size 0."""
    var size: UInt64
    """A file's length."""
    var target: String
    """What a link says."""

    @staticmethod
    def dir(
        parent: UInt64, var name: String, mode: UInt16, first: UInt64, count: UInt64
    ) -> Node:
        return Node(
            parent, name^, mode, NodeKind.DIR, first, count, None, 0, 0, String()
        )

    @staticmethod
    def file(
        parent: UInt64,
        var name: String,
        mode: UInt16,
        pack: Optional[UInt32],
        offset: UInt64,
        size: UInt64,
    ) -> Node:
        return Node(
            parent, name^, mode, NodeKind.FILE, 0, 0, pack, offset, size, String()
        )

    @staticmethod
    def symlink(parent: UInt64, var name: String, var target: String) -> Node:
        return Node(
            parent, name^, 0, NodeKind.SYMLINK, 0, 0, None, 0, 0, target^
        )

    def __eq__(self, other: Self) -> Bool:
        if self.parent != other.parent or self.name != other.name:
            return False
        if self.mode != other.mode or self.kind != other.kind:
            return False
        if self.first != other.first or self.count != other.count:
            return False
        if self.offset != other.offset or self.size != other.size:
            return False
        if self.target != other.target:
            return False
        if Bool(self.pack) != Bool(other.pack):
            return False
        return not self.pack or self.pack.value() == other.pack.value()

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.kind, " ", self.name)


@fieldwise_init
struct NodeRange(Equatable, ImplicitlyCopyable, Writable):
    """The nodes `start..end`: a directory's children. It writes
    `start..end`."""

    var start: UInt64
    var end: UInt64

    def __eq__(self, other: Self) -> Bool:
        return self.start == other.start and self.end == other.end

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.start, "..", self.end)


@fieldwise_init
struct PackRange(Equatable, ImplicitlyCopyable, Writable):
    """A range of a pack the writer says the tree reads. It writes
    `pack offset+len`."""

    var pack: UInt32
    var offset: UInt64
    var len: UInt64

    def __eq__(self, other: Self) -> Bool:
        return (
            self.pack == other.pack
            and self.offset == other.offset
            and self.len == other.len
        )

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.pack, " ", self.offset, "+", self.len)


@fieldwise_init
struct PackRecord(Copyable, Equatable, Movable, Writable):
    """A pack of an L2 list as its record holds it. It writes its key."""

    var key: String
    var pack_size: UInt64
    var cell_first: UInt64
    var cell_count: UInt32
    var cell_shift: UInt8
    var pack_flags: UInt8
    """`PACK_FULLY_COVERED`, `PACK_SHARED`, and bits this reader ignores."""

    def __eq__(self, other: Self) -> Bool:
        return (
            self.key == other.key
            and self.pack_size == other.pack_size
            and self.cell_first == other.cell_first
            and self.cell_count == other.cell_count
            and self.cell_shift == other.cell_shift
            and self.pack_flags == other.pack_flags
        )

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.key)


