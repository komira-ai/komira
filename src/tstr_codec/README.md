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
  object key `trees/<digest>`), `to_bytes()`, and `from_bytes` (exactly 32
  bytes, as a binary format stores a digest; none for any other length).
- Every refusal raises `TstrError`: `refusal` is a `TstrRefusal`
  (`TRUNCATED`, `UNSORTED`, `DIRECTORY_TOO_LARGE`, ...). A record's refusal
  has tierstore's message for the same input (`tree record is truncated`,
  a name quoted as Rust's `{:?}` writes it); `MALFORMED_DIGEST`, a digest
  text refused, is this package's own.

- `build_tree(root_mode, entries, limits)` makes the records of a whole tree,
  bottom-up, from the entries of a request, as tierstore's builder does
  (`crates/tierstore/src/tree_record.rs`). An entry is a `/`-separated path
  below the root and what is there: `NewEntry.file(path, sha256, size, mode,
  source)`, `NewEntry.dir(path, mode)`, `NewEntry.symlink(path, target)` or
  `NewEntry.tree(path, digest)`, a tree made before, shared by its root's
  digest. The directories a path implies are made. A mode left out is 0644
  for a file and 0755 for a directory and the root, before hashing. The
  result, a `BuiltTree`, holds the root's digest (the tree's), every distinct
  record once with its digest (`BuiltRecord`), children before the
  directories that hold them and the root's last, and the files sorted by
  path (`BuiltFile`, with the `BlobSource` the entry gave). The order of the
  entries, a subtree sent as entries or as a tree entry, and the sources (in
  no record) leave every digest as it is.
- `TreeLimits` holds a build to at most `max_entries` entries (the
  directories the paths imply count; default `MAX_ENTRIES`, 2^24 - 1),
  `max_depth` names on a path (default `MAX_DEPTH`, 4096) and
  `max_dir_entries` children of one directory (default `MAX_DIR_ENTRIES`).
  Refused by name, with tierstore's message: `ROOT_TREE`, `TOO_DEEP`,
  `UNSUPPORTED_NAME` (with the entry's whole path), `FILE_AND_DIRECTORY`,
  `DUPLICATE`, `EMPTY_FILE_WITH_SOURCE`, `RANGE_OVERFLOW`,
  `TOO_MANY_ENTRIES`, `DIRECTORY_TOO_LARGE`, `MODE_TOO_LARGE` (the root's
  mode or an entry's) and `UNKNOWN_KIND` (an entry made field by field).

The package is the pure codec. It reads no file, opens no connection and reads
no clock: walking a folder on disk into entries, storing a record as
`trees/<digest>` and reading it back, checking that the object hashes to its
key, are the caller's, through an object store.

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

var raw = read.digest().to_bytes()
assert_true(TreeDigest.from_bytes(Span(raw)).value() == read.digest())
assert_true(not TreeDigest.from_bytes(Span(raw)[1:]))
```

A tree built from the entries of a request: the directory `bin` that the path
`bin/cc` implies gets its own record, listed before the root's, and the
order of the entries does not change the tree's digest:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from tstr_codec import NewEntry, TreeDigest, TreeLimits, build_tree

var entries = List[NewEntry]()
entries.append(
    NewEntry.file(
        "bin/cc", TreeDigest.of("cc".as_bytes()), 2, mode=UInt16(0o755)
    )
)
entries.append(NewEntry.symlink("cc", "bin/cc"))
entries.append(NewEntry.dir("tmp", mode=UInt16(0o1777)))
var built = build_tree(None, entries, TreeLimits())
assert_equal(len(built.records), 3)
assert_true(built.records[2].digest == built.root)
assert_equal(built.records[2].record.child_count(), 3)
assert_equal(built.files[0].path, "bin/cc")

var reordered = List[NewEntry]()
for i in range(len(entries)):
    reordered.append(entries[len(entries) - 1 - i].copy())
assert_true(build_tree(None, reordered, TreeLimits()).root == built.root)
```

A tree made before is shared by its digest, with no record made again; a
file's source is kept for the fetch and is in no digest; and a limit is
refused by name:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from tstr_codec import (
    MAX_DEPTH,
    MAX_ENTRIES,
    BlobSource,
    BuiltFile,
    NewEntry,
    NewKind,
    TreeDigest,
    TreeLimits,
    build_tree,
)

var toolchain = TreeDigest.of("an earlier tree's root record".as_bytes())
var sha = TreeDigest.of("main".as_bytes())
var entries = List[NewEntry]()
entries.append(NewEntry.tree("toolchain", toolchain))
entries.append(
    NewEntry.file("src/main", sha, 4, source=BlobSource("packs/1", 64))
)
assert_true(entries[0].kind == NewKind.TREE)
var built = build_tree(UInt16(0o750), entries, TreeLimits())
assert_equal(len(built.records), 2)
assert_true(built.records[1].record.children()[1].digest == toolchain)
assert_true(
    built.files[0] == BuiltFile("src/main", sha, 4, BlobSource("packs/1", 64))
)

var shallow = TreeLimits(max_depth=1)
assert_equal(shallow.max_entries, MAX_ENTRIES)
assert_true(shallow.max_depth < MAX_DEPTH)
var refusal = String()
try:
    _ = build_tree(None, entries, shallow)
except e:
    refusal = String(e.refusal)
assert_equal(refusal, "TOO_DEEP")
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

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/tstr_codec`, version 0.1.0 (`mopm.toml`). The library is `src/tstr_codec/`, its tests are `tests/`. It depends on crypto, a sibling directory (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.crypto >=0.1,<0.2` as a dependency and holds none of that package's files: installing `tstr_codec` installs it with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_floor.txt` | `lines NN.NN` and `branches NN.NN`: the least line and branch coverage `:coverage` may measure; `:coverage_floor` fails when either falls below, and above it passes and prints a hint to raise the figure |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/tstr_codec:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.tstr_codec-0.1.0-mojo1.1.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:tstr_codec` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
