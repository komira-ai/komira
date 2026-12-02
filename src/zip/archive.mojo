# =============================================================================
# zip/archive.mojo -- the directory of a zip archive and its members, read
#   through a FileSystem.
# =============================================================================
#
# The layout is PKWARE's APPNOTE.TXT. `open_zip` reads the file's tail once
# (`FileSystem.read_footer`, `ZIP_TAIL_WINDOW` bytes) and finds in it:
#
#   1. the first bytes: a zip starts with `PK\x03\x04` (a member) or
#      `PK\x05\x06` (an empty archive); an OLE2 compound file, with
#      D0 CF 11 E0 A1 B1 1A E1, is refused as XLSX_COMPOUND_FILE, and anything
#      else as XLSX_NOT_A_ZIP;
#   2. the end of central directory record, searched backwards over the last
#      `ZIP_END_SEARCH_BYTES` (its 22 bytes and the longest comment, 65,535
#      bytes): the record found is the last whose comment length reaches the
#      end of the file exactly, so a signature inside the comment is not
#      taken for it;
#   3. the zip64 locator, when the 20 bytes before the end record are one,
#      and the zip64 end record it points to; each count, size and offset of
#      the end record must be its 0xFFFF / 0xFFFFFFFF marker or equal the
#      zip64 record's, and a marker with no locator is refused;
#   4. the central directory, which must end exactly where the zip64 end
#      record (or else the end record) starts, and hold exactly the number of
#      entries the end record counts. A size or offset of 0xFFFFFFFF in an
#      entry is read from its zip64 extra field (id 0x0001).
#
# A part not in the tail is read with one exact `read_at`: a remote archive
# no larger than the window costs one suffix read; a larger one also costs an
# 8-byte read of its first bytes, and a read for a directory or zip64 end
# record the window does not hold. A split or spanned archive (any disk number
# but 0, or the 0xFFFF marker of one in an end record without zip64) is
# refused.
#
# `ZipArchive.read` reads one member whole, into a buffer of its declared
# uncompressed size: encryption (flag bit 0) and a method other than stored
# (0) and deflate (8) are refused by name; the local header must carry the
# directory's name and method, and, without a data descriptor (flag bit 3),
# its CRC-32 and each size that is not the zip64 marker; the member's data
# must end before the directory starts. A stored member's two sizes must be
# equal. A deflate member must declare no more than 1,032 bytes per
# compressed byte (the most deflate can produce), must inflate to exactly
# its declared size from exactly its compressed bytes, and the result must
# have the declared CRC-32. A member read whole cannot declare 4 GiB or more,
# libz's limit for one call; streaming larger members is a later slice.
# =============================================================================

from fs.file_system import FileSystem
from fs.footer_region import FooterRegion
from zlib import ZLIB_WINDOW_BITS_RAW, zlib_crc32, zlib_inflate_once

from zip.errors import (
    XLSX_COMPOUND_FILE,
    XLSX_NOT_A_ZIP,
    XLSX_ZIP_CORRUPT,
    XLSX_ZIP_ENCRYPTED,
    XLSX_ZIP_METHOD_UNSUPPORTED,
    zip_error,
)
from zip.names import decode_zip_name

comptime ZIP_METHOD_STORED: UInt16 = 0
"""Compression method 0: the data as it is."""
comptime ZIP_METHOD_DEFLATE: UInt16 = 8
"""Compression method 8: raw deflate (RFC 1951)."""
comptime ZIP_FLAG_ENCRYPTED: UInt16 = 0x0001
"""General purpose flag bit 0: the member is encrypted."""
comptime ZIP_FLAG_DATA_DESCRIPTOR: UInt16 = 0x0008
"""General purpose flag bit 3: the local header's CRC-32 and sizes are zero,
and a data descriptor after the data holds them."""
comptime ZIP_END_SEARCH_BYTES: Int = 22 + 65535
"""The end record's 22 bytes and the longest comment it can declare."""
comptime ZIP_TAIL_WINDOW: Int = 128 * 1024
"""The bytes `open_zip` reads from the end of the file in one read: the
end-record search, the zip64 records and, for a small archive, the
directory and members too."""
comptime ZIP_DEFLATE_MAX_RATIO: Int = 1032
"""The most bytes deflate can produce from one compressed byte."""
comptime ZIP_WHOLE_MEMBER_MAX: Int = 0xFFFFFFFF - 1
"""The largest uncompressed size `ZipArchive.read` inflates: one byte under
libz's 4 GiB per call, less the one byte of slack the check uses."""

comptime _SIG_LOCAL: Int = 0x04034B50
comptime _SIG_CENTRAL: Int = 0x02014B50
comptime _SIG_ZIP64_END: Int = 0x06064B50
comptime _SIG_ZIP64_LOCATOR: Int = 0x07064B50
comptime _SIG_END: Int = 0x06054B50
comptime _U16_MARK: Int = 0xFFFF
comptime _U32_MARK: Int = 0xFFFFFFFF
comptime _ZIP64_EXTRA_ID: Int = 0x0001
comptime _LOCAL_FIXED: Int = 30
comptime _CENTRAL_FIXED: Int = 46
comptime _END_FIXED: Int = 22
comptime _LOCATOR_FIXED: Int = 20
comptime _ZIP64_END_FIXED: Int = 56
comptime _BEYOND_ANY_FILE: UInt64 = 1 << 62
comptime _Z_OK: Int = 0
comptime _Z_STREAM_END: Int = 1
comptime _Z_BUF_ERROR: Int = -5


def _u16(b: Span[UInt8, _], at: Int) -> Int:
    return Int(b[at]) | (Int(b[at + 1]) << 8)


def _u32(b: Span[UInt8, _], at: Int) -> Int:
    return _u16(b, at) | (_u16(b, at + 2) << 16)


def _u64(b: Span[UInt8, _], at: Int) -> UInt64:
    return UInt64(_u32(b, at)) | (UInt64(_u32(b, at + 4)) << 32)


def _byte_hex(v: UInt8) -> String:
    """`v` as two upper-case hex digits."""
    var digits = String("0123456789ABCDEF").as_bytes()
    return chr(Int(digits[Int(v >> 4)])) + chr(Int(digits[Int(v & 0xF)]))


def _big(v: UInt64, what: String) raises -> Int:
    """`v` as an Int; a value no file can reach is refused naming `what`."""
    if v >= _BEYOND_ANY_FILE:
        raise zip_error(XLSX_ZIP_CORRUPT, what + " is " + String(v) + ", past any file")
    return Int(v)


struct ZipEntry(Copyable, Movable):
    """One member as the central directory describes it."""

    var name: String
    """The member's name: UTF-8 when flag bit 11 is set, else code page 437,
    as text."""
    var raw_name: List[UInt8]
    """The name's bytes as the directory holds them."""
    var flags: UInt16
    """The general purpose flags."""
    var method: UInt16
    """The compression method (0 stored, 8 deflate)."""
    var crc32: UInt32
    """The CRC-32 of the uncompressed data."""
    var compressed_size: Int
    """The bytes of data in the archive."""
    var uncompressed_size: Int
    """The bytes the data holds once inflated."""
    var local_header_offset: Int
    """Where the member's local header starts in the file."""

    def __init__(
        out self,
        var name: String,
        var raw_name: List[UInt8],
        flags: UInt16,
        method: UInt16,
        crc32: UInt32,
        compressed_size: Int,
        uncompressed_size: Int,
        local_header_offset: Int,
    ):
        self.name = name^
        self.raw_name = raw_name^
        self.flags = flags
        self.method = method
        self.crc32 = crc32
        self.compressed_size = compressed_size
        self.uncompressed_size = uncompressed_size
        self.local_header_offset = local_header_offset

    def is_encrypted(self) -> Bool:
        """Flag bit 0 is set."""
        return self.flags & ZIP_FLAG_ENCRYPTED != 0

    def has_data_descriptor(self) -> Bool:
        """Flag bit 3 is set."""
        return self.flags & ZIP_FLAG_DATA_DESCRIPTOR != 0


def _fetch[
    FS: FileSystem
](
    fs: FS, path: String, tail: FooterRegion, offset: Int, length: Int, what: String
) raises -> List[UInt8]:
    """`length` bytes at `offset`: from `tail` when it holds them, else one
    `read_at`, which must return exactly that many."""
    var out = List[UInt8](capacity=length)
    if length == 0:
        return out^
    if tail.covers(offset, length):
        var base = offset - tail.offset
        for i in range(length):
            out.append(tail.bytes[base + i])
        return out^
    var file = fs.open(path)
    var buf = fs.read_at(file, Int64(offset), Int64(length))
    if buf.len() != length:
        raise zip_error(
            XLSX_ZIP_CORRUPT,
            what + ": a read of " + String(length) + " bytes at offset "
            + String(offset) + " returned " + String(buf.len()),
        )
    var view = buf.view_range_ro(0, length)
    var got = view.into_span()
    for i in range(length):
        out.append(got[i])
    return out^


def _check_magic(head: Span[UInt8, _]) raises:
    """Refuse a file that does not start like a zip, naming an OLE2 compound
    file as such."""
    var ole2: List[UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
    if len(head) >= 8:
        var same = True
        for i in range(8):
            if head[i] != ole2[i]:
                same = False
        if same:
            raise zip_error(
                XLSX_COMPOUND_FILE,
                "the file is an OLE2 compound file (a legacy .xls or a"
                " password-protected workbook), not a zip",
            )
    if len(head) >= 4:
        var sig = _u32(head, 0)
        if sig == _SIG_LOCAL or sig == _SIG_END:
            return
    var shown = String()
    for i in range(min(len(head), 4)):
        if i > 0:
            shown += " "
        shown += _byte_hex(head[i])
    raise zip_error(
        XLSX_NOT_A_ZIP,
        "the file starts with [" + shown + "], neither a zip (50 4B 03 04)"
        " nor an OLE2 compound file",
    )


def _find_end_record(tail: FooterRegion) raises -> Int:
    """The offset in the file of the end of central directory record."""
    var b = Span[UInt8](tail.bytes)
    var lowest = max(tail.file_size - ZIP_END_SEARCH_BYTES, 0) - tail.offset
    var i = len(b) - _END_FIXED
    while i >= max(lowest, 0):
        if _u32(b, i) == _SIG_END and _u16(b, i + 20) == len(b) - i - _END_FIXED:
            return tail.offset + i
        i -= 1
    raise zip_error(
        XLSX_ZIP_CORRUPT,
        "no end of central directory record in the last "
        + String(min(tail.file_size, ZIP_END_SEARCH_BYTES)) + " bytes",
    )


def _agree(end_value: Int, marker: Int, zip64_value: UInt64, what: String) raises:
    """An end-record field is its zip64 marker or equals the zip64 record's
    value."""
    if end_value != marker and UInt64(end_value) != zip64_value:
        raise zip_error(
            XLSX_ZIP_CORRUPT,
            "the end record says " + what + " is " + String(end_value)
            + ", the zip64 end record " + String(zip64_value),
        )


def _single_disk(disk: Int, what: String) raises:
    if disk != 0:
        raise zip_error(
            XLSX_ZIP_CORRUPT,
            "a split or spanned archive: " + what + " on disk " + String(disk),
        )


struct _Directory(Movable):
    """Where the central directory is and how many entries it holds."""

    var offset: Int
    var size: Int
    var count: Int
    var end: Int
    """Where the directory must end: the zip64 end record, else the end
    record."""

    def __init__(out self, offset: Int, size: Int, count: Int, end: Int):
        self.offset = offset
        self.size = size
        self.count = count
        self.end = end


def _locate_directory[
    FS: FileSystem
](fs: FS, path: String, tail: FooterRegion, end_at: Int) raises -> _Directory:
    var b = Span[UInt8](tail.bytes)
    var e = end_at - tail.offset
    var disk = _u16(b, e + 4)
    var dir_disk = _u16(b, e + 6)
    var on_disk = _u16(b, e + 8)
    var count = _u16(b, e + 10)
    var size = _u32(b, e + 12)
    var offset = _u32(b, e + 16)
    var locator_at = end_at - _LOCATOR_FIXED
    if locator_at < 0 or _u32(b, e - _LOCATOR_FIXED) != _SIG_ZIP64_LOCATOR:
        if count == _U16_MARK or size == _U32_MARK or offset == _U32_MARK:
            raise zip_error(
                XLSX_ZIP_CORRUPT,
                "the end record holds a zip64 marker (0xFFFF or 0xFFFFFFFF)"
                " and no zip64 locator precedes it",
            )
        _single_disk(disk, "the end record")
        _single_disk(dir_disk, "the directory starts")
        if on_disk != count:
            raise zip_error(
                XLSX_ZIP_CORRUPT,
                "a split or spanned archive: " + String(on_disk) + " of "
                + String(count) + " entries are on this disk",
            )
        return _Directory(offset, size, count, end_at)
    if disk != _U16_MARK:
        _single_disk(disk, "the end record")
    if dir_disk != _U16_MARK:
        _single_disk(dir_disk, "the directory starts")
    var l = e - _LOCATOR_FIXED
    _single_disk(_u32(b, l + 4), "the zip64 end record")
    var record_at = _big(_u64(b, l + 8), "the zip64 end record's offset")
    var disks = _u32(b, l + 16)
    if disks > 1:
        raise zip_error(
            XLSX_ZIP_CORRUPT,
            "a split or spanned archive of " + String(disks) + " disks",
        )
    if record_at + _ZIP64_END_FIXED > locator_at:
        raise zip_error(
            XLSX_ZIP_CORRUPT,
            "the zip64 locator puts the zip64 end record at " + String(record_at)
            + ", which leaves no room for it before the locator at "
            + String(locator_at),
        )
    var r = _fetch(
        fs, path, tail, record_at, _ZIP64_END_FIXED, "the zip64 end record"
    )
    var z = Span[UInt8](r)
    if _u32(z, 0) != _SIG_ZIP64_END:
        raise zip_error(
            XLSX_ZIP_CORRUPT,
            "no zip64 end record at " + String(record_at) + " (signature "
            + hex(_u32(z, 0)) + ")",
        )
    var record_size = _big(_u64(z, 4), "the zip64 end record's size")
    if record_at + 12 + record_size != locator_at:
        raise zip_error(
            XLSX_ZIP_CORRUPT,
            "the zip64 end record at " + String(record_at) + " declares "
            + String(record_size) + " bytes and does not end at its locator at "
            + String(locator_at),
        )
    var z_disk = _u32(z, 16)
    var z_dir_disk = _u32(z, 20)
    var z_on_disk = _u64(z, 24)
    var z_count = _u64(z, 32)
    var z_size = _u64(z, 40)
    var z_offset = _u64(z, 48)
    _single_disk(z_disk, "the zip64 end record")
    _single_disk(z_dir_disk, "the directory starts")
    if z_on_disk != z_count:
        raise zip_error(
            XLSX_ZIP_CORRUPT,
            "a split or spanned archive: " + String(z_on_disk) + " of "
            + String(z_count) + " entries are on this disk",
        )
    _agree(count, _U16_MARK, z_count, "the entry count")
    _agree(on_disk, _U16_MARK, z_on_disk, "the entry count on this disk")
    _agree(size, _U32_MARK, z_size, "the directory's size")
    _agree(offset, _U32_MARK, z_offset, "the directory's offset")
    return _Directory(
        _big(z_offset, "the directory's offset"),
        _big(z_size, "the directory's size"),
        _big(z_count, "the entry count"),
        record_at,
    )


def _zip64_values(
    d: Span[UInt8, _],
    extra_at: Int,
    extra_len: Int,
    need: Int,
    k: Int,
) raises -> List[UInt64]:
    """The first `need` 8-byte values of entry `k`'s zip64 extra field."""
    var at = extra_at
    var end = extra_at + extra_len
    while at + 4 <= end:
        var id = _u16(d, at)
        var size = _u16(d, at + 2)
        if at + 4 + size > end:
            raise zip_error(
                XLSX_ZIP_CORRUPT,
                "directory entry " + String(k) + ": an extra field of "
                + String(size) + " bytes runs past the entry's extra area",
            )
        if id == _ZIP64_EXTRA_ID:
            if size < 8 * need:
                raise zip_error(
                    XLSX_ZIP_CORRUPT,
                    "directory entry " + String(k) + ": its zip64 extra field"
                    " holds " + String(size) + " bytes, short of the "
                    + String(8 * need) + " its markers need",
                )
            var out = List[UInt64]()
            for j in range(need):
                out.append(_u64(d, at + 4 + 8 * j))
            return out^
        at += 4 + size
    raise zip_error(
        XLSX_ZIP_CORRUPT,
        "directory entry " + String(k) + ": a size or offset is 0xFFFFFFFF"
        " and no zip64 extra field gives it",
    )


def _parse_directory(d: Span[UInt8, _], count: Int) raises -> List[ZipEntry]:
    var entries = List[ZipEntry]()
    var at = 0
    for k in range(count):
        if at + _CENTRAL_FIXED > len(d):
            raise zip_error(
                XLSX_ZIP_CORRUPT,
                "truncated directory: entry " + String(k) + " of "
                + String(count) + " starts at byte " + String(at)
                + " of a " + String(len(d)) + "-byte directory",
            )
        if _u32(d, at) != _SIG_CENTRAL:
            raise zip_error(
                XLSX_ZIP_CORRUPT,
                "directory entry " + String(k) + " has signature "
                + hex(_u32(d, at)) + ", not 0x2014b50",
            )
        var flags = UInt16(_u16(d, at + 8))
        var method = UInt16(_u16(d, at + 10))
        var crc = UInt32(_u32(d, at + 16))
        var compressed = _u32(d, at + 20)
        var uncompressed = _u32(d, at + 24)
        var name_len = _u16(d, at + 28)
        var extra_len = _u16(d, at + 30)
        var comment_len = _u16(d, at + 32)
        var disk = _u16(d, at + 34)
        var local_at = _u32(d, at + 42)
        var name_at = at + _CENTRAL_FIXED
        var next = name_at + name_len + extra_len + comment_len
        if next > len(d):
            raise zip_error(
                XLSX_ZIP_CORRUPT,
                "truncated directory: entry " + String(k) + "'s name, extra"
                " field and comment end at byte " + String(next) + " of a "
                + String(len(d)) + "-byte directory",
            )
        _single_disk(disk, "directory entry " + String(k) + " starts")
        var need = 0
        if uncompressed == _U32_MARK:
            need += 1
        if compressed == _U32_MARK:
            need += 1
        if local_at == _U32_MARK:
            need += 1
        if need > 0:
            var values = _zip64_values(d, name_at + name_len, extra_len, need, k)
            var j = 0
            if uncompressed == _U32_MARK:
                uncompressed = _big(values[j], "an uncompressed size")
                j += 1
            if compressed == _U32_MARK:
                compressed = _big(values[j], "a compressed size")
                j += 1
            if local_at == _U32_MARK:
                local_at = _big(values[j], "a local header offset")
        var raw = List[UInt8](capacity=name_len)
        for i in range(name_len):
            raw.append(d[name_at + i])
        var name = decode_zip_name(Span[UInt8](raw), flags)
        entries.append(
            ZipEntry(
                name^, raw^, flags, method, crc, compressed, uncompressed, local_at
            )
        )
        at = next
    if at != len(d):
        raise zip_error(
            XLSX_ZIP_CORRUPT,
            "the directory holds " + String(len(d) - at) + " bytes after its "
            + String(count) + " entries",
        )
    return entries^


struct ZipArchive[FS: FileSystem](Movable, Sized):
    """A zip archive opened by `open_zip`: its directory, and its members
    read whole by `read`."""

    var _fs: Self.FS
    var _path: String
    var _tail: FooterRegion
    var _entries: List[ZipEntry]
    var _directory_offset: Int

    def __init__(
        out self,
        var fs: Self.FS,
        path: String,
        var tail: FooterRegion,
        var entries: List[ZipEntry],
        directory_offset: Int,
    ):
        self._fs = fs^
        self._path = path
        self._tail = tail^
        self._entries = entries^
        self._directory_offset = directory_offset

    def __len__(self) -> Int:
        """The number of members in the directory."""
        return len(self._entries)

    def entry(self, index: Int) raises -> ZipEntry:
        """The directory's entry `index` (0 is the first)."""
        self._check_index(index)
        return self._entries[index].copy()

    def find(self, name: String) -> Optional[Int]:
        """The index of the first member named `name`, or None."""
        for i in range(len(self._entries)):
            if self._entries[i].name == name:
                return i
        return None

    def _check_index(self, index: Int) raises:
        if index < 0 or index >= len(self._entries):
            raise Error(
                "ZipArchive: no member " + String(index) + " in an archive of "
                + String(len(self._entries))
            )

    def read(self, index: Int) raises -> List[UInt8]:
        """Member `index`'s uncompressed bytes, checked against its declared
        size and CRC-32."""
        self._check_index(index)
        ref e = self._entries[index]
        var who = "member " + e.name
        if e.is_encrypted():
            raise zip_error(XLSX_ZIP_ENCRYPTED, who + " is encrypted (flag bit 0)")
        if e.method != ZIP_METHOD_STORED and e.method != ZIP_METHOD_DEFLATE:
            raise zip_error(
                XLSX_ZIP_METHOD_UNSUPPORTED,
                who + " is compressed with method " + String(Int(e.method))
                + "; only stored (0) and deflate (8) are read",
            )
        var data_at = self._check_local_header(e, who)
        if data_at + e.compressed_size > self._directory_offset:
            raise zip_error(
                XLSX_ZIP_CORRUPT,
                who + ": its " + String(e.compressed_size) + " bytes of data at "
                + String(data_at) + " run past the directory's start at "
                + String(self._directory_offset),
            )
        var packed = _fetch(
            self._fs, self._path, self._tail, data_at, e.compressed_size, who
        )
        var data: List[UInt8]
        if e.method == ZIP_METHOD_STORED:
            if e.compressed_size != e.uncompressed_size:
                raise zip_error(
                    XLSX_ZIP_CORRUPT,
                    who + " is stored in " + String(e.compressed_size)
                    + " bytes and declares " + String(e.uncompressed_size),
                )
            data = packed^
        else:
            data = _inflate(packed, e, who)
        var crc = zlib_crc32(Span[UInt8](data))
        if crc != e.crc32:
            raise zip_error(
                XLSX_ZIP_CORRUPT,
                who + ": its data has CRC-32 " + hex(Int(crc))
                + ", the directory declares " + hex(Int(e.crc32)),
            )
        return data^

    def _check_local_header(self, e: ZipEntry, who: String) raises -> Int:
        """Where the member's data starts, once its local header agrees with
        the directory."""
        var length = _LOCAL_FIXED + len(e.raw_name)
        if e.local_header_offset + length > self._directory_offset:
            raise zip_error(
                XLSX_ZIP_CORRUPT,
                who + ": its local header at " + String(e.local_header_offset)
                + " runs past the directory's start at "
                + String(self._directory_offset),
            )
        var h = _fetch(
            self._fs, self._path, self._tail, e.local_header_offset, length, who
        )
        var b = Span[UInt8](h)
        if _u32(b, 0) != _SIG_LOCAL:
            raise zip_error(
                XLSX_ZIP_CORRUPT,
                who + ": no local header at " + String(e.local_header_offset)
                + " (signature " + hex(_u32(b, 0)) + ")",
            )
        var flags = _u16(b, 6)
        var method = _u16(b, 8)
        if method != Int(e.method):
            raise zip_error(
                XLSX_ZIP_CORRUPT,
                who + ": the local header says method " + String(method)
                + ", the directory " + String(Int(e.method)),
            )
        var name_len = _u16(b, 26)
        var same_name = name_len == len(e.raw_name)
        if same_name:
            for i in range(name_len):
                if b[_LOCAL_FIXED + i] != e.raw_name[i]:
                    same_name = False
        if not same_name:
            raise zip_error(
                XLSX_ZIP_CORRUPT,
                who + ": the local header's name differs from the directory's",
            )
        if flags & Int(ZIP_FLAG_DATA_DESCRIPTOR) == 0:
            var crc = _u32(b, 14)
            if crc != Int(e.crc32):
                raise zip_error(
                    XLSX_ZIP_CORRUPT,
                    who + ": the local header's CRC-32 " + hex(crc)
                    + " differs from the directory's " + hex(Int(e.crc32)),
                )
            var compressed = _u32(b, 18)
            var uncompressed = _u32(b, 22)
            if (compressed != _U32_MARK and compressed != e.compressed_size) or (
                uncompressed != _U32_MARK and uncompressed != e.uncompressed_size
            ):
                raise zip_error(
                    XLSX_ZIP_CORRUPT,
                    who + ": the local header's sizes (" + String(compressed)
                    + ", " + String(uncompressed) + ") differ from the"
                    " directory's (" + String(e.compressed_size) + ", "
                    + String(e.uncompressed_size) + ")",
                )
        return e.local_header_offset + length + _u16(b, 28)


def _inflate(packed: List[UInt8], e: ZipEntry, who: String) raises -> List[UInt8]:
    """The raw deflate stream `packed`, inflated to exactly the member's
    declared size."""
    var want = e.uncompressed_size
    if want > ZIP_WHOLE_MEMBER_MAX:
        raise zip_error(
            XLSX_ZIP_CORRUPT,
            who + " declares " + String(want) + " bytes, more than one whole"
            " read inflates (" + String(ZIP_WHOLE_MEMBER_MAX) + ")",
        )
    if want > ZIP_DEFLATE_MAX_RATIO * e.compressed_size:
        raise zip_error(
            XLSX_ZIP_CORRUPT,
            who + " declares " + String(want) + " bytes from "
            + String(e.compressed_size) + " compressed bytes, more than"
            " deflate can produce (1032 to 1)",
        )
    # One byte more than declared, so a stream that goes on past the
    # declared size is seen doing so.
    var out = List[UInt8](length=want + 1, fill=UInt8(0))
    var r = zlib_inflate_once(Span(out), Span(packed), ZLIB_WINDOW_BITS_RAW)
    var rc = Int(r.rc)
    if rc == _Z_STREAM_END:
        if r.written > want:
            raise _past_size(who, want)
        if r.written < want:
            raise zip_error(
                XLSX_ZIP_CORRUPT,
                who + " inflates to " + String(r.written)
                + " bytes, short of its declared " + String(want),
            )
        if r.unread > 0:
            raise zip_error(
                XLSX_ZIP_CORRUPT,
                who + ": its deflate stream ends " + String(r.unread)
                + " bytes before its compressed size of "
                + String(e.compressed_size),
            )
    elif rc == _Z_OK or rc == _Z_BUF_ERROR:
        if r.unwritten == 0:
            raise _past_size(who, want)
        raise zip_error(
            XLSX_ZIP_CORRUPT,
            who + ": its " + String(e.compressed_size)
            + " compressed bytes end before its deflate stream does",
        )
    else:
        raise zip_error(
            XLSX_ZIP_CORRUPT,
            who + ": its deflate stream is corrupt (zlib inflate rc="
            + String(rc) + ")",
        )
    out.resize(want, UInt8(0))
    return out^


def _past_size(who: String, want: Int) -> Error:
    return zip_error(
        XLSX_ZIP_CORRUPT,
        who + " inflates past its declared size of " + String(want) + " bytes",
    )


def open_zip[FS: FileSystem](var fs: FS, path: String) raises -> ZipArchive[FS]:
    """Open the zip archive `path` of `fs` and read its directory. Raises
    XLSX_NOT_A_ZIP, XLSX_COMPOUND_FILE or XLSX_ZIP_CORRUPT (module header)."""
    var tail = fs.read_footer(path, ZIP_TAIL_WINDOW)
    var head = _fetch(fs, path, tail, 0, min(8, tail.file_size), "the first bytes")
    _check_magic(Span[UInt8](head))
    var end_at = _find_end_record(tail)
    var directory = _locate_directory(fs, path, tail, end_at)
    if directory.offset + directory.size != directory.end:
        raise zip_error(
            XLSX_ZIP_CORRUPT,
            "the directory at " + String(directory.offset) + " of "
            + String(directory.size) + " bytes does not end where the end"
            " records start, at " + String(directory.end),
        )
    var bytes = _fetch(
        fs, path, tail, directory.offset, directory.size, "the directory"
    )
    var entries = _parse_directory(Span[UInt8](bytes), directory.count)
    return ZipArchive[FS](fs^, path, tail^, entries^, directory.offset)
