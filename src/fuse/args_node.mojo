# =============================================================================
# fuse/args_node.mojo — the argument structs of the requests about nodes:
# FORGET and BATCH_FORGET, GETATTR and SETATTR, MKDIR, RENAME and RENAME2,
# MKNOD, LINK, INIT and INTERRUPT.
# =============================================================================
#
# Each struct is its `fuse.h` namesake of protocol 7.45, field for field and
# at the same offsets (`tests/test_layout.mojo` checks every offset against
# `tsfuse`'s layout probe). `decode` reads one from the start of a span,
# `encode` writes its `SIZE` bytes. A padding or unused field is not kept: it
# is skipped when read and written as zeros, as the kernel writes it.
# =============================================================================

from fuse.error import FuseError
from fuse.wire_bytes import _need, _put_u32, _put_u64, _put_zeros, _u32, _u64


struct ForgetIn(Equatable, ImplicitlyCopyable):
    """`fuse_forget_in`: the argument of FORGET."""

    comptime SIZE: Int = 8
    """The struct's bytes on the wire."""

    var nlookup: UInt64
    """The number of lookups to forget."""

    def __init__(
        out self,
        *,
        nlookup: UInt64 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.nlookup = nlookup

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> ForgetIn:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_forget_in")
        return ForgetIn(
            nlookup=_u64(bytes, 0),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u64(out, self.nlookup)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct ForgetOne(Equatable, ImplicitlyCopyable):
    """`fuse_forget_one`: one node of a BATCH_FORGET."""

    comptime SIZE: Int = 16
    """The struct's bytes on the wire."""

    var nodeid: UInt64
    """The node."""
    var nlookup: UInt64
    """The number of lookups to forget."""

    def __init__(
        out self,
        *,
        nodeid: UInt64 = 0,
        nlookup: UInt64 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.nodeid = nodeid
        self.nlookup = nlookup

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> ForgetOne:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_forget_one")
        return ForgetOne(
            nodeid=_u64(bytes, 0),
            nlookup=_u64(bytes, 8),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u64(out, self.nodeid)
        _put_u64(out, self.nlookup)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct BatchForgetIn(Equatable, ImplicitlyCopyable):
    """`fuse_batch_forget_in`: the argument of BATCH_FORGET, followed by
    `count` `ForgetOne`."""

    comptime SIZE: Int = 8
    """The struct's bytes on the wire."""

    var count: UInt32
    """The number of `ForgetOne` that follow."""

    def __init__(
        out self,
        *,
        count: UInt32 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.count = count

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> BatchForgetIn:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_batch_forget_in")
        return BatchForgetIn(
            count=_u32(bytes, 0),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u32(out, self.count)
        _put_zeros(out, 4)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct GetattrIn(Equatable, ImplicitlyCopyable):
    """`fuse_getattr_in`: the argument of GETATTR."""

    comptime SIZE: Int = 16
    """The struct's bytes on the wire."""

    var getattr_flags: UInt32
    """`FUSE_GETATTR_*` flags."""
    var fh: UInt64
    """The file handle, with `FUSE_GETATTR_FH`."""

    def __init__(
        out self,
        *,
        getattr_flags: UInt32 = 0,
        fh: UInt64 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.getattr_flags = getattr_flags
        self.fh = fh

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> GetattrIn:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_getattr_in")
        return GetattrIn(
            getattr_flags=_u32(bytes, 0),
            fh=_u64(bytes, 8),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u32(out, self.getattr_flags)
        _put_zeros(out, 4)
        _put_u64(out, self.fh)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct SetattrIn(Equatable, ImplicitlyCopyable):
    """`fuse_setattr_in`: the argument of SETATTR; `valid` says which fields
    are set (`FATTR_*`)."""

    comptime SIZE: Int = 88
    """The struct's bytes on the wire."""

    var valid: UInt32
    """The `FATTR_*` bits of the fields that are set."""
    var fh: UInt64
    """The file handle (`FATTR_FH`)."""
    var size: UInt64
    """The new size (`FATTR_SIZE`)."""
    var lock_owner: UInt64
    """The lock owner."""
    var atime: UInt64
    """The access time, seconds (`FATTR_ATIME`)."""
    var mtime: UInt64
    """The modification time, seconds (`FATTR_MTIME`)."""
    var ctime: UInt64
    """The status change time, seconds (`FATTR_CTIME`)."""
    var atimensec: UInt32
    """The access time, nanoseconds."""
    var mtimensec: UInt32
    """The modification time, nanoseconds."""
    var ctimensec: UInt32
    """The status change time, nanoseconds."""
    var mode: UInt32
    """The new mode (`FATTR_MODE`)."""
    var uid: UInt32
    """The new owner (`FATTR_UID`)."""
    var gid: UInt32
    """The new group (`FATTR_GID`)."""

    def __init__(
        out self,
        *,
        valid: UInt32 = 0,
        fh: UInt64 = 0,
        size: UInt64 = 0,
        lock_owner: UInt64 = 0,
        atime: UInt64 = 0,
        mtime: UInt64 = 0,
        ctime: UInt64 = 0,
        atimensec: UInt32 = 0,
        mtimensec: UInt32 = 0,
        ctimensec: UInt32 = 0,
        mode: UInt32 = 0,
        uid: UInt32 = 0,
        gid: UInt32 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.valid = valid
        self.fh = fh
        self.size = size
        self.lock_owner = lock_owner
        self.atime = atime
        self.mtime = mtime
        self.ctime = ctime
        self.atimensec = atimensec
        self.mtimensec = mtimensec
        self.ctimensec = ctimensec
        self.mode = mode
        self.uid = uid
        self.gid = gid

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> SetattrIn:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_setattr_in")
        return SetattrIn(
            valid=_u32(bytes, 0),
            fh=_u64(bytes, 8),
            size=_u64(bytes, 16),
            lock_owner=_u64(bytes, 24),
            atime=_u64(bytes, 32),
            mtime=_u64(bytes, 40),
            ctime=_u64(bytes, 48),
            atimensec=_u32(bytes, 56),
            mtimensec=_u32(bytes, 60),
            ctimensec=_u32(bytes, 64),
            mode=_u32(bytes, 68),
            uid=_u32(bytes, 76),
            gid=_u32(bytes, 80),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u32(out, self.valid)
        _put_zeros(out, 4)
        _put_u64(out, self.fh)
        _put_u64(out, self.size)
        _put_u64(out, self.lock_owner)
        _put_u64(out, self.atime)
        _put_u64(out, self.mtime)
        _put_u64(out, self.ctime)
        _put_u32(out, self.atimensec)
        _put_u32(out, self.mtimensec)
        _put_u32(out, self.ctimensec)
        _put_u32(out, self.mode)
        _put_zeros(out, 4)
        _put_u32(out, self.uid)
        _put_u32(out, self.gid)
        _put_zeros(out, 4)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct MkdirIn(Equatable, ImplicitlyCopyable):
    """`fuse_mkdir_in`: the argument of MKDIR, followed by the name."""

    comptime SIZE: Int = 8
    """The struct's bytes on the wire."""

    var mode: UInt32
    """The mode of the new directory."""
    var umask: UInt32
    """The caller's umask."""

    def __init__(
        out self,
        *,
        mode: UInt32 = 0,
        umask: UInt32 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.mode = mode
        self.umask = umask

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> MkdirIn:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_mkdir_in")
        return MkdirIn(
            mode=_u32(bytes, 0),
            umask=_u32(bytes, 4),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u32(out, self.mode)
        _put_u32(out, self.umask)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct RenameIn(Equatable, ImplicitlyCopyable):
    """`fuse_rename_in`: the argument of RENAME, followed by the old and the
    new name."""

    comptime SIZE: Int = 8
    """The struct's bytes on the wire."""

    var newdir: UInt64
    """The new parent directory."""

    def __init__(
        out self,
        *,
        newdir: UInt64 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.newdir = newdir

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> RenameIn:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_rename_in")
        return RenameIn(
            newdir=_u64(bytes, 0),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u64(out, self.newdir)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct Rename2In(Equatable, ImplicitlyCopyable):
    """`fuse_rename2_in`: the argument of RENAME2, followed by the old and the
    new name."""

    comptime SIZE: Int = 16
    """The struct's bytes on the wire."""

    var newdir: UInt64
    """The new parent directory."""
    var flags: UInt32
    """The `RENAME_*` flags of `renameat2(2)`."""

    def __init__(
        out self,
        *,
        newdir: UInt64 = 0,
        flags: UInt32 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.newdir = newdir
        self.flags = flags

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> Rename2In:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_rename2_in")
        return Rename2In(
            newdir=_u64(bytes, 0),
            flags=_u32(bytes, 8),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u64(out, self.newdir)
        _put_u32(out, self.flags)
        _put_zeros(out, 4)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct MknodIn(Equatable, ImplicitlyCopyable):
    """`fuse_mknod_in`: the argument of MKNOD, followed by the name."""

    comptime SIZE: Int = 16
    """The struct's bytes on the wire."""

    var mode: UInt32
    """The mode of the new node: its type and permission bits."""
    var rdev: UInt32
    """The device number of a device node."""
    var umask: UInt32
    """The caller's umask."""

    def __init__(
        out self,
        *,
        mode: UInt32 = 0,
        rdev: UInt32 = 0,
        umask: UInt32 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.mode = mode
        self.rdev = rdev
        self.umask = umask

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> MknodIn:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_mknod_in")
        return MknodIn(
            mode=_u32(bytes, 0),
            rdev=_u32(bytes, 4),
            umask=_u32(bytes, 8),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u32(out, self.mode)
        _put_u32(out, self.rdev)
        _put_u32(out, self.umask)
        _put_zeros(out, 4)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct LinkIn(Equatable, ImplicitlyCopyable):
    """`fuse_link_in`: the argument of LINK, followed by the new name; the
    request's node is the new parent."""

    comptime SIZE: Int = 8
    """The struct's bytes on the wire."""

    var oldnodeid: UInt64
    """The node linked."""

    def __init__(
        out self,
        *,
        oldnodeid: UInt64 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.oldnodeid = oldnodeid

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> LinkIn:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_link_in")
        return LinkIn(
            oldnodeid=_u64(bytes, 0),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u64(out, self.oldnodeid)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct InitIn(Equatable, ImplicitlyCopyable):
    """`fuse_init_in`: the argument of INIT. A kernel before 7.36 sends its
    first 16 bytes only (`Operation.init_in` reads the rest as zeros)."""

    comptime SIZE: Int = 64
    """The struct's bytes on the wire."""

    var major: UInt32
    """The kernel's major version."""
    var minor: UInt32
    """The kernel's minor version."""
    var max_readahead: UInt32
    """The kernel's readahead limit, bytes."""
    var flags: UInt32
    """The low 32 bits of the flags the kernel offers."""
    var flags2: UInt32
    """The high 32 bits, if `flags` has `FUSE_INIT_EXT`."""

    def __init__(
        out self,
        *,
        major: UInt32 = 0,
        minor: UInt32 = 0,
        max_readahead: UInt32 = 0,
        flags: UInt32 = 0,
        flags2: UInt32 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.major = major
        self.minor = minor
        self.max_readahead = max_readahead
        self.flags = flags
        self.flags2 = flags2

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> InitIn:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_init_in")
        return InitIn(
            major=_u32(bytes, 0),
            minor=_u32(bytes, 4),
            max_readahead=_u32(bytes, 8),
            flags=_u32(bytes, 12),
            flags2=_u32(bytes, 16),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u32(out, self.major)
        _put_u32(out, self.minor)
        _put_u32(out, self.max_readahead)
        _put_u32(out, self.flags)
        _put_u32(out, self.flags2)
        _put_zeros(out, 44)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct InterruptIn(Equatable, ImplicitlyCopyable):
    """`fuse_interrupt_in`: the argument of INTERRUPT."""

    comptime SIZE: Int = 8
    """The struct's bytes on the wire."""

    var unique: UInt64
    """The id of the request to interrupt."""

    def __init__(
        out self,
        *,
        unique: UInt64 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.unique = unique

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> InterruptIn:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_interrupt_in")
        return InterruptIn(
            unique=_u64(bytes, 0),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u64(out, self.unique)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()
