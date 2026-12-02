# =============================================================================
# zip/archive.mojo -- the zip reader's API; nothing is read yet.
# =============================================================================

from fs.file_system import FileSystem
from fs.footer_region import FooterRegion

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
"""The largest uncompressed size `ZipArchive.read` inflates."""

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


struct ZipArchive[FS: FileSystem](Movable, Sized):
    """A zip archive opened by `open_zip`."""

    var _fs: Self.FS
    var _entries: List[ZipEntry]

    def __init__(out self, var fs: Self.FS, var entries: List[ZipEntry]):
        self._fs = fs^
        self._entries = entries^

    def __len__(self) -> Int:
        """The number of members in the directory."""
        return len(self._entries)

    def entry(self, index: Int) raises -> ZipEntry:
        """The directory's entry `index`."""
        raise Error("zip: not read yet")

    def find(self, name: String) -> Optional[Int]:
        """The index of the first member named `name`, or None."""
        return None

    def read(self, index: Int) raises -> List[UInt8]:
        """Member `index`'s uncompressed bytes."""
        raise Error("zip: not read yet")


def open_zip[FS: FileSystem](var fs: FS, path: String) raises -> ZipArchive[FS]:
    """Open the zip archive `path` of `fs`."""
    raise Error("zip: not read yet")
