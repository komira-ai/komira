# =============================================================================
# tstree_codec/manifest.mojo — the version 1 tree manifest: one JSON object
# per directory, naming its children, a subdirectory by its own manifest's
# digest; and `flatten`, which makes the entries of the whole tree.
# =============================================================================
#
# The format is tierstore's (`crates/tierstore/src/tree_manifest.rs` and
# `crates/tierstore/docs/tree-manifest.md` of komira-ai/tierstore):
#
#   {"v":1,"children":[
#     {"kind":"dir","name":"bin","sha256":"<64 hex>","size":123},
#     {"kind":"file","name":"a.txt","sha256":"<64 hex>","size":10,
#      "exec":false,"source":{"key":"out/a1/0","offset":4096}},
#     {"kind":"symlink","name":"lib","target":"bin"}]}
#
# `parse_manifest` judges the size first (no more than `MAX_MANIFEST_BYTES`
# is hashed), then the digest, then the JSON, the version, the shape of
# every child, and then each child in order: its name, its digest, a file's
# source, and the order of the names (sorted bytewise, each once). Members
# this reader does not know are ignored; a child of a kind it does not know
# is refused, its other members unread. `flatten` fetches each distinct
# manifest of a tree once and refuses a tree over its limits before it
# makes any entry: the manifests of a tree of 2^24 entries made of shared
# subtrees are few, and the children of the manifests it holds never add up
# to more than 2^24 - 1.
# =============================================================================

from std.collections import Dict

from json import JsonValue, parse_json_bytes
from tstr_codec import BlobSource, TreeDigest

from tstree_codec.error import TstreeError, TstreeRefusal
from tstree_codec.util import _compare, _is_valid_name, _quoted


comptime MAX_MANIFEST_BYTES: Int = 64 * 1024 * 1024
"""The largest manifest, in bytes."""
comptime MAX_TREE_ENTRIES: UInt64 = (1 << 24) - 1
"""The most entries below the root of a flattened tree."""
comptime MAX_TREE_DEPTH: Int = 4096
"""The most levels of a flattened tree: the root's children are at 1."""


@fieldwise_init
struct ManifestKind(Equatable, ImplicitlyCopyable, Writable):
    """What a child of a manifest is: `DIR`, `FILE` or `SYMLINK`. It writes
    `dir`, `file` or `symlink`."""

    var _value: UInt8

    comptime DIR = ManifestKind(0)
    comptime FILE = ManifestKind(1)
    comptime SYMLINK = ManifestKind(2)

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("dir")
        elif self._value == 1:
            writer.write("file")
        else:
            writer.write("symlink")


@fieldwise_init
struct TreeChild(Copyable, Equatable, Movable, Writable):
    """One child of a manifest. Made by `dir`, `file` or `symlink`; a field
    its kind does not carry is zero, none or empty. It writes its kind and
    name."""

    var name: String
    var kind: ManifestKind
    var digest: TreeDigest
    """A directory's manifest's digest; a file's contents' SHA-256."""
    var size: UInt64
    """A directory's manifest's size, as written (a hint, unchecked); a
    file's length."""
    var exec: Bool
    """Whether a file is executable."""
    var source: Optional[BlobSource]
    """Where a file's bytes are."""
    var target: String
    """What a link says."""

    @staticmethod
    def dir(var name: String, digest: TreeDigest, size: UInt64) -> TreeChild:
        return TreeChild(
            name^, ManifestKind.DIR, digest, size, False, None, String()
        )

    @staticmethod
    def file(
        var name: String,
        digest: TreeDigest,
        size: UInt64,
        exec: Bool = False,
        source: Optional[BlobSource] = None,
    ) -> TreeChild:
        return TreeChild(
            name^, ManifestKind.FILE, digest, size, exec, source, String()
        )

    @staticmethod
    def symlink(var name: String, var target: String) -> TreeChild:
        return TreeChild(
            name^, ManifestKind.SYMLINK, TreeDigest(), 0, False, None, target^
        )

    def __eq__(self, other: Self) -> Bool:
        if self.name != other.name or self.kind != other.kind:
            return False
        if self.digest != other.digest or self.size != other.size:
            return False
        if self.exec != other.exec or self.target != other.target:
            return False
        if Bool(self.source) != Bool(other.source):
            return False
        return not self.source or self.source.value() == other.source.value()

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.kind, " ", _quoted(self.name))


struct TreeManifest(Copyable, Movable):
    """A manifest read: its children, sorted by name, and its size."""

    var children: List[TreeChild]
    var _size: UInt64

    def __init__(out self, var children: List[TreeChild], size: UInt64):
        self.children = children^
        self._size = size

    def size(self) -> UInt64:
        """The bytes it was read from."""
        return self._size


@fieldwise_init
struct TreeEntry(Copyable, Equatable, Movable, Writable):
    """One entry of a flattened tree: its number, its directory's number
    (none for the root) and the child it is. The root is a directory of no
    name with the root's digest and its manifest's size. It writes its
    number and child."""

    var index: UInt32
    var parent: Optional[UInt32]
    var child: TreeChild

    def __eq__(self, other: Self) -> Bool:
        if self.index != other.index or not (self.child == other.child):
            return False
        if Bool(self.parent) != Bool(other.parent):
            return False
        return not self.parent or self.parent.value() == other.parent.value()

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.index, " ", self.child)


trait ManifestSource:
    """Where `flatten` gets the bytes of a manifest by its digest: a store,
    or the manifests a caller gathered before."""

    def fetch(mut self, digest: TreeDigest) raises -> List[UInt8]:
        """The bytes of the manifest `digest`; what it raises is the reason
        `flatten` gives in its `FETCH` refusal."""
        ...


# --- reading one manifest ----------------------------------------------------


def _refused(refusal: TstreeRefusal, message: String) -> TstreeError:
    return TstreeError(refusal, -1, message)


def _malformed(detail: String) -> TstreeError:
    return _refused(TstreeRefusal.MALFORMED, "malformed manifest: " + detail)


def _member(
    value: JsonValue, name: String
) raises TstreeError -> Optional[Int]:
    """The position of member `name` of object `value`, or none; a member
    named twice is refused."""
    var found = Optional[Int](None)
    for i in range(len(value.obj_keys)):
        if value.obj_keys[i] != name:
            continue
        if found:
            raise _malformed("duplicate field `" + name + "`")
        found = i
    return found


def _required(value: JsonValue, name: String) raises TstreeError -> Int:
    var at = _member(value, name)
    if not at:
        raise _malformed("missing field `" + name + "`")
    return at.value()


def _string_at(
    value: JsonValue, name: String
) raises TstreeError -> String:
    """Required member `name` as a string."""
    ref member = value.children[_required(value, name)]
    if not member.is_string():
        raise _malformed("field `" + name + "`: expected a string")
    return member.text


def _u64_of(member: JsonValue, name: String) raises TstreeError -> UInt64:
    if not member.is_integral_number():
        raise _not_u64(name)
    try:
        return member.as_uint64()
    except:
        raise _not_u64(name)


def _not_u64(name: String) -> TstreeError:
    return _malformed(
        "field `" + name + "`: expected an integer from 0 to 2^64 - 1"
    )


def _u64_at(value: JsonValue, name: String) raises TstreeError -> UInt64:
    """Required member `name` as an integer from 0 to 2^64 - 1."""
    return _u64_of(value.children[_required(value, name)], name)


def _set_at(value: JsonValue, name: String) raises TstreeError -> Optional[Int]:
    """The position of optional member `name`, none when absent or null."""
    var at = _member(value, name)
    if not at or value.children[at.value()].is_null():
        return None
    return at


@fieldwise_init
struct _Raw(Copyable, Movable):
    """A child as its JSON reads, every member of its kind of the right
    type: the shape `parse_manifest` checks of every child before it judges
    any."""

    var known: Bool
    """A kind this reader knows."""
    var child: TreeChild
    """The child, its digest unread."""
    var sha256: String
    var has_source: Bool


def _raw_of(value: JsonValue) raises TstreeError -> _Raw:
    if not value.is_object():
        raise _malformed("not a JSON object")
    var kind = _string_at(value, "kind")
    var unknown = _Raw(
        False, TreeChild.symlink(String(), String()), String(), False
    )
    if kind == "symlink":
        var name = _string_at(value, "name")
        var target = _string_at(value, "target")
        return _Raw(True, TreeChild.symlink(name^, target^), String(), False)
    if kind != "dir" and kind != "file":
        return unknown^
    var name = _string_at(value, "name")
    var sha256 = _string_at(value, "sha256")
    var size = _u64_at(value, "size")
    if kind == "dir":
        return _Raw(True, TreeChild.dir(name^, TreeDigest(), size), sha256^, False)
    var exec = False
    var at = _set_at(value, "exec")
    if at:
        ref member = value.children[at.value()]
        if not member.is_bool():
            raise _malformed("field `exec`: expected a bool")
        exec = member.bool_val
    var source = Optional[BlobSource](None)
    at = _set_at(value, "source")
    if at:
        ref member = value.children[at.value()]
        if not member.is_object():
            raise _malformed("field `source`: expected an object")
        var key = _string_at(member, "key")
        var offset = _u64_at(member, "offset")
        source = BlobSource(key^, offset)
    var has_source = Bool(source)
    return _Raw(
        True,
        TreeChild.file(name^, TreeDigest(), size, exec, source),
        sha256^,
        has_source,
    )


def parse_manifest(
    bytes: Span[UInt8, _], expected: TreeDigest
) raises TstreeError -> TreeManifest:
    """Reads the manifest in `bytes`, which must hash to `expected`. The
    module header gives the order of the checks."""
    if len(bytes) > MAX_MANIFEST_BYTES:
        raise _refused(
            TstreeRefusal.MANIFEST_TOO_LARGE,
            "manifest too large: "
            + String(len(bytes))
            + " bytes, at most "
            + String(MAX_MANIFEST_BYTES),
        )
    var actual = TreeDigest.of(bytes)
    if not (actual == expected):
        raise _refused(
            TstreeRefusal.DIGEST_MISMATCH,
            "manifest digest mismatch: expected "
            + expected.hex()
            + ", the bytes hash to "
            + actual.hex(),
        )
    var copy = List[UInt8](capacity=len(bytes))
    copy.extend(bytes)
    var value: JsonValue
    try:
        value = parse_json_bytes(copy)
    except e:
        raise _malformed(String(e))
    if not value.is_object():
        raise _malformed("not a JSON object")
    ref version = value.children[_required(value, "v")]
    if not version.is_number() or version.text != "1":
        raise _refused(
            TstreeRefusal.UNSUPPORTED_VERSION, "unsupported manifest version"
        )
    ref list = value.children[_required(value, "children")]
    if not list.is_array():
        raise _malformed("field `children`: expected an array")
    var raws = List[_Raw](capacity=len(list.children))
    for i in range(len(list.children)):
        raws.append(_raw_of(list.children[i]))
    var children = List[TreeChild](capacity=len(raws))
    for i in range(len(raws)):
        var child = _child_of(raws[i])
        var n = len(children)
        if n > 0:
            ref previous = children[n - 1].name
            var order = _compare(previous.as_bytes(), child.name.as_bytes())
            if order == 0:
                raise _refused(
                    TstreeRefusal.DUPLICATE,
                    "duplicate entry name " + _quoted(child.name),
                )
            if order > 0:
                raise _refused(
                    TstreeRefusal.UNSORTED,
                    "entries not sorted by name: "
                    + _quoted(child.name)
                    + " follows "
                    + _quoted(previous),
                )
        children.append(child^)
    return TreeManifest(children^, UInt64(len(bytes)))


def _child_of(raw: _Raw) raises TstreeError -> TreeChild:
    """The child `raw` reads as: its name a tree may have, its digest 64
    lowercase hex digits, a file's source not on a file of size 0 and ending
    within 64 bits."""
    if not raw.known:
        raise _refused(TstreeRefusal.UNKNOWN_KIND, "unsupported entry kind")
    var child = raw.child.copy()
    if not _is_valid_name(child.name.as_bytes()):
        raise _refused(
            TstreeRefusal.UNSUPPORTED_NAME,
            "unsupported entry name " + _quoted(child.name),
        )
    if child.kind == ManifestKind.SYMLINK:
        return child^
    try:
        child.digest = TreeDigest.from_hex(raw.sha256)
    except:
        raise _refused(
            TstreeRefusal.MALFORMED_DIGEST,
            "malformed digest of entry " + _quoted(child.name),
        )
    if raw.has_source and child.size == 0:
        raise _refused(
            TstreeRefusal.EMPTY_FILE_WITH_SOURCE,
            "file " + _quoted(child.name) + " has size 0 and a source",
        )
    if raw.has_source and child.source.value().offset > UInt64.MAX - child.size:
        raise _refused(
            TstreeRefusal.SOURCE_OVERFLOW,
            "source of file " + _quoted(child.name) + " runs past 2^64",
        )
    return child^


# --- flattening a tree -------------------------------------------------------


def _too_large() -> TstreeError:
    return _refused(
        TstreeRefusal.TREE_TOO_LARGE,
        "tree too large: more than " + String(MAX_TREE_ENTRIES) + " entries",
    )


def _too_deep() -> TstreeError:
    return _refused(
        TstreeRefusal.TREE_TOO_DEEP,
        "tree too deep: more than " + String(MAX_TREE_DEPTH) + " levels",
    )


@fieldwise_init
struct _Below(ImplicitlyCopyable):
    """What is below a directory: its entries counted across all levels, and
    how many levels."""

    var entries: UInt64
    var height: Int

    @staticmethod
    def of(manifest: TreeManifest) -> _Below:
        """What a manifest's own children make, before any directory in it
        is added."""
        var n = len(manifest.children)
        return _Below(UInt64(n), 1 if n > 0 else 0)

    def absorb(mut self, child: _Below, depth: Int) raises TstreeError:
        """Adds the subtree `child`, below a directory entry of a manifest
        whose children are at `depth`."""
        self.entries += child.entries
        if self.entries > MAX_TREE_ENTRIES:
            raise _too_large()
        if depth + child.height > MAX_TREE_DEPTH:
            raise _too_deep()
        self.height = max(self.height, child.height + 1)


@fieldwise_init
struct _Frame(Copyable, Movable):
    """A frame of the walk: a manifest (its number among those loaded), the
    next child to look at, and what the children seen so far add up to."""

    var digest: TreeDigest
    var manifest: Int
    var next: Int
    var below: _Below


struct _Measured(Movable):
    """The manifests of a tree, each loaded once, and its digest's number
    among them."""

    var manifests: List[TreeManifest]
    var number: Dict[String, Int]
    var opened: UInt64
    """The children of every manifest loaded, added up."""

    def __init__(out self):
        self.manifests = List[TreeManifest]()
        self.number = Dict[String, Int]()
        self.opened = 0

    def open[
        S: ManifestSource
    ](
        mut self, digest: TreeDigest, depth: Int, mut source: S
    ) raises TstreeError -> _Frame:
        """Loads the manifest `digest`, whose children are at `depth`, and
        opens a frame for it. Each distinct manifest is held once and every
        one is in the tree at least once, so children of the manifests held
        that add up to more than `MAX_TREE_ENTRIES` are a tree over it, and
        nothing more is loaded."""
        var bytes: List[UInt8]
        try:
            bytes = source.fetch(digest)
        except e:
            raise _refused(
                TstreeRefusal.FETCH,
                "cannot fetch manifest " + digest.hex() + ": " + String(e),
            )
        var manifest = parse_manifest(Span(bytes), digest)
        var below = _Below.of(manifest)
        self.opened += below.entries
        if self.opened > MAX_TREE_ENTRIES:
            raise _too_large()
        if below.height > 0 and depth > MAX_TREE_DEPTH:
            raise _too_deep()
        var number = len(self.manifests)
        self.number[digest.hex()] = number
        self.manifests.append(manifest^)
        return _Frame(digest, number, 0, below)


def flatten[
    S: ManifestSource
](root: TreeDigest, mut source: S) raises TstreeError -> List[TreeEntry]:
    """The entries of the tree whose root manifest is `root`: the root as
    entry 0, then every entry below it, depth first in manifest order. The
    same manifests give the same numbers. A directory that occurs more than
    once is listed at each place, its manifest fetched once. A tree over a
    limit is refused before any entry is made; the walk keeps its own stack,
    so its depth is not the thread's."""
    var measured = _Measured()
    var finished = Dict[String, _Below]()
    var current = measured.open(root, 1, source)
    var parents = List[_Frame]()
    while True:
        # The children of `current` are at this depth.
        var depth = len(parents) + 1
        var descend = Optional[TreeDigest](None)
        ref children = measured.manifests[current.manifest].children
        while current.next < len(children):
            ref child = children[current.next]
            current.next += 1
            if child.kind != ManifestKind.DIR:
                continue
            var known = finished.get(child.digest.hex())
            if known:
                current.below.absorb(known.value(), depth)
            else:
                descend = child.digest
                break
        if descend:
            var frame = measured.open(descend.value(), depth + 1, source)
            parents.append(current^)
            current = frame^
            continue
        finished[current.digest.hex()] = current.below
        if len(parents) == 0:
            break
        var parent = parents.pop()
        parent.below.absorb(current.below, depth - 1)
        current = parent^
    return _entries_of(root, measured, current.below.entries)


def _entries_of(
    root: TreeDigest, measured: _Measured, count: UInt64
) -> List[TreeEntry]:
    """The entries of the tree `root`, every manifest of which `measured`
    holds."""
    var entries = List[TreeEntry](capacity=Int(count) + 1)
    var first = measured.number.get(root.hex(), 0)
    entries.append(
        TreeEntry(
            0,
            None,
            TreeChild.dir(String(), root, measured.manifests[first].size()),
        )
    )
    # (manifest, next child, the number of its directory)
    var stack = List[Tuple[Int, Int, UInt32]]()
    stack.append((first, 0, UInt32(0)))
    while len(stack) > 0:
        var top = len(stack) - 1
        var manifest = stack[top][0]
        var next = stack[top][1]
        var parent = stack[top][2]
        ref children = measured.manifests[manifest].children
        if next >= len(children):
            _ = stack.pop()
            continue
        stack[top] = (manifest, next + 1, parent)
        ref child = children[next]
        var index = UInt32(len(entries))
        entries.append(TreeEntry(index, parent, child.copy()))
        if child.kind == ManifestKind.DIR:
            stack.append((measured.number.get(child.digest.hex(), 0), 0, index))
    return entries^
