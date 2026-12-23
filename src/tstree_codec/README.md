# tstree_codec

The tree lists and the tree manifest of
[tierstore](https://github.com/komira-ai/tierstore), read and written as pure
bytes: the same bytes tierstore writes, the same refusals of what it refuses,
with tierstore's messages. A tree is made of the folder records of
[`tstr_codec`](https://github.com/komira-ai/komira/tree/main/src/tstr_codec), on which this package depends.

| format | what it is | here |
|---|---|---|
| version 1 list | every entry of a tree, one JSON object per line | `TreeList`, `parse_tree_list` |
| version 2 list (`TSTREE`) | the same tree in 32-byte records, breadth first | `encode_v2`, `TreeListV2`, `ListImage` |
| L2 list (`TSL2TREE`) | a version 2 list with each file's pack and every 1 MiB cell's SHA-256 | `sidecar_from_v2`, `TreeListL2`, `open_sidecar` |
| version 1 manifest | one JSON object per directory | `parse_manifest`, `flatten` |

- **Version 1** (`list_v1.mojo`). `TreeList(entries)` of `ListEntry.file(path,
  mode, size, source, sha256)`, `ListEntry.dir(path, mode)` and
  `ListEntry.symlink(path, target)`. `encode()` writes the bytes a client
  stores, sorted by path bytewise; `tree_list_key(bytes)` is the key they are
  stored under, `cas/l/<SHA-256>`, and `tree_list_digest(key)` reads the
  digest back. `parse_tree_list(bytes, digest)` judges the size, then the
  digest, then each line, and refuses by line number. `into_entries()` gives
  the entries for `tstr_codec.build_tree`.
- **Version 2** (`list_v2.mojo`, `list_v2_encode.mojo`). `encode_v2(list)`
  lays out the same entries as tierstore's writer: the directories the paths
  imply, breadth first, each name once, the keys sorted, the ranges merged
  across gaps of up to `RANGE_MERGE_GAP`. `TreeListV2.open(bytes)` opens a list
  (header, sections, keys, ranges); `build(limits, sink)` walks it once,
  handing `sink` (a `SpanSink`; `NoSpans` drops them) the span of each new
  digest as its file is checked, and makes the `BuiltTree` that
  `build_tree` makes of the same entries.
- **In place** (`image.mojo`). `ListImage.open(bytes, limits, sink)` opens and
  walks a version 2 list, handing `sink` the span of every file, and then
  reads it where it is: `entry(i)`, `mode(i)`, `children(dir)`,
  `child(dir, name)` (a binary search), `children_after(dir, name)` (where a
  listing goes on), `find(path)` and `find_entry(path)`. The bytes are a
  span: a `List`, or a `ByteView` of a mapping through its span.
- **L2** (`l2_read.mojo`, `l2_types.mojo`, `l2_write.mojo`).
  `sidecar_from_v2(v2, packs)` writes the L2 sidecar of a version 2 list,
  asking a `PackSource` for each key's `PackInfo` (its `PackCells`, made by a
  `CellHasher` as the pack's bytes stream past, its upload part size, whether
  it is shared); `sidecar_key(tree_id)` is its key, `cas/l2/<tree id>`.
  `TreeListL2.open(bytes)` opens one: the header and its CRC-32C first, then the
  packs, ranges, extensions and entries. It gives the tree id, `node(i)`,
  `children(dir)`, `dir_lookup(dir, name)`, each pack's record, cells and
  root (`pack_root_of(size, cells)`: the SHA-256 of `TSPACK1`, the size, the
  cell shift and the cells), and `projection()`, the version 2 list it holds.
  `open_sidecar(fetched, tree_id)` also refuses a list of another tree and
  one whose projection does not hash to its tree id.
- **Manifest** (`manifest.mojo`). `parse_manifest(bytes, digest)` reads one
  manifest; `flatten(root, source)` makes the entries of the whole tree, depth
  first, fetching each distinct manifest once from a `ManifestSource`, and
  refuses a tree over 2^24 - 1 entries or 4096 levels before it makes any.

Every refusal is a `TstreeError`: `refusal` is a `TstreeRefusal`
(`NO_END`, `BAD_MAGIC`, `CRC`, `TREE_TOO_DEEP`, ...), `index` the line,
entry, key, pack, range or section it is about (-1 when none), and `message`
tierstore's text for the same input. `unsupported()` is true for a list this
release does not read rather than a wrong one (an older list where an L2
list is read, a missing sidecar, an unknown L2 version or cell digest).
Members of a JSON format this reader does not know are ignored, and so are
the minor version of a binary list, the flags byte of an entry record, an
L2 header longer than 192 bytes, and an extension that is not required: the
`*_newer` fixtures hold each, and read the same.

The package reads no file, opens no connection and reads no clock: fetching
a list or a manifest, checking that a span read from a pack hashes to its
digest, and serving a tree are the caller's. `tests/fixtures` holds
tierstore's own fixtures, copied byte for byte; its README names each one's
origin and SHA-256.

## Examples

A version 1 list written, read back under its key, and laid out as version
2; the version 2 list builds the same tree as the version 1 entries, and is
read in place:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from tstr_codec import BlobSource, TreeDigest, TreeLimits, build_tree
from tstree_codec import (
    TREE_LIST_PREFIX,
    TREE_LIST_V2_MAGIC,
    ImageEntry,
    ImageKind,
    ImageRange,
    ListEntry,
    ListImage,
    ListKind,
    ListRange,
    NoSpans,
    TreeList,
    TreeListV2,
    encode_v2,
    is_tree_list_v2,
    parse_tree_list,
    tree_list_digest,
    tree_list_key,
)

var entries = List[ListEntry]()
entries.append(
    ListEntry.file(
        "bin/cc",
        0o755,
        2,
        BlobSource("out/a1/0", 0),
        TreeDigest.of("cc".as_bytes()),
    )
)
entries.append(ListEntry.symlink("lib", "bin"))
entries.append(ListEntry.dir("tmp", 0o1777))
var list = TreeList(entries^)

var v1 = list.encode()
var key = tree_list_key(Span(v1))
assert_true(key.startswith(TREE_LIST_PREFIX))
var read = parse_tree_list(Span(v1), tree_list_digest(key).value())
assert_true(read == list)
assert_true(read.entries[0].kind == ListKind.FILE)

var v2 = encode_v2(list)
assert_true(is_tree_list_v2(Span(v2)))
for i in range(8):
    assert_equal(v2[i], TREE_LIST_V2_MAGIC.as_bytes()[i])
assert_true(TreeListV2.open(Span(v2)).ranges()[0] == ListRange(0, 0, 2))
var spans = NoSpans()
var built = TreeListV2.open(Span(v2)).build(TreeLimits(), spans)
var same = build_tree(None, list.into_entries(), TreeLimits())
assert_true(built.root == same.root)

var image = ListImage.open(Span(v2), TreeLimits(), spans)
assert_equal(image.len(), 5)
var cc: ImageEntry = image.find_entry("bin/cc")
assert_true(cc.kind == ImageKind.FILE)
assert_equal(Int(cc.size), 2)
assert_equal(cc.source.value().key, "out/a1/0")
assert_equal(Int(image.mode(image.find("lib")).value()), 0o777)
var top: ImageRange = image.children(0)
assert_equal(Int(top.end - top.start), 3)
```

A caller's sink gets the span of each file as the walk checks it, in the
order of the entries, so that its reads can start before the walk ends:

```mojo module
from std.testing import assert_equal, assert_true
from tstr_codec import BlobSource, TreeDigest, TreeLimits
from tstree_codec import (
    ListEntry,
    ListImage,
    ListSpan,
    SpanSink,
    TreeList,
    encode_v2,
)


struct Reads(SpanSink):
    var spans: List[ListSpan]

    def __init__(out self):
        self.spans = List[ListSpan]()

    def span(mut self, span: ListSpan):
        self.spans.append(span)


def main() raises:
    var b = TreeDigest.of("bbbb".as_bytes())
    var entries = List[ListEntry]()
    entries.append(
        ListEntry.file(
            "a", 0o644, 3, BlobSource("out/p", 0), TreeDigest.of("aaa".as_bytes())
        )
    )
    entries.append(ListEntry.file("b", 0o644, 4, BlobSource("out/p", 3), b))
    var v2 = encode_v2(TreeList(entries^))
    var reads = Reads()
    var image = ListImage.open(Span(v2), TreeLimits(), reads)
    assert_equal(Int(image.files()), 2)
    assert_equal(len(reads.spans), 2)
    assert_true(reads.spans[1] == ListSpan(0, 3, 4, b))
```

The bounds every reader holds, and a name one byte over its bound refused
by the writer:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from tstree_codec import (
    MAX_KEY_BYTES,
    MAX_MANIFEST_BYTES,
    MAX_NAME_BYTES,
    MAX_PATH_BYTES,
    MAX_TARGET_BYTES,
    MAX_TREE_DEPTH,
    MAX_TREE_ENTRIES,
    MAX_TREE_LIST_BYTES,
    RANGE_MERGE_GAP,
    ListEntry,
    TreeList,
    TstreeError,
    encode_v2,
)

assert_equal(MAX_TREE_LIST_BYTES, 256 * 1024 * 1024)
assert_equal(MAX_PATH_BYTES, 4096)
assert_equal(MAX_TARGET_BYTES, 4096)
assert_equal(MAX_KEY_BYTES, 1024)
assert_equal(Int(RANGE_MERGE_GAP), 64 * 1024)
assert_equal(MAX_MANIFEST_BYTES, 64 * 1024 * 1024)
assert_equal(Int(MAX_TREE_ENTRIES), (1 << 24) - 1)
assert_equal(MAX_TREE_DEPTH, 4096)

var entries = List[ListEntry]()
entries.append(ListEntry.dir(String("n") * (MAX_NAME_BYTES + 1), 0o755))
var list = TreeList(entries^)
var refusal = String()
try:
    _ = encode_v2(list)
except e:
    var err: TstreeError = e.copy()
    refusal = String(err.refusal)
assert_equal(refusal, "NAME_TOO_LONG")
```

A manifest read under its digest, and a refusal by name and message:

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo
from tstr_codec import TreeDigest
from tstree_codec import (
    ManifestKind,
    TreeChild,
    TreeManifest,
    TstreeRefusal,
    parse_manifest,
)

var text = String('{"v":1,"children":[{"kind":"file","name":"a.txt",')
text += '"sha256":"' + TreeDigest.of("a".as_bytes()).hex() + '","size":1}]}'
var bytes = List[UInt8]()
bytes.extend(text.as_bytes())
var manifest: TreeManifest = parse_manifest(
    Span(bytes), TreeDigest.of(Span(bytes))
)
assert_equal(len(manifest.children), 1)
var child: TreeChild = manifest.children[0].copy()
assert_true(child.kind == ManifestKind.FILE)
assert_equal(child.name, "a.txt")
assert_false(child.exec)

var message = String()
try:
    _ = parse_manifest(Span(bytes), TreeDigest())
except e:
    assert_true(e.refusal == TstreeRefusal.DIGEST_MISMATCH)
    message = e.message
assert_true(message.startswith("manifest digest mismatch: expected "))
```

A tree of manifests flattened from its root: each manifest fetched from the
caller's source once, the entries numbered depth first, each naming its
directory's number:

```mojo module
from std.collections import Dict
from std.testing import assert_equal, assert_true
from tstr_codec import TreeDigest
from tstree_codec import ManifestKind, ManifestSource, TreeEntry, flatten


struct Store(ManifestSource):
    var by_digest: Dict[String, List[UInt8]]

    def __init__(out self):
        self.by_digest = Dict[String, List[UInt8]]()

    def put(mut self, text: String) -> TreeDigest:
        var bytes = List[UInt8]()
        bytes.extend(text.as_bytes())
        var digest = TreeDigest.of(Span(bytes))
        self.by_digest[digest.hex()] = bytes^
        return digest

    def fetch(mut self, digest: TreeDigest) raises -> List[UInt8]:
        var found = self.by_digest.get(digest.hex())
        if not found:
            raise Error("no manifest " + digest.hex())
        return found.value().copy()


def main() raises:
    var store = Store()
    var a = TreeDigest.of("a".as_bytes()).hex()
    var docs = store.put(
        '{"v":1,"children":[{"kind":"file","name":"a.txt","sha256":"'
        + a
        + '","size":1}]}'
    )
    var root = store.put(
        '{"v":1,"children":[{"kind":"dir","name":"docs","sha256":"'
        + docs.hex()
        + '","size":1},{"kind":"symlink","name":"latest","target":"docs"}]}'
    )
    var entries: List[TreeEntry] = flatten(root, store)
    assert_equal(len(entries), 4)
    assert_true(not entries[0].parent)
    assert_equal(entries[2].child.name, "a.txt")
    assert_equal(Int(entries[2].parent.value()), 1)
    assert_true(entries[3].child.kind == ManifestKind.SYMLINK)
    assert_equal(Int(entries[3].parent.value()), 0)
```

The L2 sidecar of a version 2 list, from the cells of its one pack, opened
and checked against its tree id:

```mojo module
from std.testing import assert_equal, assert_true
from tstr_codec import BlobSource, TreeDigest
from tstree_codec import (
    CELL_BYTES,
    CELL_DIGEST_SHA256,
    CELL_SHIFT,
    EXTENSION_REQUIRED,
    L2_HEADER_LEN,
    L2_MAGIC,
    PACK_FULLY_COVERED,
    PACK_SHARED,
    SIDECAR_PREFIX,
    CellHasher,
    L2Shape,
    ListEntry,
    Node,
    NodeKind,
    NodeRange,
    PackCells,
    PackInfo,
    PackRange,
    PackRecord,
    PackSource,
    TreeList,
    TreeListL2,
    encode_v2,
    open_sidecar,
    pack_root_of,
    sidecar_from_v2,
    sidecar_key,
    sidecar_key_under,
)


struct OnePack(PackSource):
    var bytes: List[UInt8]

    def __init__(out self, var bytes: List[UInt8]):
        self.bytes = bytes^

    def pack(mut self, key: String) -> Optional[PackInfo]:
        if key != "out/a1/0":
            return None
        return PackInfo(PackCells.of(Span(self.bytes)), 0, False)


def main() raises:
    var pack = List[UInt8]()
    pack.extend("cc".as_bytes())
    var entries = List[ListEntry]()
    entries.append(
        ListEntry.file(
            "cc", 0o644, 2, BlobSource("out/a1/0", 0), TreeDigest.of(Span(pack))
        )
    )
    var v2 = encode_v2(TreeList(entries^))
    var source = OnePack(pack.copy())
    var l2 = sidecar_from_v2(Span(v2), source)

    var list = TreeListL2.open(Span(l2))
    list.check_tree_id()
    assert_true(list.tree_id() == TreeDigest.of(Span(v2)))
    assert_equal(sidecar_key(list.tree_id()), "cas/l2/" + list.tree_id().hex())
    var record: PackRecord = list.pack_record(0).value().copy()
    assert_equal(record.key, "out/a1/0")
    assert_equal(record.pack_flags, PACK_FULLY_COVERED)
    assert_equal(record.pack_flags & PACK_SHARED, UInt8(0))
    assert_equal(record.cell_shift, CELL_SHIFT)
    var cell = list.cell_digest(0, 0).value()
    assert_true(cell == TreeDigest.of(Span(pack)))
    var root = pack_root_of(2, Span(cell.to_bytes()))
    assert_true(list.pack_root(0).value() == root)
    assert_true(list.projection() == v2)

    # The header: magic, length, cell digest and cell shift.
    for i in range(8):
        assert_equal(l2[i], L2_MAGIC.as_bytes()[i])
    assert_equal(Int(l2[16]), L2_HEADER_LEN)
    assert_equal(l2[20], CELL_DIGEST_SHA256)
    assert_equal(l2[21], CELL_SHIFT)
    assert_equal(CELL_BYTES, UInt64(1) << UInt64(CELL_SHIFT))
    # An extension whose tag has this bit set is refused by a reader that
    # does not know it.
    assert_equal(EXTENSION_REQUIRED, UInt32(1) << 31)

    # The tree: the root and its one file, and the file's range of its pack.
    var shape: L2Shape = list.shape()
    assert_equal(Int(shape.entries), 2)
    assert_equal(Int(shape.files), 1)
    var node: Node = list.node(1).value().copy()
    assert_true(node.kind == NodeKind.FILE)
    assert_equal(node.name, "cc")
    assert_true(list.children(0).value() == NodeRange(1, 2))
    assert_true(list.ranges()[0] == PackRange(0, 0, 2))

    # A pack's cells as its bytes stream past, in pieces of any size.
    var hasher = CellHasher()
    hasher.update(Span(pack)[0:1])
    hasher.update(Span(pack)[1:2])
    assert_true(hasher.finish() == PackCells.of(Span(pack)))

    # The sidecar's key, in the default folder or another, and the sidecar
    # opened from what its fetch gave.
    var id = list.tree_id()
    assert_true(sidecar_key(id).startswith(SIDECAR_PREFIX))
    assert_equal(sidecar_key_under("trees/", id), "trees/l2/" + id.hex())
    var fetched = open_sidecar(Optional(Span(l2).as_imm()), id)
    assert_true(fetched.tree_id() == id)
```
