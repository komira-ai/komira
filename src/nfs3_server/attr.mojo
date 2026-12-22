# =============================================================================
# nfs3_server/attr.mojo — a file's number, type, times and attributes
# (`fileid3`, `ftype3`, `nfstime3`, `fattr3` of RFC 1813), and how a reply
# writes them.
# =============================================================================
#
# A file system gives `FileAttr` values; the server writes them as `fattr3`
# (84 bytes) and as the optional attributes of a reply (`post_op_attr`: a
# boolean, then the 84 bytes when it is true). Nothing here reads a clock or
# a file.
# =============================================================================

from nfs3_server.xdr import _put_bool, _put_u32, _put_u64

comptime FATTR3_LEN = 84
"""The bytes of one `fattr3` on the wire."""


@fieldwise_init
struct FileId(Equatable, ImplicitlyCopyable, Writable):
    """A file's number (`fileid3`), unique within the file system. 0 names
    no file: a READDIR cookie of 0 starts at the first entry."""

    var value: UInt64

    def __eq__(self, other: Self) -> Bool:
        return self.value == other.value

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.value)


@fieldwise_init
struct FileType(Equatable, ImplicitlyCopyable, Writable):
    """The type of a file (`ftype3`), each its protocol value. It writes its
    RFC 1813 name."""

    var value: UInt32

    comptime REG = FileType(1)
    """`NF3REG`: a regular file."""
    comptime DIR = FileType(2)
    """`NF3DIR`: a directory."""
    comptime BLK = FileType(3)
    """`NF3BLK`: a block device."""
    comptime CHR = FileType(4)
    """`NF3CHR`: a character device."""
    comptime LNK = FileType(5)
    """`NF3LNK`: a symbolic link."""
    comptime SOCK = FileType(6)
    """`NF3SOCK`: a socket."""
    comptime FIFO = FileType(7)
    """`NF3FIFO`: a named pipe."""

    def __eq__(self, other: Self) -> Bool:
        return self.value == other.value

    def write_to(self, mut writer: Some[Writer]):
        if self.value == 1:
            writer.write("NF3REG")
        elif self.value == 2:
            writer.write("NF3DIR")
        elif self.value == 3:
            writer.write("NF3BLK")
        elif self.value == 4:
            writer.write("NF3CHR")
        elif self.value == 5:
            writer.write("NF3LNK")
        elif self.value == 6:
            writer.write("NF3SOCK")
        elif self.value == 7:
            writer.write("NF3FIFO")
        else:
            writer.write("NF3_UNKNOWN")


@fieldwise_init
struct NfsTime(Equatable, ImplicitlyCopyable, Writable):
    """A time (`nfstime3`): seconds since the epoch and nanoseconds. It
    writes `seconds.nanoseconds`, the nanoseconds as nine digits."""

    var seconds: UInt32
    var nseconds: UInt32

    def __eq__(self, other: Self) -> Bool:
        if self.seconds != other.seconds:
            return False
        return self.nseconds == other.nseconds

    def write_to(self, mut writer: Some[Writer]):
        var digits = String(self.nseconds)
        writer.write(self.seconds, ".")
        for _ in range(9 - digits.byte_length()):
            writer.write("0")
        writer.write(digits)


@fieldwise_init
struct FileAttr(Equatable, ImplicitlyCopyable):
    """The attributes of a file (`fattr3`), in the protocol's order. `used`
    is the bytes of storage the file takes; `rdev_major` and `rdev_minor` are
    a device file's numbers (`specdata3`), 0 for every other type."""

    var kind: FileType
    var mode: UInt32
    var nlink: UInt32
    var uid: UInt32
    var gid: UInt32
    var size: UInt64
    var used: UInt64
    var rdev_major: UInt32
    var rdev_minor: UInt32
    var fsid: UInt64
    var fileid: FileId
    var atime: NfsTime
    var mtime: NfsTime
    var ctime: NfsTime

    def __eq__(self, other: Self) -> Bool:
        var mine = List[UInt8]()
        var theirs = List[UInt8]()
        _put_fattr3(mine, self)
        _put_fattr3(theirs, other)
        return mine == theirs


def _put_time(mut out: List[UInt8], time: NfsTime):
    _put_u32(out, time.seconds)
    _put_u32(out, time.nseconds)


def _put_fattr3(mut out: List[UInt8], attr: FileAttr):
    """`fattr3`: the 84 bytes of `attr`."""
    _put_u32(out, attr.kind.value)
    _put_u32(out, attr.mode)
    _put_u32(out, attr.nlink)
    _put_u32(out, attr.uid)
    _put_u32(out, attr.gid)
    _put_u64(out, attr.size)
    _put_u64(out, attr.used)
    _put_u32(out, attr.rdev_major)
    _put_u32(out, attr.rdev_minor)
    _put_u64(out, attr.fsid)
    _put_u64(out, attr.fileid.value)
    _put_time(out, attr.atime)
    _put_time(out, attr.mtime)
    _put_time(out, attr.ctime)


def _put_post_op_attr(mut out: List[UInt8], attr: Optional[FileAttr]):
    """`post_op_attr`: false, or true and the attributes."""
    if attr:
        _put_bool(out, True)
        _put_fattr3(out, attr.value())
    else:
        _put_bool(out, False)
