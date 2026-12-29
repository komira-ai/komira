"""`zip`: read a zip archive through a `fs.FileSystem`.

  archive.mojo  `open_zip` reads the end record (and the zip64 end record and
                locator), the central directory and its entries
                (`ZipEntry`); `ZipArchive.read` reads one stored or deflate
                member whole, checked against its local header, its declared
                size and its CRC-32.
  names.mojo    `decode_zip_name`: a name as text, UTF-8 when flag bit 11 is
                set and code page 437 otherwise.
  errors.mojo   the names every refusal starts with (`XLSX_NOT_A_ZIP`,
                `XLSX_COMPOUND_FILE`, `XLSX_ZIP_CORRUPT`, `XLSX_ZIP_ENCRYPTED`,
                `XLSX_ZIP_METHOD_UNSUPPORTED`).

It reads only: it writes no archive.
"""

from .archive import (
    ZIP_DEFLATE_MAX_RATIO,
    ZIP_END_SEARCH_BYTES,
    ZIP_FLAG_DATA_DESCRIPTOR,
    ZIP_FLAG_ENCRYPTED,
    ZIP_METHOD_DEFLATE,
    ZIP_METHOD_STORED,
    ZIP_TAIL_WINDOW,
    ZIP_WHOLE_MEMBER_MAX,
    ZipArchive,
    ZipEntry,
    open_zip,
)
from .errors import (
    XLSX_COMPOUND_FILE,
    XLSX_NOT_A_ZIP,
    XLSX_ZIP_CORRUPT,
    XLSX_ZIP_ENCRYPTED,
    XLSX_ZIP_METHOD_UNSUPPORTED,
)
from .names import ZIP_FLAG_UTF8, decode_zip_name
