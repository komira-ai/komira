# zip_testing

Test-only: a zip archive writer and an in-memory `fs.FileSystem`, for the
tests of the `zip` reader and of the libraries built on it. It has no
release package, and only the libraries its BUCK file names can depend on
it, from their `test_deps`.

- `TestZipArchive` holds members, a comment and a `zip64` switch; `bytes()`
  writes the whole archive as APPNOTE.TXT lays it out. With `zip64` set,
  every size and offset is the 0xFFFFFFFF marker with the true value in a
  zip64 extra field, and the zip64 end record and locator are written,
  whatever the sizes.
- `TestZipMember.stored(name, data)` and `TestZipMember.deflated(name,
  data)` (raw deflate through `zlib`); `TestZipMember(name, data, method)`
  with any other method keeps the data as given. The options:
  `with_data_descriptor()` (flag bit 3, zeros in the local header and a
  descriptor after the data), `with_flags(bits)`, `with_extra_field(id,
  body)`, and the lies a reader must catch: `with_declared_crc32`,
  `with_declared_size` (both headers), `with_local_name`,
  `with_local_method` and `with_local_crc32` (the local header only).
- `put_u16`, `put_u32`, `put_u64` append a little-endian number.
- `MemoryFileSystem` holds whole files by path (`put`) and answers the read
  side of `FileSystem` as an object store does: `IS_MMAP_BACKED` is False
  and every read is an owning copy. A range past the end, or a negative one,
  raises naming the path, the range and the size. `short_reads(n)` makes
  each later read return `n` bytes fewer than asked, as a store that
  misbehaves would. It holds no directories, and every write raises.

Any other broken archive a test needs (a cut directory, a bad end record) is
made by changing bytes of what `bytes()` returns.

## Example

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from zip_testing import MemoryFileSystem, TestZipArchive, TestZipMember, put_u32

var archive = TestZipArchive()
var data = List[UInt8]()
put_u32(data, 0x6C6C6568)  # "hell"
archive.add(TestZipMember.stored("a.txt", data.copy()))
archive.add(TestZipMember.deflated("b.txt", data.copy()).with_data_descriptor())
var bytes = archive.bytes()
assert_equal(Int(bytes[0]), 0x50)  # "PK\x03\x04", a local file header
assert_equal(Int(bytes[3]), 0x04)

var fs = MemoryFileSystem()
fs.put("book.zip", bytes^)
assert_equal(fs.file_size("book.zip"), fs.read_footer("book.zip", 1 << 20).file_size)
var file = fs.open("book.zip")
assert_equal(Int(fs.read_at(file, Int64(30), Int64(1)).read_u8_at(0)), 0x61)  # "a"
```
