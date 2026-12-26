# =============================================================================
# tests/test_local_fs_refined.mojo
#   What the refining verbs of LocalFsConditionalStore do on disk.
# =============================================================================
#
# The contract both stores keep is in test_refined_streaming.mojo and
# test_refined_multipart.mojo; this file holds what only the local store has:
# the file-name limit of a key, the staging and upload directories, the etag
# shared with the store's older verbs, a second handle on the same root, and
# I/O failures that must not read as a store answer.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true
from std.time import perf_counter_ns

from objectstore.local_fs_conditional_store import LocalFsConditionalStore, _list_dir_fnames
from objectstore.local_fs_file_read import _object_file_present
from objectstore.path import Path
from objectstore.refined_store import ChunkSink, ChunkSource, CompletedPart
from objectstore.types import (
    STORE_ERR_ALREADY_EXISTS,
    STORE_ERR_INVALID_KEY,
    STORE_ERR_NOT_FOUND,
    StoreError,
    WritePrecondition,
)
from runtime_paths import test_tmpdir


struct Body(ChunkSource, Movable):
    var data: List[UInt8]
    var at: Int
    var fail: Bool

    def __init__(out self, var data: List[UInt8]):
        self.data = data^
        self.at = 0
        self.fail = False

    def read_chunk[o: Origin[mut=True]](mut self, dst: Span[UInt8, o]) raises -> Int:
        if self.fail and self.at > 0:
            raise Error("body broke")
        var n = min(len(dst), len(self.data) - self.at)
        for i in range(n):
            dst[i] = self.data[self.at + i]
        self.at += n
        return n


struct Collect(ChunkSink, Movable):
    var bytes: List[UInt8]

    def __init__(out self):
        self.bytes = List[UInt8]()

    def take_chunk[o: Origin](mut self, chunk: Span[UInt8, o]) raises:
        self.bytes.extend(chunk)


def fresh_root(tag: String) raises -> String:
    return test_tmpdir() + "/local_fs_refined_" + tag + "_" + String(UInt64(perf_counter_ns()))


def bytes_of(n: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(n):
        out.append(UInt8(i % 200))
    return out^


def kind(e: Error) -> Int:
    return Int(StoreError.kind_of(String(e)))


def put_kind(store: LocalFsConditionalStore, key: String, precond: WritePrecondition) -> Int:
    var body = Body(bytes_of(5))
    try:
        _ = store.put_stream(Path.parse(key), precond, 2, body)
    except e:
        return kind(e)
    return 0


def get_error(store: LocalFsConditionalStore, key: String) -> String:
    var sink = Collect()
    try:
        _ = store.get_stream(Path.parse(key), None, 4, sink)
    except e:
        return String(e)
    return String("")


def test_key_length_limit() raises:
    """A key whose file name is 255 bytes is stored; at 256 a write
    (put_stream, create_upload, a copy's destination) is INVALID_KEY and a
    read or conditional delete is NOT_FOUND."""
    var store = LocalFsConditionalStore(fresh_root("keys"))
    var fits = String("a") * 255
    var over = String("a") * 256
    assert_equal(put_kind(store, fits, WritePrecondition.none()), 0)
    assert_equal(get_error(store, fits), String(""))
    assert_equal(put_kind(store, over, WritePrecondition.none()), Int(STORE_ERR_INVALID_KEY))
    # `/` is written `%2F`: 86 slashes take 258 bytes of file name.
    assert_equal(put_kind(store, String("a/") * 86, WritePrecondition.none()), Int(STORE_ERR_INVALID_KEY))
    var k = 0
    try:
        _ = store.create_upload(Path.parse(over))
    except e:
        k = kind(e)
    assert_equal(k, Int(STORE_ERR_INVALID_KEY))
    k = 0
    try:
        _ = store.copy_object(Path.parse(fits), String(""), Path.parse(over))
    except e:
        k = kind(e)
    assert_equal(k, Int(STORE_ERR_INVALID_KEY))
    assert_equal(Int(StoreError.kind_of(get_error(store, over))), Int(STORE_ERR_NOT_FOUND))
    k = 0
    try:
        store.delete_if_match(Path.parse(over), String('"x"'))
    except e:
        k = kind(e)
    assert_equal(k, Int(STORE_ERR_NOT_FOUND))
    k = 0
    try:
        _ = store.copy_object(Path.parse(over), String(""), Path.parse("dst"))
    except e:
        k = kind(e)
    assert_equal(k, Int(STORE_ERR_NOT_FOUND))


def test_nothing_is_left_behind() raises:
    """A failed body, a refused create and a finished write leave no file in
    `%staging`; a completed and an aborted upload leave no directory in
    `%uploads`; neither directory is ever listed as an object."""
    var root = fresh_root("staging")
    var store = LocalFsConditionalStore(root.copy())
    var broken = Body(bytes_of(9))
    broken.fail = True
    try:
        _ = store.put_stream(Path.parse("k"), WritePrecondition.none(), 2, broken)
    except:
        pass
    assert_equal(len(_list_dir_fnames(root + "/%staging")), 0)
    assert_equal(put_kind(store, "k", WritePrecondition.none()), 0)
    assert_equal(put_kind(store, "k", WritePrecondition.if_none_match_star()), Int(STORE_ERR_ALREADY_EXISTS))
    assert_equal(len(_list_dir_fnames(root + "/%staging")), 0)
    var done = store.create_upload(Path.parse("u1"))
    var dropped = store.create_upload(Path.parse("u2"))
    var p = Body(bytes_of(3))
    var etag = store.upload_part(Path.parse("u1"), done, 1, 2, p)
    var listed = store.list_with_delimiter(Path.parse(""))
    assert_equal(len(listed.objects), 1)  # only "k"
    assert_equal(len(store.list_page(Path.parse(""), None, 10).objects), 1)
    var named = List[CompletedPart]()
    named.append(CompletedPart(1, etag))
    _ = store.complete_upload(Path.parse("u1"), done, named, WritePrecondition.none())
    store.abort_upload(Path.parse("u2"), dropped)
    assert_false(_object_file_present(root + "/%uploads/" + done.text))
    assert_false(_object_file_present(root + "/%uploads/" + dropped.text))
    assert_equal(len(_list_dir_fnames(root + "/%staging")), 0)


def test_one_etag_for_every_verb() raises:
    """put_stream gives the same content etag as the older put of the same
    bytes, and a streamed read of either gives it too."""
    var store = LocalFsConditionalStore(fresh_root("etag"))
    var body = Body(bytes_of(40))
    var streamed = store.put_stream(Path.parse("s"), WritePrecondition.none(), 7, body)
    var plain = store.put(Path.parse("p"), bytes_of(40))
    assert_equal(streamed.etag, plain.etag)
    var sink = Collect()
    assert_equal(store.get_stream(Path.parse("p"), None, 3, sink).etag, plain.etag)
    assert_true(sink.bytes == bytes_of(40))
    # compare_and_swap of the old verbs takes the etag the new verbs gave.
    _ = store.compare_and_swap(Path.parse("s"), bytes_of(2), streamed.etag)


def test_a_second_handle_finishes_an_upload() raises:
    """An upload lives on disk: a store opened afresh on the same root (a
    restart) sends its next part and completes it."""
    var root = fresh_root("restart")
    var first = LocalFsConditionalStore(root.copy())
    var upload = first.create_upload(Path.parse("big"))
    var p1 = Body(bytes_of(6))
    var e1 = first.upload_part(Path.parse("big"), upload, 1, 4, p1)
    var second = LocalFsConditionalStore(root.copy())
    var p2 = Body(bytes_of(3))
    var e2 = second.upload_part(Path.parse("big"), upload, 2, 4, p2)
    var named = List[CompletedPart]()
    named.append(CompletedPart(1, e1))
    named.append(CompletedPart(2, e2))
    var meta = second.complete_upload(Path.parse("big"), upload, named, WritePrecondition.none())
    assert_equal(meta.size, 9)
    assert_equal(first.head(Path.parse("big")).etag, meta.etag)


def test_io_failures_are_not_store_answers() raises:
    """A directory where an object's file would be is an I/O error naming
    EISDIR on a read, a conditional delete and a replacing write, with no
    store kind (never NOT_FOUND); a create there is ALREADY_EXISTS; a store
    whose root does not exist lists nothing."""
    var root = fresh_root("eisdir")
    var store = LocalFsConditionalStore(root.copy())
    _ = LocalFsConditionalStore(root + "/d")  # the directory `<root>/d`
    var msg = get_error(store, "d")
    assert_true(msg.find("EISDIR").or_else(-1) >= 0, msg)
    assert_equal(Int(StoreError.kind_of(msg)), 0)
    msg = String("")
    try:
        store.delete_if_match(Path.parse("d"), String('"x"'))
    except e:
        msg = String(e)
    assert_true(msg.find("EISDIR").or_else(-1) >= 0, msg)
    assert_equal(Int(StoreError.kind_of(msg)), 0)
    var body = Body(bytes_of(2))
    msg = String("")
    try:
        _ = store.put_stream(Path.parse("d"), WritePrecondition.none(), 2, body)
    except e:
        msg = String(e)
    assert_true(msg.find("rename").or_else(-1) >= 0, msg)
    assert_equal(Int(StoreError.kind_of(msg)), 0)
    assert_equal(put_kind(store, "d", WritePrecondition.if_none_match_star()), Int(STORE_ERR_ALREADY_EXISTS))
    assert_equal(len(_list_dir_fnames(root + "/%staging")), 0)
    var missing = LocalFsConditionalStore(root + "/never-made", True)
    assert_equal(len(missing.list_page(Path.parse(""), None, 5).objects), 0)


def main() raises:
    test_key_length_limit()
    test_nothing_is_left_behind()
    test_one_etag_for_every_verb()
    test_a_second_handle_finishes_an_upload()
    test_io_failures_are_not_store_answers()
    print("[test_local_fs_refined] PASS")
