# tstr_codec

The TSTR folder record of a tree: one directory as its one canonical byte form,
read back, and named by its digest. The format is version 1 of the tree record
of [tierstore](https://github.com/komira-ai/tierstore)
(`docs/design/node-local-trees.md`, section 4, and `docs/stored-formats.md`),
and this package writes tierstore's fixtures byte for byte.

```text
"TSTR"  version u8 (1)  mode u16 (big endian)  count uvarint  child*
child:  kind u8 (1 file, 2 dir, 3 symlink)  name_len uvarint  name
        file:    mode u16 (big endian)  size uvarint  sha256 (32 bytes)
        dir:     sha256 of the child's record (32 bytes)
        symlink: target_len uvarint  target
```

- `FolderRecord(mode, children)` is a directory: its mode (0 to 07777) and its
  children, strictly sorted by name, bytewise. The caller sorts; the record
  does not reorder what it is given. Each child is kept as its kind's
  constructor makes it (a field its kind does not carry is dropped), so every
  record encodes, and decodes back to itself. `encode()` is its canonical bytes,
  `digest()` the SHA-256 of those bytes, and the root record's digest names
  the tree.
- `FolderRecord.decode(bytes)` reads one record and refuses every other form:
  another magic or version, a cut field, trailing bytes, a varint not in its
  shortest form or over 64 bits, an unknown kind, text that is not UTF-8 (as
  RFC 3629 defines it: no overlong form, surrogate or code point above
  U+10FFFF), a
  mode bit above 07777, a name that is not one path component, children not
  strictly sorted (a duplicate included), and more than `MAX_DIR_ENTRIES`
  (1,000,000) children, refused by the count before any child is read. Since
  only the canonical form is read, a decoded record's digest is the digest of
  the bytes it was read from.
- `FolderChild.file(name, mode, size, sha256)`, `FolderChild.dir(name,
  digest)` and `FolderChild.symlink(name, target)` make the children;
  `ChildKind` says which a child is.
- `TreeDigest` is a SHA-256: `TreeDigest.of(bytes)`, `from_hex` (exactly 64
  lowercase hex digits, as tierstore reads a digest), `hex()` (the form of the
  object key `trees/<digest>`), `to_bytes()`.
- Every refusal raises `TstrError`: `refusal` is a `TstrRefusal`
  (`TRUNCATED`, `UNSORTED`, `DIRECTORY_TOO_LARGE`, ...). A record's refusal
  has tierstore's message for the same input (`tree record is truncated`,
  a name quoted as Rust's `{:?}` writes it); `MALFORMED_DIGEST`, a digest
  text refused, is this package's own.

The package is the pure codec. It reads no file, opens no connection and reads
no clock: storing a record as `trees/<digest>` and reading it back, checking
that the object hashes to its key, are the caller's, through an object store.

## Examples

A directory with a file, a subdirectory and a symbolic link, encoded, decoded
back to the same record, and named by the digest of its bytes:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from tstr_codec import FolderChild, FolderRecord, TreeDigest

var empty_dir = FolderRecord(0o755, List[FolderChild]())

var children = List[FolderChild]()
children.append(FolderChild.dir("bin", empty_dir.digest()))
children.append(
    FolderChild.file("hello.txt", 0o644, 5, TreeDigest.of("hello".as_bytes()))
)
children.append(FolderChild.symlink("latest", "hello.txt"))
var record = FolderRecord(0o755, children^)

var bytes = record.encode()
var read = FolderRecord.decode(Span(bytes))
assert_true(read == record)
assert_equal(read.child_count(), 3)
assert_true(read.digest() == TreeDigest.of(Span(bytes)))
assert_equal(read.children()[1].name, "hello.txt")
```

A record out of order is refused by name:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from tstr_codec import FolderChild, FolderRecord

var children = List[FolderChild]()
children.append(FolderChild.symlink("b", "x"))
children.append(FolderChild.symlink("a", "x"))
var refusal = String()
try:
    _ = FolderRecord(0o755, children^)
except e:
    refusal = String(e.refusal)
assert_equal(refusal, "UNSORTED")
```
