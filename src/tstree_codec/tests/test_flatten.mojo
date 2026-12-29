# =============================================================================
# tstree_codec/tests/test_flatten.mojo — a tree of manifests is flattened to
# numbered entries, its limits are refused by name, and a manifest source that
# fails or lies is reported with the digest asked for.
# =============================================================================
#
#   * the root is entry 0 (no parent, name "", a directory with the root's
#     digest and its manifest's size); the rest are numbered depth first in
#     manifest order, each naming the index of its directory; an empty tree is
#     the root alone; the same tree gives the same entries however its
#     manifests were stored;
#   * a directory that occurs in several places is listed at each, with fresh
#     indices and its own parent, and its manifest is fetched once; its files
#     and links keep their attributes at each place;
#   * a source that cannot give a manifest is refused `FETCH` with the digest
#     asked for and the source's own error text, for the root and for a child;
#     bytes that do not hash to the digest asked for are refused
#     `DIGEST_MISMATCH`; a child manifest that is itself refused is refused for
#     what it is;
#   * depth: a chain of 4096 nested directories is accepted, one of 4097 is
#     refused `TREE_TOO_DEEP`, an empty directory at depth 4096 is accepted,
#     a far deeper chain is refused without fetching all of it, and a shared
#     subtree met again deeper is refused for the depth it has there;
#   * size: shared subtrees that make more than 16777215 entries are refused
#     `TREE_TOO_LARGE` by the manifests alone, each fetched once.
# =============================================================================

from std.collections import Dict
from std.testing import TestSuite, assert_equal, assert_true

from tstr_codec import TreeDigest
from tstree_codec import (
    ManifestKind,
    ManifestSource,
    TreeEntry,
    TstreeError,
    flatten,
)


comptime SHA_A = (
    "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
)


struct Store(ManifestSource, Movable):
    """Manifests by digest, and how many times each was asked for."""

    var blobs: Dict[String, List[UInt8]]
    var asked: Dict[String, Int]
    var total: Int

    def __init__(out self):
        self.blobs = Dict[String, List[UInt8]]()
        self.asked = Dict[String, Int]()
        self.total = 0

    def put(mut self, text: String) -> TreeDigest:
        var bytes = _list(text)
        var digest = TreeDigest.of(Span(bytes))
        self.blobs[digest.hex()] = bytes^
        return digest

    def put_under(mut self, digest: TreeDigest, text: String):
        """Store `text` as the bytes asked for under `digest`, which are not
        the ones that hash to it."""
        self.blobs[digest.hex()] = _list(text)

    def count_of(self, digest: TreeDigest) -> Int:
        return self.asked.get(digest.hex(), 0)

    def fetch(mut self, digest: TreeDigest) raises -> List[UInt8]:
        var key = digest.hex()
        self.total += 1
        self.asked[key] = self.asked.get(key, 0) + 1
        if key not in self.blobs:
            raise Error("no such manifest")
        return self.blobs[key].copy()


struct Liar(ManifestSource, Movable):
    """A source that answers every digest with the same bytes."""

    var bytes: List[UInt8]

    def __init__(out self, text: String):
        self.bytes = _list(text)

    def fetch(mut self, digest: TreeDigest) raises -> List[UInt8]:
        return self.bytes.copy()


def _list(text: String) -> List[UInt8]:
    var b = text.as_bytes()
    var out = List[UInt8]()
    for i in range(len(b)):
        out.append(b[i])
    return out^


def _join(parts: List[String]) -> String:
    var out = String()
    for i in range(len(parts)):
        if i > 0:
            out += ","
        out += parts[i]
    return out^


def _dir(name: String, digest: TreeDigest) -> String:
    return (
        "{\"name\":\""
        + name
        + "\",\"kind\":\"dir\",\"sha256\":\""
        + digest.hex()
        + "\",\"size\":1}"
    )


def _file(name: String, size: Int) -> String:
    return (
        "{\"name\":\""
        + name
        + "\",\"kind\":\"file\",\"sha256\":\""
        + SHA_A
        + "\",\"size\":"
        + String(size)
        + "}"
    )


def _file_sourced(name: String) -> String:
    return (
        "{\"name\":\""
        + name
        + "\",\"kind\":\"file\",\"exec\":true,\"sha256\":\""
        + SHA_A
        + "\",\"size\":1,\"source\":{\"key\":\"k/1\",\"offset\":9}}"
    )


def _link(name: String, target: String) -> String:
    return (
        "{\"name\":\""
        + name
        + "\",\"kind\":\"symlink\",\"target\":\""
        + target
        + "\"}"
    )


def _manifest(children: List[String]) -> String:
    return "{\"v\":1,\"children\":[" + _join(children) + "]}"


def _pad3(i: Int) -> String:
    if i < 10:
        return "00" + String(i)
    if i < 100:
        return "0" + String(i)
    return String(i)


def _describe(entries: List[TreeEntry]) -> List[String]:
    """Each entry as `index:parent:name`, the parent `-` for the root."""
    var out = List[String]()
    for i in range(len(entries)):
        var parent = String("-")
        if entries[i].parent:
            parent = String(entries[i].parent.value())
        out.append(String(entries[i].index) + ":" + parent + ":" + entries[i].child.name)
    return out^


def _assert_entries(entries: List[TreeEntry], want: List[String]) raises:
    var got = _describe(entries)
    assert_equal(len(got), len(want))
    for i in range(len(want)):
        assert_equal(got[i], want[i])


def _flatten_error[
    S: ManifestSource
](root: TreeDigest, mut source: S) -> Optional[TstreeError]:
    try:
        _ = flatten(root, source)
    except e:
        return e.copy()
    return None


def _assert_flatten_refused[
    S: ManifestSource
](root: TreeDigest, mut source: S, refusal: StaticString, message: String) raises:
    var found = _flatten_error(root, source)
    if not found:
        raise Error("accepted: " + root.hex())
    var err = found.value().copy()
    assert_equal(String(err.refusal), String(refusal))
    assert_equal(err.message, message)
    assert_equal(err.index, -1)
    assert_equal(String(err), message)


def _chain(mut store: Store, levels: Int, bottom_file: Bool) -> TreeDigest:
    """`levels` manifests, each holding one directory `d` that is the next;
    the last holds the file `f`, or nothing."""
    var bottom = List[String]()
    if bottom_file:
        bottom.append(_file("f", 1))
    var top = store.put(_manifest(bottom))
    for _ in range(1, levels):
        var one = List[String]()
        one.append(_dir("d", top))
        top = store.put(_manifest(one))
    return top


def test_entries_are_numbered_depth_first_in_manifest_order() raises:
    var store = Store()
    var inner = store.put(_manifest([_file("x", 1), _link("y", "x")]))
    var lib = store.put(_manifest([_dir("inner", inner), _file("z", 2)]))
    var empty = store.put(_manifest(List[String]()))
    var root = store.put(
        _manifest(
            [_dir("a", lib), _file("b", 1), _dir("c", empty), _link("d", "b")]
        )
    )
    var entries = flatten(root, store)
    var want: List[String] = [
        "0:-:",
        "1:0:a",
        "2:1:inner",
        "3:2:x",
        "4:2:y",
        "5:1:z",
        "6:0:b",
        "7:0:c",
        "8:0:d",
    ]
    _assert_entries(entries, want)
    assert_true(entries[1].child.kind == ManifestKind.DIR)
    assert_true(entries[1].child.digest == lib)
    assert_true(entries[3].child.kind == ManifestKind.FILE)
    assert_equal(entries[5].child.size, UInt64(2))
    assert_true(entries[8].child.kind == ManifestKind.SYMLINK)
    assert_equal(entries[8].child.target, "b")


def test_the_root_entry_is_the_root_directory_with_its_manifests_size() raises:
    var store = Store()
    var text = _manifest([_file("a", 1)])
    var root = store.put(text)
    var entries = flatten(root, store)
    assert_equal(len(entries), 2)
    assert_equal(entries[0].index, UInt32(0))
    assert_true(not entries[0].parent)
    assert_equal(entries[0].child.name, "")
    assert_true(entries[0].child.kind == ManifestKind.DIR)
    assert_true(entries[0].child.digest == root)
    assert_equal(entries[0].child.size, UInt64(len(text.as_bytes())))


def test_an_empty_tree_is_the_root_alone() raises:
    var store = Store()
    var root = store.put(_manifest(List[String]()))
    var want: List[String] = ["0:-:"]
    _assert_entries(flatten(root, store), want)
    assert_equal(store.total, 1)


def test_the_same_manifests_give_the_same_entries_in_any_storage_order() raises:
    var first = Store()
    var one = first.put(_manifest([_file("one", 1)]))
    var two = first.put(_manifest([_file("two", 2), _file("two2", 3)]))
    var root = first.put(
        _manifest([_dir("p", one), _dir("q", two), _file("r", 1)])
    )
    var second = Store()
    _ = second.put(_manifest([_file("two", 2), _file("two2", 3)]))
    _ = second.put(_manifest([_file("one", 1)]))
    var root_again = second.put(
        _manifest([_dir("p", one), _dir("q", two), _file("r", 1)])
    )
    assert_true(root == root_again)
    var a = flatten(root, first)
    var b = flatten(root, first)
    var c = flatten(root_again, second)
    assert_equal(len(a), 7)
    assert_true(a == b)
    assert_true(a == c)


def test_a_shared_subtree_is_listed_at_each_place_and_fetched_once() raises:
    var store = Store()
    var shared = store.put(_manifest([_file("f", 1), _file("g", 1)]))
    var root = store.put(
        _manifest([_dir("a", shared), _dir("b", shared), _dir("c", shared)])
    )
    var entries = flatten(root, store)
    var want: List[String] = [
        "0:-:",
        "1:0:a",
        "2:1:f",
        "3:1:g",
        "4:0:b",
        "5:4:f",
        "6:4:g",
        "7:0:c",
        "8:7:f",
        "9:7:g",
    ]
    _assert_entries(entries, want)
    assert_equal(store.total, 2)
    assert_equal(store.count_of(root), 1)
    assert_equal(store.count_of(shared), 1)


def test_a_shared_subtree_keeps_its_attributes_at_each_place() raises:
    var store = Store()
    var shared = store.put(_manifest([_file_sourced("f"), _link("l", "target")]))
    var root = store.put(_manifest([_dir("a", shared), _dir("b", shared)]))
    var entries = flatten(root, store)
    assert_equal(len(entries), 7)
    for place in range(2):
        var f = entries[2 + 3 * place].child.copy()
        assert_true(f.exec)
        assert_equal(f.source.value().key, "k/1")
        assert_equal(f.source.value().offset, UInt64(9))
        assert_equal(entries[3 + 3 * place].child.target, "target")
    assert_equal(entries[5].parent.value(), UInt32(4))
    assert_equal(entries[6].parent.value(), UInt32(4))


def test_a_manifest_the_source_does_not_have_is_refused_fetch_for_the_root() raises:
    var store = Store()
    var missing = TreeDigest.of(Span(_list("missing")))
    _assert_flatten_refused(
        missing,
        store,
        "FETCH",
        "cannot fetch manifest " + missing.hex() + ": no such manifest",
    )


def test_a_manifest_the_source_does_not_have_is_refused_fetch_for_a_child() raises:
    var store = Store()
    var missing = TreeDigest.of(Span(_list("missing")))
    var root = store.put(_manifest([_dir("a", missing)]))
    _assert_flatten_refused(
        root,
        store,
        "FETCH",
        "cannot fetch manifest " + missing.hex() + ": no such manifest",
    )


def test_bytes_that_do_not_hash_to_the_digest_asked_are_refused_for_a_child() raises:
    var store = Store()
    var asked = TreeDigest.of(Span(_list("asked")))
    var other_text = _manifest([_file("x", 1)])
    store.put_under(asked, other_text)
    var root = store.put(_manifest([_dir("a", asked)]))
    var actual = TreeDigest.of(Span(_list(other_text)))
    _assert_flatten_refused(
        root,
        store,
        "DIGEST_MISMATCH",
        "manifest digest mismatch: expected "
        + asked.hex()
        + ", the bytes hash to "
        + actual.hex(),
    )


def test_a_source_that_answers_the_root_with_other_bytes_is_refused() raises:
    var text = _manifest(List[String]())
    var liar = Liar(text)
    var asked = TreeDigest.of(Span(_list("asked")))
    var actual = TreeDigest.of(Span(_list(text)))
    _assert_flatten_refused(
        asked,
        liar,
        "DIGEST_MISMATCH",
        "manifest digest mismatch: expected "
        + asked.hex()
        + ", the bytes hash to "
        + actual.hex(),
    )


def test_a_child_manifest_that_is_refused_is_refused_for_what_it_is() raises:
    var store = Store()
    var bad = store.put("{\"v\":2,\"children\":[]}")
    var root = store.put(_manifest([_dir("a", bad)]))
    _assert_flatten_refused(
        root, store, "UNSUPPORTED_VERSION", "unsupported manifest version"
    )
    var broken = store.put("not json")
    var again = store.put(_manifest([_dir("a", broken)]))
    var found = _flatten_error(again, store)
    assert_equal(String(found.value().refusal), "MALFORMED")
    assert_true(found.value().message.startswith("malformed manifest: "))


def test_a_chain_of_4096_nested_directories_is_accepted() raises:
    var store = Store()
    var root = _chain(store, 4096, True)
    var entries = flatten(root, store)
    assert_equal(len(entries), 4097)
    assert_equal(entries[4096].child.name, "f")
    assert_equal(entries[4096].parent.value(), UInt32(4095))
    assert_equal(entries[1].parent.value(), UInt32(0))
    assert_equal(store.total, 4096)


def test_a_chain_of_4097_nested_directories_is_refused_too_deep() raises:
    var store = Store()
    var root = _chain(store, 4097, True)
    _assert_flatten_refused(
        root,
        store,
        "TREE_TOO_DEEP",
        "tree too deep: more than 4096 levels",
    )


def test_an_empty_directory_at_depth_4096_is_accepted() raises:
    var store = Store()
    var root = _chain(store, 4097, False)
    var entries = flatten(root, store)
    assert_equal(len(entries), 4097)
    assert_equal(entries[4096].child.name, "d")
    assert_true(entries[4096].child.kind == ManifestKind.DIR)


def test_a_much_deeper_chain_is_refused_without_fetching_all_of_it() raises:
    var store = Store()
    var root = _chain(store, 6000, True)
    _assert_flatten_refused(
        root,
        store,
        "TREE_TOO_DEEP",
        "tree too deep: more than 4096 levels",
    )
    assert_true(store.total <= 4097)


def test_a_shared_subtree_met_deeper_is_refused_for_the_depth_it_has_there() raises:
    var store = Store()
    var tall = _chain(store, 4095, True)
    var beside = store.put(_manifest([_dir("x", tall)]))
    var fine = store.put(_manifest([_dir("a", tall)]))
    assert_equal(len(flatten(fine, store)), 4097)
    var root = store.put(_manifest([_dir("a", tall), _dir("b", beside)]))
    _assert_flatten_refused(
        root,
        store,
        "TREE_TOO_DEEP",
        "tree too deep: more than 4096 levels",
    )


def _wide(mut store: Store, bottom_files: Int) -> TreeDigest:
    """Three manifests of 256 children each: the root holds 256 times the
    middle one, which holds 256 times the leaf, which holds `bottom_files`
    files."""
    var files = List[String]()
    for i in range(bottom_files):
        files.append(_file(_pad3(i), 1))
    var leaf = store.put(_manifest(files))
    var middle_children = List[String]()
    for i in range(256):
        middle_children.append(_dir(_pad3(i), leaf))
    var middle = store.put(_manifest(middle_children))
    var root_children = List[String]()
    for i in range(256):
        root_children.append(_dir(_pad3(i), middle))
    return store.put(_manifest(root_children))


def test_256_cubed_entries_by_shared_subtrees_is_refused_too_large() raises:
    # 256 + 256^2 directories and 256^3 files below the root: 16843008 and
    # more, above 16777215, described by three manifests.
    var store = Store()
    var root = _wide(store, 256)
    _assert_flatten_refused(
        root,
        store,
        "TREE_TOO_LARGE",
        "tree too large: more than 16777215 entries",
    )
    assert_true(store.total <= 3)
    assert_true(store.count_of(root) <= 1)


def test_256_by_256_by_255_entries_is_still_over_the_limit_and_refused() raises:
    # 256 + 256^2 + 256^2 * 255 = 16777472 entries below the root, 257 more
    # than the limit.
    var store = Store()
    var root = _wide(store, 255)
    _assert_flatten_refused(
        root,
        store,
        "TREE_TOO_LARGE",
        "tree too large: more than 16777215 entries",
    )
    assert_true(store.total <= 3)


def test_a_tree_over_the_limit_by_one_extra_file_beside_shared_directories_is_refused() raises:
    # 4095 directories sharing one leaf of 4096 files make 2^24 - 1 entries;
    # one file beside them is the 2^24th.
    var store = Store()
    var names = List[String]()
    for i in range(4096):
        names.append(_file("n" + String(100000 + i), 1))
    var leaf = store.put(_manifest(names))
    var children = List[String]()
    for i in range(4095):
        children.append(_dir("d" + String(100000 + i), leaf))
    children.append(_file("z", 1))
    var root = store.put(_manifest(children))
    _assert_flatten_refused(
        root,
        store,
        "TREE_TOO_LARGE",
        "tree too large: more than 16777215 entries",
    )
    assert_true(store.total <= 2)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
