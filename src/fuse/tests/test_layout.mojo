# =============================================================================
# fuse/tests/test_layout.mojo — every struct of the package against the
# layout of `fuse.h` as the C compiler lays it out.
# =============================================================================
#
# `LAYOUT` is a copy of `crates/tsfuse/abi/layout.txt` of komira-ai/tierstore
# (SHA-256 4e26474255b533d9e55aeefbbed2e09c4ec8487bbf7859da18de43dea757752a):
# the output of `tsfuse`'s layout probe (`crates/tsfuse/abi/probe.c`) run on
# the pinned uapi header of protocol 7.45. It gives the size of each struct
# and the offset and size of each of its fields. Each test holds that:
#   * the copy is byte for byte the file it was copied from (its SHA-256),
#     and its version is the package's;
#   * each struct's `SIZE` is the probe's;
#   * each field, decoded from bytes that all differ, holds the bytes at the
#     probe's offset, little-endian; a nested struct is the one decoded at
#     its offset;
#   * every field the probe lists is read, or is padding, or is nested;
#   * a struct encodes back to the bytes it was decoded from, its padding
#     and unused fields written as zeros.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_true

from crypto import hex_lower_array_32, sha256

from fuse import (
    KERNEL_MINOR_VERSION,
    KERNEL_VERSION,
    Attr,
    AttrOut,
    BatchForgetIn,
    CreateIn,
    Dirent,
    DirentPlus,
    EntryOut,
    FlushIn,
    ForgetIn,
    ForgetOne,
    FsyncIn,
    GetattrIn,
    InHeader,
    InitIn,
    InitOut,
    InterruptIn,
    Kstatfs,
    LinkIn,
    MkdirIn,
    MknodIn,
    OpenIn,
    OpenOut,
    OutHeader,
    ReadIn,
    ReleaseIn,
    Rename2In,
    RenameIn,
    SetattrIn,
    StatfsOut,
    WriteIn,
    WriteOut,
)


comptime LAYOUT_SHA256 = (
    "4e26474255b533d9e55aeefbbed2e09c4ec8487bbf7859da18de43dea757752a"
)

comptime LAYOUT = """header-fnv1a64 4ef6fa7e7ac9198f
version 7 45
struct fuse_in_header 40 8
field fuse_in_header len 0 4
field fuse_in_header opcode 4 4
field fuse_in_header unique 8 8
field fuse_in_header nodeid 16 8
field fuse_in_header uid 24 4
field fuse_in_header gid 28 4
field fuse_in_header pid 32 4
field fuse_in_header total_extlen 36 2
field fuse_in_header padding 38 2
struct fuse_out_header 16 8
field fuse_out_header len 0 4
field fuse_out_header error 4 4
field fuse_out_header unique 8 8
struct fuse_attr 88 8
field fuse_attr ino 0 8
field fuse_attr size 8 8
field fuse_attr blocks 16 8
field fuse_attr atime 24 8
field fuse_attr mtime 32 8
field fuse_attr ctime 40 8
field fuse_attr atimensec 48 4
field fuse_attr mtimensec 52 4
field fuse_attr ctimensec 56 4
field fuse_attr mode 60 4
field fuse_attr nlink 64 4
field fuse_attr uid 68 4
field fuse_attr gid 72 4
field fuse_attr rdev 76 4
field fuse_attr blksize 80 4
field fuse_attr flags 84 4
struct fuse_kstatfs 80 8
field fuse_kstatfs blocks 0 8
field fuse_kstatfs bfree 8 8
field fuse_kstatfs bavail 16 8
field fuse_kstatfs files 24 8
field fuse_kstatfs ffree 32 8
field fuse_kstatfs bsize 40 4
field fuse_kstatfs namelen 44 4
field fuse_kstatfs frsize 48 4
field fuse_kstatfs padding 52 4
field fuse_kstatfs spare 56 24
struct fuse_entry_out 128 8
field fuse_entry_out nodeid 0 8
field fuse_entry_out generation 8 8
field fuse_entry_out entry_valid 16 8
field fuse_entry_out attr_valid 24 8
field fuse_entry_out entry_valid_nsec 32 4
field fuse_entry_out attr_valid_nsec 36 4
field fuse_entry_out attr 40 88
struct fuse_forget_in 8 8
field fuse_forget_in nlookup 0 8
struct fuse_forget_one 16 8
field fuse_forget_one nodeid 0 8
field fuse_forget_one nlookup 8 8
struct fuse_batch_forget_in 8 4
field fuse_batch_forget_in count 0 4
field fuse_batch_forget_in dummy 4 4
struct fuse_getattr_in 16 8
field fuse_getattr_in getattr_flags 0 4
field fuse_getattr_in dummy 4 4
field fuse_getattr_in fh 8 8
struct fuse_attr_out 104 8
field fuse_attr_out attr_valid 0 8
field fuse_attr_out attr_valid_nsec 8 4
field fuse_attr_out dummy 12 4
field fuse_attr_out attr 16 88
struct fuse_mkdir_in 8 4
field fuse_mkdir_in mode 0 4
field fuse_mkdir_in umask 4 4
struct fuse_rename_in 8 8
field fuse_rename_in newdir 0 8
struct fuse_rename2_in 16 8
field fuse_rename2_in newdir 0 8
field fuse_rename2_in flags 8 4
field fuse_rename2_in padding 12 4
struct fuse_mknod_in 16 4
field fuse_mknod_in mode 0 4
field fuse_mknod_in rdev 4 4
field fuse_mknod_in umask 8 4
field fuse_mknod_in padding 12 4
struct fuse_link_in 8 8
field fuse_link_in oldnodeid 0 8
struct fuse_setattr_in 88 8
field fuse_setattr_in valid 0 4
field fuse_setattr_in padding 4 4
field fuse_setattr_in fh 8 8
field fuse_setattr_in size 16 8
field fuse_setattr_in lock_owner 24 8
field fuse_setattr_in atime 32 8
field fuse_setattr_in mtime 40 8
field fuse_setattr_in ctime 48 8
field fuse_setattr_in atimensec 56 4
field fuse_setattr_in mtimensec 60 4
field fuse_setattr_in ctimensec 64 4
field fuse_setattr_in mode 68 4
field fuse_setattr_in unused4 72 4
field fuse_setattr_in uid 76 4
field fuse_setattr_in gid 80 4
field fuse_setattr_in unused5 84 4
struct fuse_open_in 8 4
field fuse_open_in flags 0 4
field fuse_open_in open_flags 4 4
struct fuse_create_in 16 4
field fuse_create_in flags 0 4
field fuse_create_in mode 4 4
field fuse_create_in umask 8 4
field fuse_create_in open_flags 12 4
struct fuse_open_out 16 8
field fuse_open_out fh 0 8
field fuse_open_out open_flags 8 4
field fuse_open_out backing_id 12 4
struct fuse_release_in 24 8
field fuse_release_in fh 0 8
field fuse_release_in flags 8 4
field fuse_release_in release_flags 12 4
field fuse_release_in lock_owner 16 8
struct fuse_flush_in 24 8
field fuse_flush_in fh 0 8
field fuse_flush_in unused 8 4
field fuse_flush_in padding 12 4
field fuse_flush_in lock_owner 16 8
struct fuse_read_in 40 8
field fuse_read_in fh 0 8
field fuse_read_in offset 8 8
field fuse_read_in size 16 4
field fuse_read_in read_flags 20 4
field fuse_read_in lock_owner 24 8
field fuse_read_in flags 32 4
field fuse_read_in padding 36 4
struct fuse_write_in 40 8
field fuse_write_in fh 0 8
field fuse_write_in offset 8 8
field fuse_write_in size 16 4
field fuse_write_in write_flags 20 4
field fuse_write_in lock_owner 24 8
field fuse_write_in flags 32 4
field fuse_write_in padding 36 4
struct fuse_write_out 8 4
field fuse_write_out size 0 4
field fuse_write_out padding 4 4
struct fuse_statfs_out 80 8
field fuse_statfs_out st 0 80
struct fuse_fsync_in 16 8
field fuse_fsync_in fh 0 8
field fuse_fsync_in fsync_flags 8 4
field fuse_fsync_in padding 12 4
struct fuse_init_in 64 4
field fuse_init_in major 0 4
field fuse_init_in minor 4 4
field fuse_init_in max_readahead 8 4
field fuse_init_in flags 12 4
field fuse_init_in flags2 16 4
field fuse_init_in unused 20 44
struct fuse_init_out 64 4
field fuse_init_out major 0 4
field fuse_init_out minor 4 4
field fuse_init_out max_readahead 8 4
field fuse_init_out flags 12 4
field fuse_init_out max_background 16 2
field fuse_init_out congestion_threshold 18 2
field fuse_init_out max_write 20 4
field fuse_init_out time_gran 24 4
field fuse_init_out max_pages 28 2
field fuse_init_out map_alignment 30 2
field fuse_init_out flags2 32 4
field fuse_init_out max_stack_depth 36 4
field fuse_init_out request_timeout 40 2
field fuse_init_out unused 42 22
struct fuse_interrupt_in 8 8
field fuse_interrupt_in unique 0 8
struct fuse_dirent 24 8
field fuse_dirent ino 0 8
field fuse_dirent off 8 8
field fuse_dirent namelen 16 4
field fuse_dirent type 20 4
field fuse_dirent name 24 0
struct fuse_direntplus 152 8
field fuse_direntplus entry_out 0 128
field fuse_direntplus dirent 128 24
"""


struct _Layout(Movable):
    """The rows of `LAYOUT`."""

    var version: String
    var structs: List[String]
    var sizes: List[Int]
    var owners: List[String]
    var fields: List[String]
    var offsets: List[Int]
    var widths: List[Int]

    def __init__(out self) raises:
        self.version = String()
        self.structs = List[String]()
        self.sizes = List[Int]()
        self.owners = List[String]()
        self.fields = List[String]()
        self.offsets = List[Int]()
        self.widths = List[Int]()
        for raw in String(LAYOUT).split("\n"):
            var line = String(raw)
            if line.byte_length() == 0:
                continue
            var parts = line.split(" ")
            var kind = String(parts[0])
            if kind == "version":
                self.version = String(parts[1]) + "." + String(parts[2])
            elif kind == "struct":
                self.structs.append(String(parts[1]))
                self.sizes.append(Int(String(parts[2])))
            elif kind == "field":
                self.owners.append(String(parts[1]))
                self.fields.append(String(parts[2]))
                self.offsets.append(Int(String(parts[3])))
                self.widths.append(Int(String(parts[4])))

    def size(self, owner: String) raises -> Int:
        for i in range(len(self.structs)):
            if self.structs[i] == owner:
                return self.sizes[i]
        raise Error("no struct " + owner + " in the layout")

    def offset(self, owner: String, field: String) raises -> Int:
        return self.offsets[self._row(owner, field)]

    def width(self, owner: String, field: String) raises -> Int:
        return self.widths[self._row(owner, field)]

    def _row(self, owner: String, field: String) raises -> Int:
        for i in range(len(self.fields)):
            if self.owners[i] == owner and self.fields[i] == field:
                return i
        raise Error("no field " + owner + "." + field + " in the layout")


def _layout() raises -> _Layout:
    return _Layout()


struct _Got(Movable):
    """The fields a test read from a decoded struct: scalar values by their
    `fuse.h` name, and the names of nested structs."""

    var names: List[String]
    var values: List[UInt64]
    var nested_names: List[String]

    def __init__(out self):
        self.names = List[String]()
        self.values = List[UInt64]()
        self.nested_names = List[String]()

    def add(mut self, name: String, value: UInt64):
        self.names.append(name)
        self.values.append(value)

    def nested(mut self, name: String):
        self.nested_names.append(name)


def _distinct() -> List[UInt8]:
    """The bytes 1 to 200: no two fields read the same value, and no byte is
    zero, so a padding byte written as zero shows."""
    var out = List[UInt8]()
    for i in range(1, 201):
        out.append(UInt8(i))
    return out^


def _le(bytes: List[UInt8], at: Int, width: Int) -> UInt64:
    var value = UInt64(0)
    for i in range(width):
        value |= UInt64(bytes[at + i]) << UInt64(8 * i)
    return value


def _is_padding(field: String) -> Bool:
    return (
        field == "padding"
        or field == "dummy"
        or field == "unused"
        or field == "unused4"
        or field == "unused5"
        or field == "spare"
    )


def _nested_type(owner: String, field: String) -> String:
    """The struct of a nested field, or empty for a scalar."""
    if field == "attr" and (
        owner == "fuse_entry_out" or owner == "fuse_attr_out"
    ):
        return "fuse_attr"
    if owner == "fuse_statfs_out" and field == "st":
        return "fuse_kstatfs"
    if owner == "fuse_direntplus" and field == "entry_out":
        return "fuse_entry_out"
    if owner == "fuse_direntplus" and field == "dirent":
        return "fuse_dirent"
    return ""


def _padding_bytes(
    layout: _Layout, owner: String, base: Int, mut out: List[Bool]
):
    """Marks the bytes of `owner` at `base` that are padding, nested ones
    included."""
    for i in range(len(layout.fields)):
        if layout.owners[i] != owner:
            continue
        var at = base + layout.offsets[i]
        if _is_padding(layout.fields[i]):
            for b in range(layout.widths[i]):
                out[at + b] = True
        var inner = _nested_type(owner, layout.fields[i])
        if inner.byte_length() > 0:
            _padding_bytes(layout, inner, at, out)


def _check(owner: String, size: Int, got: _Got, encoded: List[UInt8]) raises:
    var layout = _layout()
    var d = _distinct()
    assert_equal(size, layout.size(owner), owner + ": SIZE")
    for i in range(len(got.names)):
        var name = got.names[i]
        var width = layout.width(owner, name)
        assert_true(width <= 8, owner + "." + name + ": a scalar")
        assert_equal(
            got.values[i],
            _le(d, layout.offset(owner, name), width),
            owner + "." + name,
        )
    for i in range(len(layout.fields)):
        if layout.owners[i] != owner:
            continue
        var field = layout.fields[i]
        var seen = _is_padding(field) or layout.widths[i] == 0
        for j in range(len(got.names)):
            seen = seen or got.names[j] == field
        for j in range(len(got.nested_names)):
            seen = seen or got.nested_names[j] == field
        assert_true(seen, owner + "." + field + ": not read")
    var padding = List[Bool](length=size, fill=False)
    _padding_bytes(layout, owner, 0, padding)
    assert_equal(len(encoded), size, owner + ": encoded length")
    for i in range(size):
        var want = UInt8(0) if padding[i] else d[i]
        assert_equal(encoded[i], want, owner + ": byte " + String(i))


def test_the_copy_is_the_probes_file_and_its_version_is_ours() raises:
    var text = String(LAYOUT)
    assert_equal(hex_lower_array_32(sha256(text.as_bytes())), LAYOUT_SHA256)
    assert_equal(
        _layout().version,
        String(KERNEL_VERSION) + "." + String(KERNEL_MINOR_VERSION),
    )
    assert_equal(len(_layout().structs), 31)


def test_fuse_in_header_matches_the_probe() raises:
    var d = _distinct()
    var v = InHeader.decode(Span(d))
    var got = _Got()
    got.add("len", UInt64(v.len))
    got.add("opcode", UInt64(v.opcode))
    got.add("unique", UInt64(v.unique))
    got.add("nodeid", UInt64(v.nodeid))
    got.add("uid", UInt64(v.uid))
    got.add("gid", UInt64(v.gid))
    got.add("pid", UInt64(v.pid))
    got.add("total_extlen", UInt64(v.total_extlen))
    _check("fuse_in_header", InHeader.SIZE, got, v.encode())


def test_fuse_out_header_matches_the_probe() raises:
    var d = _distinct()
    var v = OutHeader.decode(Span(d))
    var got = _Got()
    got.add("len", UInt64(v.len))
    got.add("error", UInt64(v.error.cast[DType.uint32]()))
    got.add("unique", UInt64(v.unique))
    _check("fuse_out_header", OutHeader.SIZE, got, v.encode())


def test_fuse_forget_in_matches_the_probe() raises:
    var d = _distinct()
    var v = ForgetIn.decode(Span(d))
    var got = _Got()
    got.add("nlookup", UInt64(v.nlookup))
    _check("fuse_forget_in", ForgetIn.SIZE, got, v.encode())


def test_fuse_forget_one_matches_the_probe() raises:
    var d = _distinct()
    var v = ForgetOne.decode(Span(d))
    var got = _Got()
    got.add("nodeid", UInt64(v.nodeid))
    got.add("nlookup", UInt64(v.nlookup))
    _check("fuse_forget_one", ForgetOne.SIZE, got, v.encode())


def test_fuse_batch_forget_in_matches_the_probe() raises:
    var d = _distinct()
    var v = BatchForgetIn.decode(Span(d))
    var got = _Got()
    got.add("count", UInt64(v.count))
    _check("fuse_batch_forget_in", BatchForgetIn.SIZE, got, v.encode())


def test_fuse_getattr_in_matches_the_probe() raises:
    var d = _distinct()
    var v = GetattrIn.decode(Span(d))
    var got = _Got()
    got.add("getattr_flags", UInt64(v.getattr_flags))
    got.add("fh", UInt64(v.fh))
    _check("fuse_getattr_in", GetattrIn.SIZE, got, v.encode())


def test_fuse_setattr_in_matches_the_probe() raises:
    var d = _distinct()
    var v = SetattrIn.decode(Span(d))
    var got = _Got()
    got.add("valid", UInt64(v.valid))
    got.add("fh", UInt64(v.fh))
    got.add("size", UInt64(v.size))
    got.add("lock_owner", UInt64(v.lock_owner))
    got.add("atime", UInt64(v.atime))
    got.add("mtime", UInt64(v.mtime))
    got.add("ctime", UInt64(v.ctime))
    got.add("atimensec", UInt64(v.atimensec))
    got.add("mtimensec", UInt64(v.mtimensec))
    got.add("ctimensec", UInt64(v.ctimensec))
    got.add("mode", UInt64(v.mode))
    got.add("uid", UInt64(v.uid))
    got.add("gid", UInt64(v.gid))
    _check("fuse_setattr_in", SetattrIn.SIZE, got, v.encode())


def test_fuse_mkdir_in_matches_the_probe() raises:
    var d = _distinct()
    var v = MkdirIn.decode(Span(d))
    var got = _Got()
    got.add("mode", UInt64(v.mode))
    got.add("umask", UInt64(v.umask))
    _check("fuse_mkdir_in", MkdirIn.SIZE, got, v.encode())


def test_fuse_rename_in_matches_the_probe() raises:
    var d = _distinct()
    var v = RenameIn.decode(Span(d))
    var got = _Got()
    got.add("newdir", UInt64(v.newdir))
    _check("fuse_rename_in", RenameIn.SIZE, got, v.encode())


def test_fuse_rename2_in_matches_the_probe() raises:
    var d = _distinct()
    var v = Rename2In.decode(Span(d))
    var got = _Got()
    got.add("newdir", UInt64(v.newdir))
    got.add("flags", UInt64(v.flags))
    _check("fuse_rename2_in", Rename2In.SIZE, got, v.encode())


def test_fuse_mknod_in_matches_the_probe() raises:
    var d = _distinct()
    var v = MknodIn.decode(Span(d))
    var got = _Got()
    got.add("mode", UInt64(v.mode))
    got.add("rdev", UInt64(v.rdev))
    got.add("umask", UInt64(v.umask))
    _check("fuse_mknod_in", MknodIn.SIZE, got, v.encode())


def test_fuse_link_in_matches_the_probe() raises:
    var d = _distinct()
    var v = LinkIn.decode(Span(d))
    var got = _Got()
    got.add("oldnodeid", UInt64(v.oldnodeid))
    _check("fuse_link_in", LinkIn.SIZE, got, v.encode())


def test_fuse_init_in_matches_the_probe() raises:
    var d = _distinct()
    var v = InitIn.decode(Span(d))
    var got = _Got()
    got.add("major", UInt64(v.major))
    got.add("minor", UInt64(v.minor))
    got.add("max_readahead", UInt64(v.max_readahead))
    got.add("flags", UInt64(v.flags))
    got.add("flags2", UInt64(v.flags2))
    _check("fuse_init_in", InitIn.SIZE, got, v.encode())


def test_fuse_interrupt_in_matches_the_probe() raises:
    var d = _distinct()
    var v = InterruptIn.decode(Span(d))
    var got = _Got()
    got.add("unique", UInt64(v.unique))
    _check("fuse_interrupt_in", InterruptIn.SIZE, got, v.encode())


def test_fuse_open_in_matches_the_probe() raises:
    var d = _distinct()
    var v = OpenIn.decode(Span(d))
    var got = _Got()
    got.add("flags", UInt64(v.flags))
    got.add("open_flags", UInt64(v.open_flags))
    _check("fuse_open_in", OpenIn.SIZE, got, v.encode())


def test_fuse_create_in_matches_the_probe() raises:
    var d = _distinct()
    var v = CreateIn.decode(Span(d))
    var got = _Got()
    got.add("flags", UInt64(v.flags))
    got.add("mode", UInt64(v.mode))
    got.add("umask", UInt64(v.umask))
    got.add("open_flags", UInt64(v.open_flags))
    _check("fuse_create_in", CreateIn.SIZE, got, v.encode())


def test_fuse_release_in_matches_the_probe() raises:
    var d = _distinct()
    var v = ReleaseIn.decode(Span(d))
    var got = _Got()
    got.add("fh", UInt64(v.fh))
    got.add("flags", UInt64(v.flags))
    got.add("release_flags", UInt64(v.release_flags))
    got.add("lock_owner", UInt64(v.lock_owner))
    _check("fuse_release_in", ReleaseIn.SIZE, got, v.encode())


def test_fuse_flush_in_matches_the_probe() raises:
    var d = _distinct()
    var v = FlushIn.decode(Span(d))
    var got = _Got()
    got.add("fh", UInt64(v.fh))
    got.add("lock_owner", UInt64(v.lock_owner))
    _check("fuse_flush_in", FlushIn.SIZE, got, v.encode())


def test_fuse_read_in_matches_the_probe() raises:
    var d = _distinct()
    var v = ReadIn.decode(Span(d))
    var got = _Got()
    got.add("fh", UInt64(v.fh))
    got.add("offset", UInt64(v.offset))
    got.add("size", UInt64(v.size))
    got.add("read_flags", UInt64(v.read_flags))
    got.add("lock_owner", UInt64(v.lock_owner))
    got.add("flags", UInt64(v.flags))
    _check("fuse_read_in", ReadIn.SIZE, got, v.encode())


def test_fuse_write_in_matches_the_probe() raises:
    var d = _distinct()
    var v = WriteIn.decode(Span(d))
    var got = _Got()
    got.add("fh", UInt64(v.fh))
    got.add("offset", UInt64(v.offset))
    got.add("size", UInt64(v.size))
    got.add("write_flags", UInt64(v.write_flags))
    got.add("lock_owner", UInt64(v.lock_owner))
    got.add("flags", UInt64(v.flags))
    _check("fuse_write_in", WriteIn.SIZE, got, v.encode())


def test_fuse_fsync_in_matches_the_probe() raises:
    var d = _distinct()
    var v = FsyncIn.decode(Span(d))
    var got = _Got()
    got.add("fh", UInt64(v.fh))
    got.add("fsync_flags", UInt64(v.fsync_flags))
    _check("fuse_fsync_in", FsyncIn.SIZE, got, v.encode())


def test_fuse_attr_matches_the_probe() raises:
    var d = _distinct()
    var v = Attr.decode(Span(d))
    var got = _Got()
    got.add("ino", UInt64(v.ino))
    got.add("size", UInt64(v.size))
    got.add("blocks", UInt64(v.blocks))
    got.add("atime", UInt64(v.atime))
    got.add("mtime", UInt64(v.mtime))
    got.add("ctime", UInt64(v.ctime))
    got.add("atimensec", UInt64(v.atimensec))
    got.add("mtimensec", UInt64(v.mtimensec))
    got.add("ctimensec", UInt64(v.ctimensec))
    got.add("mode", UInt64(v.mode))
    got.add("nlink", UInt64(v.nlink))
    got.add("uid", UInt64(v.uid))
    got.add("gid", UInt64(v.gid))
    got.add("rdev", UInt64(v.rdev))
    got.add("blksize", UInt64(v.blksize))
    got.add("flags", UInt64(v.flags))
    _check("fuse_attr", Attr.SIZE, got, v.encode())


def test_fuse_kstatfs_matches_the_probe() raises:
    var d = _distinct()
    var v = Kstatfs.decode(Span(d))
    var got = _Got()
    got.add("blocks", UInt64(v.blocks))
    got.add("bfree", UInt64(v.bfree))
    got.add("bavail", UInt64(v.bavail))
    got.add("files", UInt64(v.files))
    got.add("ffree", UInt64(v.ffree))
    got.add("bsize", UInt64(v.bsize))
    got.add("namelen", UInt64(v.namelen))
    got.add("frsize", UInt64(v.frsize))
    _check("fuse_kstatfs", Kstatfs.SIZE, got, v.encode())


def test_fuse_entry_out_matches_the_probe() raises:
    var d = _distinct()
    var v = EntryOut.decode(Span(d))
    var got = _Got()
    got.add("nodeid", UInt64(v.nodeid))
    got.add("generation", UInt64(v.generation))
    got.add("entry_valid", UInt64(v.entry_valid))
    got.add("attr_valid", UInt64(v.attr_valid))
    got.add("entry_valid_nsec", UInt64(v.entry_valid_nsec))
    got.add("attr_valid_nsec", UInt64(v.attr_valid_nsec))
    got.nested("attr")
    var attr_at = _layout().offset("fuse_entry_out", "attr")
    assert_true(v.attr == Attr.decode(Span(d)[attr_at:]))
    _check("fuse_entry_out", EntryOut.SIZE, got, v.encode())


def test_fuse_attr_out_matches_the_probe() raises:
    var d = _distinct()
    var v = AttrOut.decode(Span(d))
    var got = _Got()
    got.add("attr_valid", UInt64(v.attr_valid))
    got.add("attr_valid_nsec", UInt64(v.attr_valid_nsec))
    got.nested("attr")
    var attr_at = _layout().offset("fuse_attr_out", "attr")
    assert_true(v.attr == Attr.decode(Span(d)[attr_at:]))
    _check("fuse_attr_out", AttrOut.SIZE, got, v.encode())


def test_fuse_open_out_matches_the_probe() raises:
    var d = _distinct()
    var v = OpenOut.decode(Span(d))
    var got = _Got()
    got.add("fh", UInt64(v.fh))
    got.add("open_flags", UInt64(v.open_flags))
    got.add("backing_id", UInt64(v.backing_id.cast[DType.uint32]()))
    _check("fuse_open_out", OpenOut.SIZE, got, v.encode())


def test_fuse_write_out_matches_the_probe() raises:
    var d = _distinct()
    var v = WriteOut.decode(Span(d))
    var got = _Got()
    got.add("size", UInt64(v.size))
    _check("fuse_write_out", WriteOut.SIZE, got, v.encode())


def test_fuse_statfs_out_matches_the_probe() raises:
    var d = _distinct()
    var v = StatfsOut.decode(Span(d))
    var got = _Got()
    got.nested("st")
    var st_at = _layout().offset("fuse_statfs_out", "st")
    assert_true(v.st == Kstatfs.decode(Span(d)[st_at:]))
    _check("fuse_statfs_out", StatfsOut.SIZE, got, v.encode())


def test_fuse_init_out_matches_the_probe() raises:
    var d = _distinct()
    var v = InitOut.decode(Span(d))
    var got = _Got()
    got.add("major", UInt64(v.major))
    got.add("minor", UInt64(v.minor))
    got.add("max_readahead", UInt64(v.max_readahead))
    got.add("flags", UInt64(v.flags))
    got.add("max_background", UInt64(v.max_background))
    got.add("congestion_threshold", UInt64(v.congestion_threshold))
    got.add("max_write", UInt64(v.max_write))
    got.add("time_gran", UInt64(v.time_gran))
    got.add("max_pages", UInt64(v.max_pages))
    got.add("map_alignment", UInt64(v.map_alignment))
    got.add("flags2", UInt64(v.flags2))
    got.add("max_stack_depth", UInt64(v.max_stack_depth))
    got.add("request_timeout", UInt64(v.request_timeout))
    _check("fuse_init_out", InitOut.SIZE, got, v.encode())


def test_fuse_dirent_matches_the_probe() raises:
    var d = _distinct()
    var v = Dirent.decode(Span(d))
    var got = _Got()
    got.add("ino", UInt64(v.ino))
    got.add("off", UInt64(v.off))
    got.add("namelen", UInt64(v.namelen))
    got.add("type", UInt64(v.typ))
    _check("fuse_dirent", Dirent.SIZE, got, v.encode())


def test_fuse_direntplus_matches_the_probe() raises:
    var d = _distinct()
    var v = DirentPlus.decode(Span(d))
    var got = _Got()
    got.nested("entry_out")
    var entry_out_at = _layout().offset("fuse_direntplus", "entry_out")
    assert_true(v.entry_out == EntryOut.decode(Span(d)[entry_out_at:]))
    got.nested("dirent")
    var dirent_at = _layout().offset("fuse_direntplus", "dirent")
    assert_true(v.dirent == Dirent.decode(Span(d)[dirent_at:]))
    _check("fuse_direntplus", DirentPlus.SIZE, got, v.encode())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
