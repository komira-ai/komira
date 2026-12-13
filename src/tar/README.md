# tar

A tar reader and writer over bytes in memory: POSIX ustar and GNU headers,
GNU long-name records, a reproducible packer, and a reader that reports
each entry without acting on it.

- `write_entry(out, header, data, format)` appends one entry to the bytes
  of an archive. `TarHeader(path, kind, mode, link, uid, gid, mtime)` is
  what goes in its header; the size is the length of `data`. The format is
  `TarFormat.GNU` (the default) or `TarFormat.USTAR`. `write_end(out)`
  appends the two zero blocks that end an archive.
- `pack_reproducible(entries)` packs a list of `TreeEntry`
  (`TreeEntry.directory(path)`, `TreeEntry.file(path, data, executable)`,
  `TreeEntry.symlink(path, target)`) into a whole archive whose bytes
  depend only on the paths, kinds, data, execute bits and targets.
- `TarReader(archive)` gives the entries one at a time: `next()` returns a
  `TarEntry` (its `kind`, `path`, `link`, `mode`, `size` and
  `data_offset`) until the end of the archive, and `data(entry)` is the
  entry's data.
- `TarError` is what every failing call raises: `kind` (a `TarErrorKind`),
  `offset` (the byte offset of the header the reader refused; none for the
  writer) and `message`.

The two formats:

- GNU: the magic `ustar` with two spaces and a NUL. A path or a link target
  over 100 bytes is written first as a GNU record (`L` for the path, then
  `K` for the target): a header named `././@LongLink` whose data is the
  text and one NUL, followed by the entry's header holding the text's first
  100 bytes.
- USTAR: the magic `ustar`, a NUL and `00`. A path over 100 bytes is split
  at its last `/` that leaves at most 155 bytes before it, into the
  `prefix` field and the name. A path no split fits, and a link target over
  100 bytes, are refused (`NAME_TOO_LONG`).

Owner and time are written in octal while they fit their field and as a
base-256 number from there, as the Rust `tar` crate writes them. The writer
refuses only what a header cannot hold (an empty path, a NUL byte in a path
or a target, a mode outside 0 to 0o7777, a negative owner or time, an owner
of 2^62 or more, whose base-256 field a reader would take as negative), and
it refuses before it writes a byte.

The reproducible packer sorts the entries by path, bytewise, whatever order
they are given in; every header has owner 0:0, no user or group name and
time 0; the mode is fixed by the kind (directories 0755, files 0644 or 0755
by their execute bit, symlinks 0777); the headers are GNU's. For the same
tree its bytes are those of jobscheduler's Rust bundle packer
(`crates/js-bundle/src/pack.rs`): `tests/golden/rust_packer_fixture.tar` is
that packer's fixture tree, and its SHA-256 is the packer's pinned diff id.
The caller lists every entry, parents included; a path given twice is
refused (`DUPLICATE_PATH`).

The reader:

- applies a GNU long-name (`L`) or long-link (`K`) record to the entry
  after it, without the record's final NUL, and joins a POSIX ustar
  header's `prefix` to its name. It gives every other header as an entry,
  PAX records (`x`, `g`) included, which it does not apply.
- applies no rule to what an entry is. A `..` or absolute path, a symlink
  or hard link whose target leaves the tree, set-id bits, a device, a
  directory with data: each is given as it is, for the caller to refuse.
  `path` and `link` are the bytes of the archive; `path_text()` and
  `link_text()` show them as text.
- refuses an archive whose format is broken: a header or data cut short
  (`TRUNCATED`), a checksum that does not match (`BAD_CHECKSUM`), a mode or
  size that is no number (`BAD_NUMBER`), a long-name record over the
  reader's limit (`RECORD_TOO_LARGE`, 8192 bytes by default), two records
  of one kind for one entry (`DUPLICATE_RECORD`), a record with no entry
  after it (`ORPHAN_RECORD`).
- skips each entry's data by its size, whatever its kind, and ends at the
  first zero block or at the end of the bytes.

The package reads and writes bytes only: no file system, clock or
environment.

## Examples

Packing a tree reproducibly and reading it back:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from tar import TarKind, TarReader, TreeEntry, pack_reproducible

var hello: List[UInt8] = [104, 105, 10]  # "hi\n"
var entries = List[TreeEntry]()
entries.append(TreeEntry.symlink("bin/hi", "../share/hi.txt"))
entries.append(TreeEntry.file("share/hi.txt", hello^, False))
entries.append(TreeEntry.directory("share"))
entries.append(TreeEntry.directory("bin"))
var archive = pack_reproducible(entries^)
assert_equal(len(archive), 5 * 512 + 1024)

var reader = TarReader(archive^)
var paths = List[String]()
while True:
    var next = reader.next()
    if not next:
        break
    var entry = next.value().copy()
    paths.append(entry.path_text())
    if entry.kind == TarKind.REGULAR:
        assert_equal(entry.mode, 0o644)
        assert_equal(len(reader.data(entry)), 3)
assert_equal(paths[0], "bin")
assert_equal(paths[1], "bin/hi")
assert_equal(paths[3], "share/hi.txt")
```

The reader reports a `..` path and a link target that leaves the tree; the
caller decides:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from tar import TarHeader, TarKind, TarReader, write_end, write_entry

var out = List[UInt8]()
var none = List[UInt8]()
write_entry(out, TarHeader("../escape", TarKind.REGULAR, 0o644), Span(none))
write_entry(
    out, TarHeader("link", TarKind.SYMLINK, 0o777, link="/etc"), Span(none)
)
write_end(out)

var reader = TarReader(out^)
var first = reader.next().value().copy()
assert_equal(first.path_text(), "../escape")
var second = reader.next().value().copy()
assert_equal(second.kind, TarKind.SYMLINK)
assert_equal(second.link_text(), "/etc")
assert_true(not reader.next())
```

A broken archive is refused with the offset of its header:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from tar import TarErrorKind, TarHeader, TarKind, TarReader, write_entry

var out = List[UInt8]()
var data: List[UInt8] = [1, 2, 3]
write_entry(out, TarHeader("f", TarKind.REGULAR, 0o644), Span(data))
out[0] = 103  # the name is now "g": the checksum no longer matches
var reader = TarReader(out^)
var kind = TarErrorKind.TRUNCATED
var text = String()
try:
    _ = reader.next()
except e:
    kind = e.kind
    text = String(e)
assert_equal(kind, TarErrorKind.BAD_CHECKSUM)
assert_equal(text, "tar: the header's checksum does not match its bytes, at byte 0")
```

A POSIX ustar archive with an owner and a time, read with a lower limit on
long-name records:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from tar import (
    MAX_RECORD_BYTES,
    TarFormat,
    TarHeader,
    TarKind,
    TarReader,
    write_end,
    write_entry,
)

var out = List[UInt8]()
var data: List[UInt8] = [120]  # "x"
var path = String("d") * 120 + "/file.txt"
var header = TarHeader(
    path, TarKind.REGULAR, 0o600, uid=1000, gid=1000, mtime=1800000000
)
write_entry(out, header, Span(data), TarFormat.USTAR)
write_end(out)
assert_equal(len(out), 4 * 512)  # no long-name record: the prefix field holds it

assert_equal(MAX_RECORD_BYTES, 8192)
var reader = TarReader(out^, max_record_bytes=1024)
var entry = reader.next().value().copy()
assert_equal(entry.path_text(), path)
assert_equal(entry.mode, 0o600)
```
