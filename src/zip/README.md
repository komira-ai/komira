# zip

Reads a zip archive through a `fs.FileSystem`: a local file or an object in a
store, with the same code. It is the container reader of the Excel reading
design (`docs/design/excel_read.md` in the komira repository, slice 1). It
reads only: it writes no archive.

- `open_zip(fs, path)` reads the end of the file once
  (`FileSystem.read_footer`, `ZIP_TAIL_WINDOW` bytes, 128 KiB) and finds the
  end of central directory record in its last `ZIP_END_SEARCH_BYTES` (the
  record and the longest comment, 65,557 bytes), the zip64 end record and its
  locator when there is one, and the central directory. A part the tail does
  not hold (the first 8 bytes of a file larger than the window, a large
  directory, a member far from the end) is read with one exact `read_at`. It
  returns a `ZipArchive`.
- `ZipArchive` holds the directory: `len(archive)`, `entry(i)` (a
  `ZipEntry`: name, flags, method, CRC-32, sizes, local header offset),
  `find(name)` (the first member of that name, or None), and `read(i)`, which
  reads one member whole into a buffer of its declared size.
- `decode_zip_name(raw, flags)` turns a name's bytes into text: UTF-8 when
  flag bit 11 is set, IBM code page 437 otherwise, as APPNOTE.TXT says.

What `read` checks before it returns a member's bytes:

- the member is not encrypted, and is stored (method 0) or deflate
  (method 8);
- its local header has the directory's name and method and, without a data
  descriptor (flag bit 3), its CRC-32 and each size that is not the zip64
  marker; the member's data ends before the directory starts;
- a stored member's two sizes are equal; a deflate member declares at most
  1,032 bytes per compressed byte (`ZIP_DEFLATE_MAX_RATIO`, the most deflate
  can produce) and less than 4 GiB (`ZIP_WHOLE_MEMBER_MAX`, libz's limit for
  one call; streaming is a later slice), inflates to exactly its declared size, and its stream ends
  exactly at its compressed size. The buffer is one byte longer than declared
  while it inflates, so a stream that goes on is seen doing so, and a member
  never costs more memory than it declares;
- the bytes have the declared CRC-32.

A data descriptor's sizes are not read: the central directory's are used. A
split or spanned archive (any disk number but 0) is refused, and so is an
archive whose directory does not end exactly where the end records start (an
archive with bytes put in front of it, such as a self-extractor).

## Refusals

Every refusal is an `Error` whose text starts with one of these names, then
`: ` and what was found (the member, the record, the numbers that disagree).
The names are those of the Excel reading design, whose workbooks are the
archives this reader is for.

| Name | When |
|---|---|
| `XLSX_NOT_A_ZIP` | the file starts with neither `PK\x03\x04` (a member), `PK\x05\x06` (an empty archive) nor the OLE2 magic |
| `XLSX_COMPOUND_FILE` | an OLE2 compound file: a legacy `.xls` or a password-protected workbook |
| `XLSX_ZIP_CORRUPT` | no end record; a directory, zip64 record, extra field or local header that disagrees with another or is cut short; a split archive; a member that ends short, inflates past its declared size, or fails its CRC-32 |
| `XLSX_ZIP_ENCRYPTED` | a member with the encryption flag (bit 0) |
| `XLSX_ZIP_METHOD_UNSUPPORTED` | a member compressed with a method other than stored (0) or deflate (8) |

## Example

A one-member archive written byte by byte, then read back from a local file:

```mojo module
from std.tempfile import mkdtemp
from std.testing import assert_equal, assert_true

from async_rt.ops.waker_sink import NoopSink
from fs.file_system import WriteMode
from fs.local_fs import LocalFs
from zip import XLSX_NOT_A_ZIP, ZIP_METHOD_STORED, decode_zip_name, open_zip
from zlib import zlib_crc32


def le(mut out: List[UInt8], v: Int, n: Int):
    for k in range(n):
        out.append(UInt8((v >> (8 * k)) & 0xFF))


def put(mut out: List[UInt8], text: String):
    var b = text.as_bytes()
    for i in range(len(b)):
        out.append(b[i])


def one_stored_member(name: String, text: String) raises -> List[UInt8]:
    """A zip of one stored member: local header, data, directory entry, end
    record (APPNOTE.TXT, sections 4.3.7, 4.3.12 and 4.3.16)."""
    var size = len(text.as_bytes())
    var crc = Int(zlib_crc32(text.as_bytes()))
    var n = len(name.as_bytes())
    var out = List[UInt8]()
    le(out, 0x04034B50, 4)
    le(out, 20, 2)  # version needed
    le(out, 0, 2)  # flags
    le(out, 0, 2)  # stored
    le(out, 0, 4)  # time and date
    le(out, crc, 4)
    le(out, size, 4)
    le(out, size, 4)
    le(out, n, 2)
    le(out, 0, 2)  # no extra field
    put(out, name)
    put(out, text)
    var directory_at = len(out)
    le(out, 0x02014B50, 4)
    le(out, 20, 2)  # made by
    le(out, 20, 2)  # needed
    le(out, 0, 2)
    le(out, 0, 2)
    le(out, 0, 4)
    le(out, crc, 4)
    le(out, size, 4)
    le(out, size, 4)
    le(out, n, 2)
    le(out, 0, 2)  # extra field
    le(out, 0, 2)  # comment
    le(out, 0, 2)  # disk
    le(out, 0, 2)  # internal attributes
    le(out, 0, 4)  # external attributes
    le(out, 0, 4)  # the local header's offset
    put(out, name)
    var directory_size = len(out) - directory_at
    le(out, 0x06054B50, 4)
    le(out, 0, 4)  # disks
    le(out, 1, 2)
    le(out, 1, 2)
    le(out, directory_size, 4)
    le(out, directory_at, 4)
    le(out, 0, 2)  # no comment
    return out^


def write(fs: LocalFs[NoopSink], path: String, data: List[UInt8]) raises:
    var file = fs.open_write(path, WriteMode.create_truncate())
    _ = fs.write_at(file, Span[UInt8](data))
    fs.close_write(file^)


def main() raises:
    var fs = LocalFs[NoopSink].new()
    var root = mkdtemp(prefix="komira_zip_readme_")
    var path = root + "/book.zip"
    write(fs, path, one_stored_member("xl/workbook.xml", "<workbook/>"))

    var archive = open_zip(fs.clone(), path)
    assert_equal(len(archive), 1)
    var at = archive.find("xl/workbook.xml").value()
    var entry = archive.entry(at)
    assert_equal(Int(entry.method), Int(ZIP_METHOD_STORED))
    assert_equal(entry.uncompressed_size, 11)
    var bytes = archive.read(at)
    assert_equal(String(from_utf8=Span[UInt8](bytes)), "<workbook/>")
    assert_true(not archive.find("xl/styles.xml"))

    # A file that is not a zip is refused by name.
    var text = root + "/book.csv"
    var csv = List[UInt8]()
    put(csv, "a,b\n1,2\n")
    write(fs, text, csv)
    var message = String()
    try:
        _ = open_zip(fs.clone(), text)
    except e:
        message = String(e)
    assert_true(message.startswith(String(XLSX_NOT_A_ZIP) + ": "))

    # A name without flag bit 11 is code page 437: byte 0x81 is u-umlaut.
    var raw: List[UInt8] = [0x6D, 0x81, 0x6E]
    assert_equal(decode_zip_name(Span[UInt8](raw), 0), "mün")

    fs.delete(path)
    fs.delete(text)
    fs.delete(root)
```

## Tests

The welded tests read archives written by the test-only library
`zip_testing` and served by its in-memory
`FileSystem`, plus one archive encoded by hand from APPNOTE.TXT, so a
misreading the writer and the reader shared would not pass:
`test_zip_directory`, `test_zip_members` and `test_zip_refusals` (the BUCK
file says what each holds).
