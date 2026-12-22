# =============================================================================
# fuse/replies.mojo — the structs of the reply payloads: the attributes and
# the file system statistics, the replies to LOOKUP, GETATTR, OPEN, WRITE,
# STATFS and INIT, and the records of READDIR and READDIRPLUS.
# =============================================================================
#
# Each struct is its `fuse.h` namesake of protocol 7.45, field for field and
# at the same offsets (`tests/test_layout.mojo` checks every offset against
# `tsfuse`'s layout probe). `encode` writes its `SIZE` bytes, the payload a
# reply carries after its `OutHeader`; CREATE answers an `EntryOut` followed
# by an `OpenOut`. `decode` reads one back. A padding or unused field is not
# kept: it is skipped when read and written as zeros.
# =============================================================================

from fuse.error import FuseError
from fuse.wire_bytes import (
    _i32,
    _need,
    _put_i32,
    _put_u16,
    _put_u32,
    _put_u64,
    _put_zeros,
    _u16,
    _u32,
    _u64,
)


struct Attr(Equatable, ImplicitlyCopyable):
    """`fuse_attr`: the attributes of a node. A time is seconds since the epoch
    (a negative time as its two's complement) and nanoseconds."""

    comptime SIZE: Int = 88
    """The struct's bytes on the wire."""

    var ino: UInt64
    """The inode number."""
    var size: UInt64
    """The size in bytes."""
    var blocks: UInt64
    """The number of 512-byte blocks."""
    var atime: UInt64
    """The access time, seconds (`Timestamp.wire_secs`)."""
    var mtime: UInt64
    """The modification time, seconds."""
    var ctime: UInt64
    """The status change time, seconds."""
    var atimensec: UInt32
    """The access time, nanoseconds."""
    var mtimensec: UInt32
    """The modification time, nanoseconds."""
    var ctimensec: UInt32
    """The status change time, nanoseconds."""
    var mode: UInt32
    """The file type and mode bits (`st_mode`)."""
    var nlink: UInt32
    """The link count."""
    var uid: UInt32
    """The owner."""
    var gid: UInt32
    """The group."""
    var rdev: UInt32
    """The device number of a device node."""
    var blksize: UInt32
    """The preferred I/O size."""
    var flags: UInt32
    """`FUSE_ATTR_*` flags."""

    def __init__(
        out self,
        *,
        ino: UInt64 = 0,
        size: UInt64 = 0,
        blocks: UInt64 = 0,
        atime: UInt64 = 0,
        mtime: UInt64 = 0,
        ctime: UInt64 = 0,
        atimensec: UInt32 = 0,
        mtimensec: UInt32 = 0,
        ctimensec: UInt32 = 0,
        mode: UInt32 = 0,
        nlink: UInt32 = 0,
        uid: UInt32 = 0,
        gid: UInt32 = 0,
        rdev: UInt32 = 0,
        blksize: UInt32 = 0,
        flags: UInt32 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.ino = ino
        self.size = size
        self.blocks = blocks
        self.atime = atime
        self.mtime = mtime
        self.ctime = ctime
        self.atimensec = atimensec
        self.mtimensec = mtimensec
        self.ctimensec = ctimensec
        self.mode = mode
        self.nlink = nlink
        self.uid = uid
        self.gid = gid
        self.rdev = rdev
        self.blksize = blksize
        self.flags = flags

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> Attr:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_attr")
        return Attr(
            ino=_u64(bytes, 0),
            size=_u64(bytes, 8),
            blocks=_u64(bytes, 16),
            atime=_u64(bytes, 24),
            mtime=_u64(bytes, 32),
            ctime=_u64(bytes, 40),
            atimensec=_u32(bytes, 48),
            mtimensec=_u32(bytes, 52),
            ctimensec=_u32(bytes, 56),
            mode=_u32(bytes, 60),
            nlink=_u32(bytes, 64),
            uid=_u32(bytes, 68),
            gid=_u32(bytes, 72),
            rdev=_u32(bytes, 76),
            blksize=_u32(bytes, 80),
            flags=_u32(bytes, 84),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u64(out, self.ino)
        _put_u64(out, self.size)
        _put_u64(out, self.blocks)
        _put_u64(out, self.atime)
        _put_u64(out, self.mtime)
        _put_u64(out, self.ctime)
        _put_u32(out, self.atimensec)
        _put_u32(out, self.mtimensec)
        _put_u32(out, self.ctimensec)
        _put_u32(out, self.mode)
        _put_u32(out, self.nlink)
        _put_u32(out, self.uid)
        _put_u32(out, self.gid)
        _put_u32(out, self.rdev)
        _put_u32(out, self.blksize)
        _put_u32(out, self.flags)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct Kstatfs(Equatable, ImplicitlyCopyable):
    """`fuse_kstatfs`: the statistics of the file system."""

    comptime SIZE: Int = 80
    """The struct's bytes on the wire."""

    var blocks: UInt64
    """Total blocks."""
    var bfree: UInt64
    """Free blocks."""
    var bavail: UInt64
    """Free blocks available to an unprivileged user."""
    var files: UInt64
    """Total inodes."""
    var ffree: UInt64
    """Free inodes."""
    var bsize: UInt32
    """The block size."""
    var namelen: UInt32
    """The longest name."""
    var frsize: UInt32
    """The fragment size."""

    def __init__(
        out self,
        *,
        blocks: UInt64 = 0,
        bfree: UInt64 = 0,
        bavail: UInt64 = 0,
        files: UInt64 = 0,
        ffree: UInt64 = 0,
        bsize: UInt32 = 0,
        namelen: UInt32 = 0,
        frsize: UInt32 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.blocks = blocks
        self.bfree = bfree
        self.bavail = bavail
        self.files = files
        self.ffree = ffree
        self.bsize = bsize
        self.namelen = namelen
        self.frsize = frsize

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> Kstatfs:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_kstatfs")
        return Kstatfs(
            blocks=_u64(bytes, 0),
            bfree=_u64(bytes, 8),
            bavail=_u64(bytes, 16),
            files=_u64(bytes, 24),
            ffree=_u64(bytes, 32),
            bsize=_u32(bytes, 40),
            namelen=_u32(bytes, 44),
            frsize=_u32(bytes, 48),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u64(out, self.blocks)
        _put_u64(out, self.bfree)
        _put_u64(out, self.bavail)
        _put_u64(out, self.files)
        _put_u64(out, self.ffree)
        _put_u32(out, self.bsize)
        _put_u32(out, self.namelen)
        _put_u32(out, self.frsize)
        _put_zeros(out, 28)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct EntryOut(Equatable, ImplicitlyCopyable):
    """`fuse_entry_out`: the reply to LOOKUP, and the entry of CREATE and of a
    READDIRPLUS record."""

    comptime SIZE: Int = 128
    """The struct's bytes on the wire."""

    var nodeid: UInt64
    """The node id; 0 in READDIRPLUS means no entry, the name only."""
    var generation: UInt64
    """The generation: `nodeid` and `generation` are unique for the life of the
    file system."""
    var entry_valid: UInt64
    """How long the name stays valid, seconds."""
    var attr_valid: UInt64
    """How long the attributes stay valid, seconds."""
    var entry_valid_nsec: UInt32
    """How long the name stays valid, nanoseconds."""
    var attr_valid_nsec: UInt32
    """How long the attributes stay valid, nanoseconds."""
    var attr: Attr
    """The attributes."""

    def __init__(
        out self,
        *,
        nodeid: UInt64 = 0,
        generation: UInt64 = 0,
        entry_valid: UInt64 = 0,
        attr_valid: UInt64 = 0,
        entry_valid_nsec: UInt32 = 0,
        attr_valid_nsec: UInt32 = 0,
        attr: Attr = Attr(),
    ):
        """Every field by name; a field not named is zero."""
        self.nodeid = nodeid
        self.generation = generation
        self.entry_valid = entry_valid
        self.attr_valid = attr_valid
        self.entry_valid_nsec = entry_valid_nsec
        self.attr_valid_nsec = attr_valid_nsec
        self.attr = attr

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> EntryOut:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_entry_out")
        return EntryOut(
            nodeid=_u64(bytes, 0),
            generation=_u64(bytes, 8),
            entry_valid=_u64(bytes, 16),
            attr_valid=_u64(bytes, 24),
            entry_valid_nsec=_u32(bytes, 32),
            attr_valid_nsec=_u32(bytes, 36),
            attr=Attr.decode(bytes[40:]),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u64(out, self.nodeid)
        _put_u64(out, self.generation)
        _put_u64(out, self.entry_valid)
        _put_u64(out, self.attr_valid)
        _put_u32(out, self.entry_valid_nsec)
        _put_u32(out, self.attr_valid_nsec)
        self.attr.encode_into(out)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct AttrOut(Equatable, ImplicitlyCopyable):
    """`fuse_attr_out`: the reply to GETATTR and SETATTR."""

    comptime SIZE: Int = 104
    """The struct's bytes on the wire."""

    var attr_valid: UInt64
    """How long the attributes stay valid, seconds."""
    var attr_valid_nsec: UInt32
    """How long the attributes stay valid, nanoseconds."""
    var attr: Attr
    """The attributes."""

    def __init__(
        out self,
        *,
        attr_valid: UInt64 = 0,
        attr_valid_nsec: UInt32 = 0,
        attr: Attr = Attr(),
    ):
        """Every field by name; a field not named is zero."""
        self.attr_valid = attr_valid
        self.attr_valid_nsec = attr_valid_nsec
        self.attr = attr

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> AttrOut:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_attr_out")
        return AttrOut(
            attr_valid=_u64(bytes, 0),
            attr_valid_nsec=_u32(bytes, 8),
            attr=Attr.decode(bytes[16:]),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u64(out, self.attr_valid)
        _put_u32(out, self.attr_valid_nsec)
        _put_zeros(out, 4)
        self.attr.encode_into(out)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct OpenOut(Equatable, ImplicitlyCopyable):
    """`fuse_open_out`: the reply to OPEN and OPENDIR, and the handle of
    CREATE."""

    comptime SIZE: Int = 16
    """The struct's bytes on the wire."""

    var fh: UInt64
    """The file handle."""
    var open_flags: UInt32
    """`FOPEN_*` flags."""
    var backing_id: Int32
    """The passthrough backing id, with `FOPEN_PASSTHROUGH`; otherwise 0."""

    def __init__(
        out self,
        *,
        fh: UInt64 = 0,
        open_flags: UInt32 = 0,
        backing_id: Int32 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.fh = fh
        self.open_flags = open_flags
        self.backing_id = backing_id

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> OpenOut:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_open_out")
        return OpenOut(
            fh=_u64(bytes, 0),
            open_flags=_u32(bytes, 8),
            backing_id=_i32(bytes, 12),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u64(out, self.fh)
        _put_u32(out, self.open_flags)
        _put_i32(out, self.backing_id)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct WriteOut(Equatable, ImplicitlyCopyable):
    """`fuse_write_out`: the reply to WRITE."""

    comptime SIZE: Int = 8
    """The struct's bytes on the wire."""

    var size: UInt32
    """The number of bytes written."""

    def __init__(
        out self,
        *,
        size: UInt32 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.size = size

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> WriteOut:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_write_out")
        return WriteOut(
            size=_u32(bytes, 0),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u32(out, self.size)
        _put_zeros(out, 4)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct StatfsOut(Equatable, ImplicitlyCopyable):
    """`fuse_statfs_out`: the reply to STATFS."""

    comptime SIZE: Int = 80
    """The struct's bytes on the wire."""

    var st: Kstatfs
    """The statistics."""

    def __init__(
        out self,
        *,
        st: Kstatfs = Kstatfs(),
    ):
        """Every field by name; a field not named is zero."""
        self.st = st

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> StatfsOut:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_statfs_out")
        return StatfsOut(
            st=Kstatfs.decode(bytes[0:]),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        self.st.encode_into(out)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct InitOut(Equatable, ImplicitlyCopyable):
    """`fuse_init_out`: the reply to INIT (`InitConfig.negotiate`)."""

    comptime SIZE: Int = 64
    """The struct's bytes on the wire."""

    var major: UInt32
    """The major version."""
    var minor: UInt32
    """The minor version both sides use."""
    var max_readahead: UInt32
    """The readahead limit, bytes."""
    var flags: UInt32
    """The low 32 bits of the flags granted."""
    var max_background: UInt16
    """The most background requests."""
    var congestion_threshold: UInt16
    """The background requests at which the kernel marks the connection
    congested."""
    var max_write: UInt32
    """The largest WRITE, bytes."""
    var time_gran: UInt32
    """The time granularity, nanoseconds."""
    var max_pages: UInt16
    """The largest request, pages (with `FUSE_MAX_PAGES`)."""
    var map_alignment: UInt16
    """The DAX mapping alignment."""
    var flags2: UInt32
    """The high 32 bits of the flags granted (with `FUSE_INIT_EXT`)."""
    var max_stack_depth: UInt32
    """The passthrough stacking depth."""
    var request_timeout: UInt16
    """The request timeout, seconds; 0 for none."""

    def __init__(
        out self,
        *,
        major: UInt32 = 0,
        minor: UInt32 = 0,
        max_readahead: UInt32 = 0,
        flags: UInt32 = 0,
        max_background: UInt16 = 0,
        congestion_threshold: UInt16 = 0,
        max_write: UInt32 = 0,
        time_gran: UInt32 = 0,
        max_pages: UInt16 = 0,
        map_alignment: UInt16 = 0,
        flags2: UInt32 = 0,
        max_stack_depth: UInt32 = 0,
        request_timeout: UInt16 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.major = major
        self.minor = minor
        self.max_readahead = max_readahead
        self.flags = flags
        self.max_background = max_background
        self.congestion_threshold = congestion_threshold
        self.max_write = max_write
        self.time_gran = time_gran
        self.max_pages = max_pages
        self.map_alignment = map_alignment
        self.flags2 = flags2
        self.max_stack_depth = max_stack_depth
        self.request_timeout = request_timeout

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> InitOut:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_init_out")
        return InitOut._read(bytes)

    @staticmethod
    def _read(bytes: Span[UInt8, _]) -> InitOut:
        """The struct at the start of `bytes`, which holds at least `SIZE`
        bytes: the caller has checked."""
        return InitOut(
            major=_u32(bytes, 0),
            minor=_u32(bytes, 4),
            max_readahead=_u32(bytes, 8),
            flags=_u32(bytes, 12),
            max_background=_u16(bytes, 16),
            congestion_threshold=_u16(bytes, 18),
            max_write=_u32(bytes, 20),
            time_gran=_u32(bytes, 24),
            max_pages=_u16(bytes, 28),
            map_alignment=_u16(bytes, 30),
            flags2=_u32(bytes, 32),
            max_stack_depth=_u32(bytes, 36),
            request_timeout=_u16(bytes, 40),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u32(out, self.major)
        _put_u32(out, self.minor)
        _put_u32(out, self.max_readahead)
        _put_u32(out, self.flags)
        _put_u16(out, self.max_background)
        _put_u16(out, self.congestion_threshold)
        _put_u32(out, self.max_write)
        _put_u32(out, self.time_gran)
        _put_u16(out, self.max_pages)
        _put_u16(out, self.map_alignment)
        _put_u32(out, self.flags2)
        _put_u32(out, self.max_stack_depth)
        _put_u16(out, self.request_timeout)
        _put_zeros(out, 22)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct Dirent(Equatable, ImplicitlyCopyable):
    """`fuse_dirent`: one READDIR record without its name, which follows it:
    `namelen` bytes and zero padding to 8 bytes."""

    comptime SIZE: Int = 24
    """The struct's bytes on the wire."""

    var ino: UInt64
    """The inode number."""
    var off: UInt64
    """The offset of the next record: the READDIR offset that resumes after
    this one."""
    var namelen: UInt32
    """The length of the name."""
    var typ: UInt32
    """The file type (`DT_*`, `EntryKind.dtype`); `type` in `fuse.h`."""

    def __init__(
        out self,
        *,
        ino: UInt64 = 0,
        off: UInt64 = 0,
        namelen: UInt32 = 0,
        typ: UInt32 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.ino = ino
        self.off = off
        self.namelen = namelen
        self.typ = typ

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> Dirent:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_dirent")
        return Dirent(
            ino=_u64(bytes, 0),
            off=_u64(bytes, 8),
            namelen=_u32(bytes, 16),
            typ=_u32(bytes, 20),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u64(out, self.ino)
        _put_u64(out, self.off)
        _put_u32(out, self.namelen)
        _put_u32(out, self.typ)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct DirentPlus(Equatable, ImplicitlyCopyable):
    """`fuse_direntplus`: one READDIRPLUS record without its name."""

    comptime SIZE: Int = 152
    """The struct's bytes on the wire."""

    var entry_out: EntryOut
    """The entry, as LOOKUP would answer it."""
    var dirent: Dirent
    """The directory entry."""

    def __init__(
        out self,
        *,
        entry_out: EntryOut = EntryOut(),
        dirent: Dirent = Dirent(),
    ):
        """Every field by name; a field not named is zero."""
        self.entry_out = entry_out
        self.dirent = dirent

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> DirentPlus:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_direntplus")
        return DirentPlus(
            entry_out=EntryOut.decode(bytes[0:]),
            dirent=Dirent.decode(bytes[128:]),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        self.entry_out.encode_into(out)
        self.dirent.encode_into(out)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()
