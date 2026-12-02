"""`zip_testing`: a zip archive writer and an in-memory `fs.FileSystem`, for
tests only.

  zip_writer.mojo  `TestZipArchive` and `TestZipMember`: an archive written
                   into a buffer, its members stored or deflated, with data
                   descriptors, zip64 records and extra fields, and headers
                   that lie on purpose (a wrong CRC-32, size, name or method).
  memory_fs.mojo   `MemoryFileSystem`: whole files held by path, read as an
                   object store is read.

No release package: a library names it in its `test_deps`.
"""

from .memory_fs import MemoryFile, MemoryFileSystem
from .zip_writer import (
    ZIP_METHOD_DEFLATE,
    ZIP_METHOD_STORED,
    TestZipArchive,
    TestZipMember,
    put_u16,
    put_u32,
    put_u64,
)
