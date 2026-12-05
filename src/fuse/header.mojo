# =============================================================================
# fuse/header.mojo — the head of every request and of every reply.
# =============================================================================
#
# `InHeader` is `fuse_in_header`, the 40 bytes before a request's arguments;
# `parse_request` (operation.mojo) reads it and refuses a frame it does not
# cover. `OutHeader` is `fuse_out_header`, the 16 bytes before a reply's
# payload: `OutHeader.success` and `OutHeader.failure` make the header of a
# reply, its `len` counting the header and the payload.
# =============================================================================

from fuse.abi import OUT_HEADER_LEN
from fuse.error import Errno, FuseError
from fuse.opcode import Opcode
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


struct InHeader(Equatable, ImplicitlyCopyable):
    """`fuse_in_header`: the head of every request."""

    comptime SIZE: Int = 40
    """The struct's bytes on the wire."""

    var len: UInt32
    """The request's length, the header included."""
    var opcode: UInt32
    """The raw opcode (`Opcode.from_code`)."""
    var unique: UInt64
    """The request id a reply names; bit 63 marks a resent request
    (`UNIQUE_RESEND`)."""
    var nodeid: UInt64
    """The node the request is about."""
    var uid: UInt32
    """The caller's uid."""
    var gid: UInt32
    """The caller's gid."""
    var pid: UInt32
    """The caller's pid."""
    var total_extlen: UInt16
    """The length of the extensions after the arguments, in 8-byte units."""

    def __init__(
        out self,
        *,
        len: UInt32 = 0,
        opcode: UInt32 = 0,
        unique: UInt64 = 0,
        nodeid: UInt64 = 0,
        uid: UInt32 = 0,
        gid: UInt32 = 0,
        pid: UInt32 = 0,
        total_extlen: UInt16 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.len = len
        self.opcode = opcode
        self.unique = unique
        self.nodeid = nodeid
        self.uid = uid
        self.gid = gid
        self.pid = pid
        self.total_extlen = total_extlen

    def op(self) -> Optional[Opcode]:
        """The opcode the package decodes, or none for one it refuses
        `UNIMPLEMENTED_OPCODE` (answered `ENOSYS`)."""
        return Opcode.from_code(self.opcode)

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> InHeader:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_in_header")
        return InHeader(
            len=_u32(bytes, 0),
            opcode=_u32(bytes, 4),
            unique=_u64(bytes, 8),
            nodeid=_u64(bytes, 16),
            uid=_u32(bytes, 24),
            gid=_u32(bytes, 28),
            pid=_u32(bytes, 32),
            total_extlen=_u16(bytes, 36),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u32(out, self.len)
        _put_u32(out, self.opcode)
        _put_u64(out, self.unique)
        _put_u64(out, self.nodeid)
        _put_u32(out, self.uid)
        _put_u32(out, self.gid)
        _put_u32(out, self.pid)
        _put_u16(out, self.total_extlen)
        _put_zeros(out, 2)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


struct OutHeader(Equatable, ImplicitlyCopyable):
    """`fuse_out_header`: the head of every reply."""

    comptime SIZE: Int = 16
    """The struct's bytes on the wire."""

    var len: UInt32
    """The reply's length, the header included."""
    var error: Int32
    """0, or a negated errno."""
    var unique: UInt64
    """The id of the request answered."""

    def __init__(
        out self,
        *,
        len: UInt32 = 0,
        error: Int32 = 0,
        unique: UInt64 = 0,
    ):
        """Every field by name; a field not named is zero."""
        self.len = len
        self.error = error
        self.unique = unique

    @staticmethod
    def success(unique: UInt64, payload_len: Int) -> OutHeader:
        """The header of a reply to request `unique` that succeeds with
        `payload_len` bytes after the header. A `len` past `UInt32.MAX`
        is written as `UInt32.MAX`; FUSE replies are far below it."""
        return OutHeader(len=_reply_len(payload_len), error=0, unique=unique)

    @staticmethod
    def failure(unique: UInt64, errno: Errno) -> OutHeader:
        """The header of a reply to request `unique` that fails with `errno`:
        no payload, and the errno negated (with wrapping, so `Int32.MIN`
        stays itself)."""
        return OutHeader(
            len=UInt32(OUT_HEADER_LEN), error=Int32(0) - errno.value, unique=unique
        )

    @staticmethod
    def decode(bytes: Span[UInt8, _]) raises FuseError -> OutHeader:
        """The struct at the start of `bytes`; the bytes after it are not read.
        Refuses `SHORT_BODY` when `bytes` is shorter than `SIZE`."""
        _need(bytes, Self.SIZE, "fuse_out_header")
        return OutHeader(
            len=_u32(bytes, 0),
            error=_i32(bytes, 4),
            unique=_u64(bytes, 8),
        )

    def encode_into(self, mut out: List[UInt8]):
        """Appends the struct's `SIZE` bytes, padding and unused fields as
        zeros."""
        _put_u32(out, self.len)
        _put_i32(out, self.error)
        _put_u64(out, self.unique)

    def encode(self) -> List[UInt8]:
        """The struct's `SIZE` bytes."""
        var out = List[UInt8](capacity=Self.SIZE)
        self.encode_into(out)
        return out^

    def __eq__(self, other: Self) -> Bool:
        """Every field equal: the two encode to the same bytes."""
        return self.encode() == other.encode()


# `UInt32.MAX` as an `Int`, written out: `Int(UInt32.MAX)` gives -1.
comptime _U32_MAX: Int = 0xFFFF_FFFF


def _reply_len(payload_len: Int) -> UInt32:
    var total = OUT_HEADER_LEN + payload_len
    if total > _U32_MAX:
        return UInt32.MAX
    return UInt32(total)
