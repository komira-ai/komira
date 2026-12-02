# =============================================================================
# zip_testing/zip_writer.mojo -- a zip archive written into a buffer, for the
#   tests of the `zip` reader and of the libraries above it.
# =============================================================================
#
# The layout is PKWARE's APPNOTE.TXT: each member is a local file header, its
# name, its data and (with flag bit 3) a data descriptor; then the central
# directory, one header per member; then, for a zip64 archive, the zip64 end
# record and its locator; last the end of central directory record and its
# comment. Every number is little-endian.
#
#   record                        signature    fixed bytes
#   local file header             0x04034b50   30
#   data descriptor               0x08074b50   16 (24 in a zip64 archive)
#   central directory header      0x02014b50   46
#   zip64 end of central dir      0x06064b50   56
#   zip64 end locator             0x07064b50   20
#   end of central directory      0x06054b50   22
#
# A member's data is stored (method 0) or raw deflate (method 8, through
# zlib). A member declaring any other method keeps its bytes as given, so a
# test can show the reader refusing the method. The `with_*` options write a
# header that lies: a wrong CRC-32 or uncompressed size in both headers, or a
# local header whose name, method or CRC-32 differs from the directory's.
# A zip64 archive (`TestZipArchive.zip64`) writes every size and offset as
# 0xFFFFFFFF with the true value in the zip64 extra field (id 0x0001), and
# the zip64 end record and locator, whatever the sizes.
#
# Every other shape a test needs (a cut directory, a bad end record) is made
# by changing bytes of what `bytes()` returns.
# =============================================================================

from zlib import (
    ZLIB_LEVEL_DEFAULT,
    ZLIB_WINDOW_BITS_RAW,
    zlib_compress_bound,
    zlib_crc32,
    zlib_deflate_into,
)

comptime ZIP_METHOD_STORED: UInt16 = 0
"""Compression method 0: the data as it is."""
comptime ZIP_METHOD_DEFLATE: UInt16 = 8
"""Compression method 8: raw deflate (RFC 1951)."""

comptime _SIG_LOCAL: UInt32 = 0x04034B50
comptime _SIG_DESCRIPTOR: UInt32 = 0x08074B50
comptime _SIG_CENTRAL: UInt32 = 0x02014B50
comptime _SIG_ZIP64_END: UInt32 = 0x06064B50
comptime _SIG_ZIP64_LOCATOR: UInt32 = 0x07064B50
comptime _SIG_END: UInt32 = 0x06054B50
comptime _FLAG_DESCRIPTOR: UInt16 = 0x0008
comptime _VERSION_PLAIN: UInt16 = 20
comptime _VERSION_ZIP64: UInt16 = 45
comptime _U32_SENTINEL: UInt32 = 0xFFFFFFFF
comptime _U16_SENTINEL: UInt16 = 0xFFFF


def put_u16(mut out: List[UInt8], v: UInt16):
    """Append `v` as 2 little-endian bytes."""
    out.append(UInt8(v & 0xFF))
    out.append(UInt8(v >> 8))


def put_u32(mut out: List[UInt8], v: UInt32):
    """Append `v` as 4 little-endian bytes."""
    for k in range(4):
        out.append(UInt8((v >> UInt32(8 * k)) & 0xFF))


def put_u64(mut out: List[UInt8], v: UInt64):
    """Append `v` as 8 little-endian bytes."""
    for k in range(8):
        out.append(UInt8((v >> UInt64(8 * k)) & 0xFF))


def _append_bytes(mut out: List[UInt8], data: Span[UInt8, _]):
    for i in range(len(data)):
        out.append(data[i])


struct TestZipMember(Copyable, Movable):
    """One member of a `TestZipArchive`: its name, its uncompressed bytes,
    the method it is written with, and the lies its headers tell."""

    var name: String
    var data: List[UInt8]
    var method: UInt16
    var data_descriptor: Bool
    var extra_flags: UInt16
    var declared_crc32: Optional[UInt32]
    var declared_size: Optional[Int]
    var local_name: Optional[String]
    var local_method: Optional[UInt16]
    var local_crc32: Optional[UInt32]
    var extra_field: List[UInt8]

    def __init__(out self, name: String, var data: List[UInt8], method: UInt16):
        """A member written with `method`: stored (0), deflate (8), or any
        other number, whose data is then kept as given."""
        self.name = name
        self.data = data^
        self.method = method
        self.data_descriptor = False
        self.extra_flags = 0
        self.declared_crc32 = None
        self.declared_size = None
        self.local_name = None
        self.local_method = None
        self.local_crc32 = None
        self.extra_field = List[UInt8]()

    @staticmethod
    def stored(name: String, var data: List[UInt8]) -> Self:
        """A member written as it is (method 0)."""
        return Self(name, data^, ZIP_METHOD_STORED)

    @staticmethod
    def deflated(name: String, var data: List[UInt8]) -> Self:
        """A member written as raw deflate (method 8)."""
        return Self(name, data^, ZIP_METHOD_DEFLATE)

    def with_data_descriptor(var self) -> Self:
        """Set flag bit 3: the local header holds zeros for the CRC-32 and
        sizes, and a data descriptor after the data holds them."""
        self.data_descriptor = True
        return self^

    def with_flags(var self, flags: UInt16) -> Self:
        """OR `flags` into the general purpose flags of both headers (bit 0:
        encrypted)."""
        self.extra_flags = self.extra_flags | flags
        return self^

    def with_declared_crc32(var self, crc: UInt32) -> Self:
        """Declare `crc` as the CRC-32 in both headers and the descriptor."""
        self.declared_crc32 = crc
        return self^

    def with_declared_size(var self, size: Int) -> Self:
        """Declare `size` as the uncompressed size in both headers and the
        descriptor."""
        self.declared_size = size
        return self^

    def with_local_name(var self, name: String) -> Self:
        """Write `name` in the local header in place of the member's name."""
        self.local_name = name
        return self^

    def with_local_method(var self, method: UInt16) -> Self:
        """Write `method` in the local header in place of the member's
        method."""
        self.local_method = method
        return self^

    def with_extra_field(var self, id: UInt16, body: List[UInt8]) -> Self:
        """Write an extra field `id` holding `body` in both headers, before
        any zip64 field."""
        put_u16(self.extra_field, id)
        put_u16(self.extra_field, UInt16(len(body)))
        _append_bytes(self.extra_field, Span[UInt8](body))
        return self^

    def with_local_crc32(var self, crc: UInt32) -> Self:
        """Write `crc` as the local header's CRC-32 (with no data
        descriptor) in place of the declared one."""
        self.local_crc32 = crc
        return self^


struct _Written(Copyable, Movable):
    """What the central directory repeats of a member already written."""

    var name: List[UInt8]
    var extra: List[UInt8]
    var flags: UInt16
    var method: UInt16
    var crc: UInt32
    var compressed: Int
    var uncompressed: Int
    var offset: Int

    def __init__(
        out self,
        var name: List[UInt8],
        var extra: List[UInt8],
        flags: UInt16,
        method: UInt16,
        crc: UInt32,
        compressed: Int,
        uncompressed: Int,
        offset: Int,
    ):
        self.name = name^
        self.extra = extra^
        self.flags = flags
        self.method = method
        self.crc = crc
        self.compressed = compressed
        self.uncompressed = uncompressed
        self.offset = offset


def _compress(member: TestZipMember) raises -> List[UInt8]:
    if member.method != ZIP_METHOD_DEFLATE:
        return member.data.copy()
    var src = Span[UInt8](member.data)
    var bound = zlib_compress_bound(len(src), ZLIB_WINDOW_BITS_RAW)
    var out = List[UInt8](length=bound, fill=UInt8(0))
    var n = zlib_deflate_into(
        Span[UInt8](out), src, ZLIB_LEVEL_DEFAULT, ZLIB_WINDOW_BITS_RAW
    )
    out.resize(n, UInt8(0))
    return out^


def _zip64_extra(uncompressed: Int, compressed: Int, offset: Optional[Int]) -> List[UInt8]:
    """The zip64 extended information extra field (id 0x0001): the two sizes,
    then the local header's offset when given."""
    var body = List[UInt8]()
    put_u64(body, UInt64(uncompressed))
    put_u64(body, UInt64(compressed))
    if offset:
        put_u64(body, UInt64(offset.value()))
    var out = List[UInt8]()
    put_u16(out, 0x0001)
    put_u16(out, UInt16(len(body)))
    _append_bytes(out, Span[UInt8](body))
    return out^


struct TestZipArchive(Movable):
    """The members of an archive, in the order they are written, its comment,
    and whether it is written as zip64."""

    var members: List[TestZipMember]
    var comment: List[UInt8]
    var zip64: Bool

    def __init__(out self):
        """An archive with no members, no comment, not zip64."""
        self.members = List[TestZipMember]()
        self.comment = List[UInt8]()
        self.zip64 = False

    def add(mut self, var member: TestZipMember):
        """Append `member`; members are written in the order added."""
        self.members.append(member^)

    def bytes(self) raises -> List[UInt8]:
        """The whole archive. Raises when the comment is longer than the
        end record can declare (65,535 bytes)."""
        if len(self.comment) > 0xFFFF:
            raise Error(
                "TestZipArchive: a comment of " + String(len(self.comment))
                + " bytes is longer than 65535"
            )
        var out = List[UInt8]()
        var written = List[_Written]()
        var version = _VERSION_ZIP64 if self.zip64 else _VERSION_PLAIN
        for i in range(len(self.members)):
            ref m = self.members[i]
            var packed = _compress(m)
            var crc = zlib_crc32(Span[UInt8](m.data))
            if m.declared_crc32:
                crc = m.declared_crc32.value()
            var size = len(m.data)
            if m.declared_size:
                size = m.declared_size.value()
            var flags = m.extra_flags
            if m.data_descriptor:
                flags = flags | _FLAG_DESCRIPTOR
            var offset = len(out)
            var local_name = m.local_name.value() if m.local_name else m.name
            var local_method = m.local_method.value() if m.local_method else m.method
            var local_crc = m.local_crc32.value() if m.local_crc32 else crc
            put_u32(out, _SIG_LOCAL)
            put_u16(out, version)
            put_u16(out, flags)
            put_u16(out, local_method)
            put_u16(out, 0)  # time
            put_u16(out, 0x21)  # date: 1980-01-01
            var name_bytes = local_name.as_bytes()
            var extra = m.extra_field.copy()
            if m.data_descriptor:
                put_u32(out, 0)
                put_u32(out, 0)
                put_u32(out, 0)
                if self.zip64:
                    _append_bytes(extra, Span[UInt8](_zip64_extra(0, 0, None)))
            elif self.zip64:
                put_u32(out, local_crc)
                put_u32(out, _U32_SENTINEL)
                put_u32(out, _U32_SENTINEL)
                _append_bytes(
                    extra, Span[UInt8](_zip64_extra(size, len(packed), None))
                )
            else:
                put_u32(out, local_crc)
                put_u32(out, UInt32(len(packed)))
                put_u32(out, UInt32(size))
            put_u16(out, UInt16(len(name_bytes)))
            put_u16(out, UInt16(len(extra)))
            _append_bytes(out, name_bytes)
            _append_bytes(out, Span[UInt8](extra))
            _append_bytes(out, Span[UInt8](packed))
            if m.data_descriptor:
                put_u32(out, _SIG_DESCRIPTOR)
                put_u32(out, crc)
                if self.zip64:
                    put_u64(out, UInt64(len(packed)))
                    put_u64(out, UInt64(size))
                else:
                    put_u32(out, UInt32(len(packed)))
                    put_u32(out, UInt32(size))
            var central_name = List[UInt8]()
            _append_bytes(central_name, m.name.as_bytes())
            written.append(
                _Written(
                    central_name^,
                    m.extra_field.copy(),
                    flags,
                    m.method,
                    crc,
                    len(packed),
                    size,
                    offset,
                )
            )
        var dir_start = len(out)
        for i in range(len(written)):
            ref w = written[i]
            var extra = w.extra.copy()
            put_u32(out, _SIG_CENTRAL)
            put_u16(out, version)  # made by
            put_u16(out, version)  # needed
            put_u16(out, w.flags)
            put_u16(out, w.method)
            put_u16(out, 0)
            put_u16(out, 0x21)
            put_u32(out, w.crc)
            if self.zip64:
                put_u32(out, _U32_SENTINEL)
                put_u32(out, _U32_SENTINEL)
                _append_bytes(
                    extra,
                    Span[UInt8](
                        _zip64_extra(w.uncompressed, w.compressed, w.offset)
                    ),
                )
            else:
                put_u32(out, UInt32(w.compressed))
                put_u32(out, UInt32(w.uncompressed))
            put_u16(out, UInt16(len(w.name)))
            put_u16(out, UInt16(len(extra)))
            put_u16(out, 0)  # comment
            put_u16(out, 0)  # disk
            put_u16(out, 0)  # internal attributes
            put_u32(out, 0)  # external attributes
            put_u32(out, _U32_SENTINEL if self.zip64 else UInt32(w.offset))
            _append_bytes(out, Span[UInt8](w.name))
            _append_bytes(out, Span[UInt8](extra))
        var dir_size = len(out) - dir_start
        var count = len(written)
        if self.zip64:
            var record_at = len(out)
            put_u32(out, _SIG_ZIP64_END)
            put_u64(out, 44)  # the record's size after this field
            put_u16(out, _VERSION_ZIP64)
            put_u16(out, _VERSION_ZIP64)
            put_u32(out, 0)  # this disk
            put_u32(out, 0)  # the directory's disk
            put_u64(out, UInt64(count))
            put_u64(out, UInt64(count))
            put_u64(out, UInt64(dir_size))
            put_u64(out, UInt64(dir_start))
            put_u32(out, _SIG_ZIP64_LOCATOR)
            put_u32(out, 0)
            put_u64(out, UInt64(record_at))
            put_u32(out, 1)  # disks
        put_u32(out, _SIG_END)
        put_u16(out, 0)
        put_u16(out, 0)
        if self.zip64:
            put_u16(out, _U16_SENTINEL)
            put_u16(out, _U16_SENTINEL)
            put_u32(out, _U32_SENTINEL)
            put_u32(out, _U32_SENTINEL)
        else:
            put_u16(out, UInt16(count))
            put_u16(out, UInt16(count))
            put_u32(out, UInt32(dir_size))
            put_u32(out, UInt32(dir_start))
        put_u16(out, UInt16(len(self.comment)))
        _append_bytes(out, Span[UInt8](self.comment))
        return out^
