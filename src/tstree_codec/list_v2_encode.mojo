# =============================================================================
# tstree_codec/list_v2_encode.mojo — the writer of a version 2 tree list:
# `encode_v2`, the bytes tierstore's `TreeList::encode_v2` writes for the
# same entries (`crates/tierstore/src/tree_list_v2_encode.rs` of
# komira-ai/tierstore). `list_v2.mojo` has the layout.
# =============================================================================

from std.collections import Dict

from tstr_codec import BlobSource, TreeDigest

from tstree_codec.error import TstreeError, TstreeRefusal
from tstree_codec.list_v1 import (
    ListKind,
    MAX_TREE_LIST_BYTES,
    TreeList,
    _missing_sha256,
    _too_large,
)
from tstree_codec.list_v2 import TREE_LIST_V2_MAGIC
from tstree_codec.util import (
    _Ordered,
    _align8,
    _bytewise_order,
    _empty_sha256,
    _put_u16,
    _put_u32,
    _put_u64,
    _quoted,
    _set_u32,
    _set_u64,
    _stable_order,
)
from tstree_codec.walk import _KIND_DIR, _KIND_FILE, _KIND_SYMLINK, _RECORD_LEN


comptime RANGE_MERGE_GAP: UInt64 = 64 * 1024
"""The gap across which the writer merges the ranges of one key: two files of
a key whose bytes are at most this far apart are one range."""

comptime _DIR_MODE: UInt16 = 0o755


@fieldwise_init
struct _Item(Copyable, Movable):
    """An entry below the root as the writer lays it out: its path, its
    parent's path (empty for the root), its name, and what it is."""

    var path: String
    var parent: String
    var name: String
    var kind: UInt8
    var mode: UInt16
    var size: UInt64
    var source: Optional[BlobSource]
    var sha256: Optional[TreeDigest]
    var target: String


@fieldwise_init
struct _Span(_Ordered):
    """The key number, offset and size of a file with bytes, ordered as a
    tuple of the three."""

    var key: UInt32
    var offset: UInt64
    var size: UInt64

    def _before(self, other: Self) -> Bool:
        if self.key != other.key:
            return self.key < other.key
        if self.offset != other.offset:
            return self.offset < other.offset
        return self.size < other.size


def _split(path: String) -> Tuple[String, String]:
    """The parent path (empty when there is no `/`) and the name of
    `path`."""
    var bytes = path.as_bytes()
    var i = len(bytes)
    while i > 0:
        i -= 1
        if bytes[i] == 47:
            return (String(path[byte=:i]), String(path[byte = i + 1 :]))
    return (String(), path)


def encode_v2(list: TreeList) raises TstreeError -> List[UInt8]:
    """The bytes of `list` as version 2. Every directory the paths imply is
    an entry of its own (mode 0755 unless the list gives one); the entries
    are laid out breadth first from the root, each directory's children
    together and sorted by name; each name is in the names once, each link's
    target after it; the keys are sorted; the ranges are the files' bytes
    sorted by key and offset, merged within `RANGE_MERGE_GAP`; every ignored
    field and padding byte is zero. The same entries in any order are the
    same bytes and the same key.

    Nothing is judged here that the reader judges: a path twice, a name a
    tree may not have, a file with a path below it, make bytes the reader
    refuses. Refused: a file of size above 0 with no `sha256`
    (`MISSING_SHA256`), a name over 255 bytes, which a record cannot hold
    (`NAME_TOO_LONG`), and bytes over `MAX_TREE_LIST_BYTES`
    (`TOO_LARGE`)."""
    var dirs = Dict[String, UInt16]()
    for i in range(len(list.entries)):
        var path = list.entries[i].path
        while _has_slash(path):
            var parent = _split(path)[0]
            if parent not in dirs:
                dirs[parent] = _DIR_MODE
            path = parent^
    var items = List[_Item]()
    var key_set = Dict[String, Int]()
    for i in range(len(list.entries)):
        ref entry = list.entries[i]
        var split = _split(entry.path)
        if entry.kind == ListKind.DIR:
            dirs[entry.path] = entry.mode
        elif entry.kind == ListKind.SYMLINK:
            items.append(
                _Item(
                    entry.path,
                    split[0],
                    split[1],
                    _KIND_SYMLINK,
                    0,
                    0,
                    None,
                    None,
                    entry.target,
                )
            )
        else:
            if entry.size > 0 and not entry.sha256:
                raise _missing_sha256(entry.path)
            if entry.source:
                key_set[entry.source.value().key] = 0
            items.append(
                _Item(
                    entry.path,
                    split[0],
                    split[1],
                    _KIND_FILE,
                    entry.mode,
                    entry.size,
                    entry.source,
                    entry.sha256,
                    String(),
                )
            )
    var dir_paths = List[String]()
    for path in dirs.keys():
        dir_paths.append(path)
    var dir_order = _bytewise_order(dir_paths)
    for i in range(len(dir_order)):
        ref path = dir_paths[dir_order[i]]
        var split = _split(path)
        items.append(
            _Item(
                path,
                split[0],
                split[1],
                _KIND_DIR,
                dirs.get(path, _DIR_MODE),
                0,
                None,
                None,
                String(),
            )
        )
    var order = _grouped(items)
    var placed = _breadth_first(items, order)

    var keys = List[String]()
    for key in key_set.keys():
        keys.append(key)
    var key_order = _bytewise_order(keys)
    var sorted_keys = List[String](capacity=len(keys))
    var key_index = Dict[String, UInt32]()
    for i in range(len(key_order)):
        sorted_keys.append(keys[key_order[i]])
        key_index[keys[key_order[i]]] = UInt32(i)

    var names = List[UInt8]()
    var interned = Dict[String, UInt32]()
    var count = len(placed.item)
    var entries = List[UInt8](capacity=count * _RECORD_LEN)
    var digests = List[UInt8](capacity=count * _RECORD_LEN)
    var spans = List[_Span]()
    var empty = _empty_sha256().to_bytes()
    for at in range(count):
        var record = List[UInt8](length=_RECORD_LEN, fill=0)
        var digest = List[UInt8](length=32, fill=0)
        _set_u32(record, 0, placed.parent[at])
        var kind = _KIND_DIR
        var mode = _DIR_MODE
        var item_at = placed.item[at]
        if item_at >= 0:
            ref item = items[item_at]
            var name_bytes = item.name.as_bytes()
            if len(name_bytes) > 255:
                raise TstreeError(
                    TstreeRefusal.NAME_TOO_LONG,
                    -1,
                    "name too long in " + _quoted(item.path),
                )
            var name_off: UInt32
            var known = interned.get(item.name)
            if known:
                name_off = known.value()
            else:
                name_off = UInt32(len(names))
                interned[item.name] = name_off
                names.extend(name_bytes)
            _set_u32(record, 4, name_off)
            record[14] = UInt8(len(name_bytes))
            kind = item.kind
            mode = item.mode
            if kind == _KIND_FILE:
                digest = item.sha256.value().to_bytes() if item.sha256 else (
                    empty.copy()
                )
                # A file of size 0 has no key: its key and offset stay 0.
                if item.source and item.size > 0:
                    var key = key_index.get(item.source.value().key, 0)
                    var offset = item.source.value().offset
                    _set_u32(record, 8, key)
                    _set_u64(record, 16, offset)
                    spans.append(_Span(key, offset, item.size))
                _set_u64(record, 24, item.size)
            elif kind == _KIND_SYMLINK:
                var target = item.target.as_bytes()
                _set_u64(record, 16, UInt64(len(names)))
                _set_u64(record, 24, UInt64(len(target)))
                names.extend(target)
                mode = 0
        if kind == _KIND_DIR:
            _set_u32(record, 8, placed.first[at])
            _set_u64(record, 16, UInt64(placed.count[at]))
        var kind_mode = (UInt16(kind) << 12) | mode
        record[12] = UInt8(kind_mode & 0xFF)
        record[13] = UInt8(kind_mode >> 8)
        entries.extend(Span(record))
        digests.extend(Span(digest))
    return _layout(entries, digests, sorted_keys, names, _merged(spans), count)


def _has_slash(path: String) -> Bool:
    var bytes = path.as_bytes()
    for i in range(len(bytes)):
        if bytes[i] == 47:
            return True
    return False


def _grouped(items: List[_Item]) -> List[Int]:
    """The positions of `items` sorted by parent path, then by name, each
    bytewise; items of one parent and one name keep their order."""
    var names = List[String](capacity=len(items))
    for i in range(len(items)):
        names.append(items[i].name)
    var by_name = _bytewise_order(names)
    var parents = List[String](capacity=len(items))
    for i in range(len(by_name)):
        parents.append(items[by_name[i]].parent)
    var by_parent = _bytewise_order(parents)
    var order = List[Int](capacity=len(items))
    for i in range(len(by_parent)):
        order.append(by_name[by_parent[i]])
    return order^


struct _Placed(Movable):
    """The entries in the order of the object: for each, the item it is (-1
    for the root), its parent's number, and, for a directory, its first
    child and how many children it has."""

    var item: List[Int]
    var parent: List[UInt32]
    var first: List[UInt32]
    var count: List[UInt32]

    def __init__(out self):
        self.item = [-1]
        self.parent = [0]
        self.first = [0]
        self.count = [0]


def _breadth_first(items: List[_Item], order: List[Int]) -> _Placed:
    """The entries in breadth-first order from the root: each directory's
    children, which `order` holds together and sorted, follow the children
    of the directories before it."""
    # Where each parent's children begin in `order`, and how many.
    var group_start = Dict[String, Int]()
    var group_len = Dict[String, Int]()
    for i in range(len(order)):
        ref parent = items[order[i]].parent
        if parent not in group_start:
            group_start[parent] = i
        group_len[parent] = group_len.get(parent, 0) + 1
    var placed = _Placed()
    var at = 0
    while at < len(placed.item):
        var item_at = placed.item[at]
        var path = String()
        if item_at >= 0:
            if items[item_at].kind != _KIND_DIR:
                at += 1
                continue
            path = items[item_at].path
        var start = group_start.get(path, 0)
        var kids = group_len.get(path, 0)
        placed.first[at] = UInt32(len(placed.item))
        placed.count[at] = UInt32(kids)
        for k in range(start, start + kids):
            placed.item.append(order[k])
            placed.parent.append(UInt32(at))
            placed.first.append(0)
            placed.count.append(0)
        at += 1
    return placed^


def _merged(spans: List[_Span]) -> List[_Span]:
    """The ranges of `spans`: sorted, and merged where a span of a key begins
    at most `RANGE_MERGE_GAP` after the end of the range before it. A range
    is held as key, offset and end."""
    var order = _stable_order(spans)
    var ranges = List[_Span]()
    for i in range(len(order)):
        ref span = spans[order[i]]
        var end = _saturating_add(span.offset, span.size)
        var n = len(ranges)
        if n > 0 and ranges[n - 1].key == span.key and span.offset <= (
            _saturating_add(ranges[n - 1].size, RANGE_MERGE_GAP)
        ):
            ranges[n - 1].size = max(ranges[n - 1].size, end)
        else:
            ranges.append(_Span(span.key, span.offset, end))
    return ranges^


def _saturating_add(a: UInt64, b: UInt64) -> UInt64:
    return a + b if a <= UInt64.MAX - b else UInt64.MAX


def _layout(
    entries: List[UInt8],
    digests: List[UInt8],
    keys: List[String],
    names: List[UInt8],
    ranges: List[_Span],
    count: Int,
) raises TstreeError -> List[UInt8]:
    """The object: the header, then each section at the next multiple of 8,
    zero between them."""
    var offsets = List[UInt8]()
    var blob = List[UInt8]()
    _put_u32(offsets, 0)
    for i in range(len(keys)):
        blob.extend(keys[i].as_bytes())
        _put_u32(offsets, UInt32(len(blob)))
    var range_bytes = List[UInt8]()
    for i in range(len(ranges)):
        _put_u32(range_bytes, ranges[i].key)
        _put_u32(range_bytes, 0)
        _put_u64(range_bytes, ranges[i].offset)
        _put_u64(range_bytes, ranges[i].size - ranges[i].offset)
    var lengths: List[Int] = [
        len(entries),
        len(digests),
        len(offsets),
        len(blob),
        len(names),
        len(range_bytes),
    ]
    var counts: List[Int] = [
        count,
        count,
        len(keys),
        len(blob),
        len(names),
        len(ranges),
    ]
    var places = List[Int](capacity=6)
    var at = 64
    for i in range(6):
        places.append(_align8(at))
        at = places[i] + lengths[i]
    if at > MAX_TREE_LIST_BYTES:
        raise _too_large(at)
    # Every offset and count below fits in 32 bits: the whole is at most
    # 256 MiB.
    var out = List[UInt8](capacity=at)
    out.extend(TREE_LIST_V2_MAGIC.as_bytes())
    _put_u16(out, 1)
    _put_u16(out, 0)
    _put_u32(out, 0)
    for i in range(6):
        _put_u32(out, UInt32(places[i]))
        _put_u32(out, UInt32(counts[i]))
    for i in range(6):
        while len(out) < places[i]:
            out.append(0)
        if i == 0:
            out.extend(Span(entries))
        elif i == 1:
            out.extend(Span(digests))
        elif i == 2:
            out.extend(Span(offsets))
        elif i == 3:
            out.extend(Span(blob))
        elif i == 4:
            out.extend(Span(names))
        else:
            out.extend(Span(range_bytes))
    return out^
