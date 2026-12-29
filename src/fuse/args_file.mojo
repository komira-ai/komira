# =============================================================================
# fuse/args_file.mojo — the argument structs of the requests about open files
# and directories: OPEN and OPENDIR, CREATE, RELEASE and RELEASEDIR, FLUSH,
# READ, READDIR and READDIRPLUS, WRITE and FSYNC.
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


struct OpenIn(Equatable, ImplicitlyCopyable):
    """`fuse_open_in`: the argument of OPEN and OPENDIR."""

    comptime SIZE: Int = 8
    """The struct's bytes on the wire."""

    var flags: UInt32
    """The `open(2)` flags."""
    var open_flags: UInt32
    """`FUSE_OPEN_*` flags."""

    def __init__(
        out self,
        *,
        flags: UInt32 = 0,
        open_flags: UInt32 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.flags = flags
        self.open_flags = open_flags

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> OpenIn:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_open_in")
        return OpenIn(
            flags=_u32(bytes, 0),
            open_flags=_u32(bytes, 4),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u32(out, self.flags)
        _put_u32(out, self.open_flags)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct CreateIn(Equatable, ImplicitlyCopyable):
    """`fuse_create_in`: the argument of CREATE, followed by the name."""

    comptime SIZE: Int = 16
    """The struct's bytes on the wire."""

    var flags: UInt32
    """The `open(2)` flags."""
    var mode: UInt32
    """The mode of the new file."""
    var umask: UInt32
    """The caller's umask."""
    var open_flags: UInt32
    """`FUSE_OPEN_*` flags."""

    def __init__(
        out self,
        *,
        flags: UInt32 = 0,
        mode: UInt32 = 0,
        umask: UInt32 = 0,
        open_flags: UInt32 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.flags = flags
        self.mode = mode
        self.umask = umask
        self.open_flags = open_flags

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> CreateIn:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_create_in")
        return CreateIn(
            flags=_u32(bytes, 0),
            mode=_u32(bytes, 4),
            umask=_u32(bytes, 8),
            open_flags=_u32(bytes, 12),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u32(out, self.flags)
        _put_u32(out, self.mode)
        _put_u32(out, self.umask)
        _put_u32(out, self.open_flags)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct ReleaseIn(Equatable, ImplicitlyCopyable):
    """`fuse_release_in`: the argument of RELEASE and RELEASEDIR."""

    comptime SIZE: Int = 24
    """The struct's bytes on the wire."""

    var fh: UInt64
    """The file handle."""
    var flags: UInt32
    """The `open(2)` flags."""
    var release_flags: UInt32
    """`FUSE_RELEASE_*` flags."""
    var lock_owner: UInt64
    """The lock owner."""

    def __init__(
        out self,
        *,
        fh: UInt64 = 0,
        flags: UInt32 = 0,
        release_flags: UInt32 = 0,
        lock_owner: UInt64 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.fh = fh
        self.flags = flags
        self.release_flags = release_flags
        self.lock_owner = lock_owner

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> ReleaseIn:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_release_in")
        return ReleaseIn(
            fh=_u64(bytes, 0),
            flags=_u32(bytes, 8),
            release_flags=_u32(bytes, 12),
            lock_owner=_u64(bytes, 16),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u64(out, self.fh)
        _put_u32(out, self.flags)
        _put_u32(out, self.release_flags)
        _put_u64(out, self.lock_owner)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct FlushIn(Equatable, ImplicitlyCopyable):
    """`fuse_flush_in`: the argument of FLUSH."""

    comptime SIZE: Int = 24
    """The struct's bytes on the wire."""

    var fh: UInt64
    """The file handle."""
    var lock_owner: UInt64
    """The lock owner."""

    def __init__(
        out self,
        *,
        fh: UInt64 = 0,
        lock_owner: UInt64 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.fh = fh
        self.lock_owner = lock_owner

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> FlushIn:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_flush_in")
        return FlushIn(
            fh=_u64(bytes, 0),
            lock_owner=_u64(bytes, 16),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u64(out, self.fh)
        _put_zeros(out, 8)
        _put_u64(out, self.lock_owner)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct ReadIn(Equatable, ImplicitlyCopyable):
    """`fuse_read_in`: the argument of READ, READDIR and READDIRPLUS."""

    comptime SIZE: Int = 40
    """The struct's bytes on the wire."""

    var fh: UInt64
    """The file handle."""
    var offset: UInt64
    """The offset; for READDIR the offset of the last entry returned, 0 at the
    start."""
    var size: UInt32
    """The most bytes the reply may hold."""
    var read_flags: UInt32
    """`FUSE_READ_*` flags."""
    var lock_owner: UInt64
    """The lock owner."""
    var flags: UInt32
    """The `open(2)` flags."""

    def __init__(
        out self,
        *,
        fh: UInt64 = 0,
        offset: UInt64 = 0,
        size: UInt32 = 0,
        read_flags: UInt32 = 0,
        lock_owner: UInt64 = 0,
        flags: UInt32 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.fh = fh
        self.offset = offset
        self.size = size
        self.read_flags = read_flags
        self.lock_owner = lock_owner
        self.flags = flags

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> ReadIn:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_read_in")
        return ReadIn(
            fh=_u64(bytes, 0),
            offset=_u64(bytes, 8),
            size=_u32(bytes, 16),
            read_flags=_u32(bytes, 20),
            lock_owner=_u64(bytes, 24),
            flags=_u32(bytes, 32),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u64(out, self.fh)
        _put_u64(out, self.offset)
        _put_u32(out, self.size)
        _put_u32(out, self.read_flags)
        _put_u64(out, self.lock_owner)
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


struct WriteIn(Equatable, ImplicitlyCopyable):
    """`fuse_write_in`: the argument of WRITE, followed by `size` bytes of
    data."""

    comptime SIZE: Int = 40
    """The struct's bytes on the wire."""

    var fh: UInt64
    """The file handle."""
    var offset: UInt64
    """The offset."""
    var size: UInt32
    """The number of data bytes that follow."""
    var write_flags: UInt32
    """`FUSE_WRITE_*` flags."""
    var lock_owner: UInt64
    """The lock owner."""
    var flags: UInt32
    """The `open(2)` flags."""

    def __init__(
        out self,
        *,
        fh: UInt64 = 0,
        offset: UInt64 = 0,
        size: UInt32 = 0,
        write_flags: UInt32 = 0,
        lock_owner: UInt64 = 0,
        flags: UInt32 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.fh = fh
        self.offset = offset
        self.size = size
        self.write_flags = write_flags
        self.lock_owner = lock_owner
        self.flags = flags

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> WriteIn:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_write_in")
        return WriteIn(
            fh=_u64(bytes, 0),
            offset=_u64(bytes, 8),
            size=_u32(bytes, 16),
            write_flags=_u32(bytes, 20),
            lock_owner=_u64(bytes, 24),
            flags=_u32(bytes, 32),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u64(out, self.fh)
        _put_u64(out, self.offset)
        _put_u32(out, self.size)
        _put_u32(out, self.write_flags)
        _put_u64(out, self.lock_owner)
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


struct FsyncIn(Equatable, ImplicitlyCopyable):
    """`fuse_fsync_in`: the argument of FSYNC."""

    comptime SIZE: Int = 16
    """The struct's bytes on the wire."""

    var fh: UInt64
    """The file handle."""
    var fsync_flags: UInt32
    """`FUSE_FSYNC_*` flags."""

    def __init__(
        out self,
        *,
        fh: UInt64 = 0,
        fsync_flags: UInt32 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.fh = fh
        self.fsync_flags = fsync_flags

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> FsyncIn:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_fsync_in")
        return FsyncIn(
            fh=_u64(bytes, 0),
            fsync_flags=_u32(bytes, 8),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u64(out, self.fh)
        _put_u32(out, self.fsync_flags)
        _put_zeros(out, 4)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()
