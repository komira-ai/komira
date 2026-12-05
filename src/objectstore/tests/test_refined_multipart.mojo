# =============================================================================
# tests/test_refined_multipart.mojo
#   MultipartStore on the in-memory and the local store alike.
# =============================================================================
#
# Every case is generic over `S: RefinedStore` and runs once on a
# `SharedInMemoryConditionalStore` and once on a `LocalFsConditionalStore`
# under a fresh scratch root. Each case uses keys of its own.
# =============================================================================

from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns

from objectstore.local_fs_conditional_store import LocalFsConditionalStore
from objectstore.path import Path
from objectstore.refined_store import (
    ChunkSink,
    ChunkSource,
    CompletedPart,
    RefinedStore,
    UploadId,
)
from objectstore.shared_in_memory_conditional_store import SharedInMemoryConditionalStore
from objectstore.types import (
    STORE_ERR_ALREADY_EXISTS,
    STORE_ERR_INVALID_PART,
    STORE_ERR_MALFORMED,
    STORE_ERR_NOT_FOUND,
    STORE_ERR_PRECONDITION,
    StoreError,
    WritePrecondition,
)
from runtime_paths import test_tmpdir


struct Body(ChunkSource, Movable):
    """A body of `data`, 3 bytes per read; raises "part broke" once
    `fail_at` bytes were given (never for -1)."""

    var data: List[UInt8]
    var at: Int
    var fail_at: Int

    def __init__(out self, var data: List[UInt8]):
        self.data = data^
        self.at = 0
        self.fail_at = -1

    def read_chunk[o: Origin[mut=True]](mut self, dst: Span[UInt8, o]) raises -> Int:
        if self.fail_at >= 0 and self.at >= self.fail_at:
            raise Error("part broke")
        var n = min(3, min(len(dst), len(self.data) - self.at))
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


def bytes_of(n: Int, seed: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(n):
        out.append(UInt8((i * 5 + seed) % 241))
    return out^


def joined(a: List[UInt8], b: List[UInt8]) -> List[UInt8]:
    var out = a.copy()
    out.extend(Span(b))
    return out^


def kind(e: Error) -> Int:
    return Int(StoreError.kind_of(String(e)))


def read_all[S: RefinedStore](store: S, key: String) raises -> List[UInt8]:
    var sink = Collect()
    _ = store.get_stream(Path.parse(key), None, 4, sink)
    return sink.bytes.copy()


def part[S: RefinedStore](
    store: S, key: String, upload: UploadId, number: Int, var data: List[UInt8]
) raises -> String:
    var body = Body(data^)
    return store.upload_part(Path.parse(key), upload, number, 4, body)


def part_kind[S: RefinedStore](
    store: S, key: String, upload: UploadId, number: Int
) -> Int:
    try:
        _ = part(store, key, upload, number, bytes_of(2, 1))
    except e:
        return kind(e)
    return 0


def complete_kind[S: RefinedStore](
    store: S, key: String, upload: UploadId, parts: List[CompletedPart], precond: WritePrecondition
) -> Int:
    try:
        _ = store.complete_upload(Path.parse(key), upload, parts, precond)
    except e:
        return kind(e)
    return 0


def two(n1: Int, e1: String, n2: Int, e2: String) -> List[CompletedPart]:
    var out = List[CompletedPart]()
    out.append(CompletedPart(n1, e1))
    out.append(CompletedPart(n2, e2))
    return out^


def parts_join_in_order[S: RefinedStore](store: S) raises:
    """Parts sent out of order and one sent again join, in the order named,
    into one object; until then no listing, head or read sees it; once made
    its meta is what head gives, and the upload is gone."""
    var key = String("mp/a")
    var upload = store.create_upload(Path.parse(key))
    var p2 = bytes_of(5, 2)
    var e2 = part(store, key, upload, 2, p2.copy())
    _ = part(store, key, upload, 1, bytes_of(4, 9))
    var p1 = bytes_of(7, 1)
    var e1 = part(store, key, upload, 1, p1.copy())  # replaces the first part 1
    assert_equal(len(store.list_page(Path.parse("mp/"), None, 10).objects), 0)
    var absent = False
    try:
        _ = store.head(Path.parse(key))
    except:
        absent = True
    assert_true(absent, "a part is not an object")
    var meta = store.complete_upload(Path.parse(key), upload, two(1, e1, 2, e2), WritePrecondition.none())
    assert_true(read_all(store, key) == joined(p1, p2))
    assert_equal(meta.size, 12)
    assert_equal(meta.etag, store.head(Path.parse(key)).etag)
    assert_equal(len(store.list_page(Path.parse("mp/"), None, 10).objects), 1)
    var k = 0
    try:
        store.abort_upload(Path.parse(key), upload)
    except e:
        k = kind(e)
    assert_equal(k, Int(STORE_ERR_NOT_FOUND))
    assert_equal(part_kind(store, key, upload, 3), Int(STORE_ERR_NOT_FOUND))


def a_bad_completion_keeps_the_upload[S: RefinedStore](store: S) raises:
    """A completion naming no part, parts out of order, a part not sent or a
    part under another etag is INVALID_PART; the upload stays open and a
    right completion then succeeds."""
    var key = String("mp/b")
    var upload = store.create_upload(Path.parse(key))
    var p1 = bytes_of(3, 3)
    var p2 = bytes_of(4, 4)
    var e1 = part(store, key, upload, 1, p1.copy())
    var e2 = part(store, key, upload, 2, p2.copy())
    var none = WritePrecondition.none()
    assert_equal(complete_kind(store, key, upload, List[CompletedPart](), none), Int(STORE_ERR_INVALID_PART))
    assert_equal(complete_kind(store, key, upload, two(2, e2, 1, e1), none), Int(STORE_ERR_INVALID_PART))
    assert_equal(complete_kind(store, key, upload, two(1, e1, 1, e1), none), Int(STORE_ERR_INVALID_PART))
    assert_equal(complete_kind(store, key, upload, two(1, e1, 3, e2), none), Int(STORE_ERR_INVALID_PART))
    assert_equal(complete_kind(store, key, upload, two(1, e2, 2, e2), none), Int(STORE_ERR_INVALID_PART))
    _ = store.complete_upload(Path.parse(key), upload, two(1, e1, 2, e2), none)
    assert_true(read_all(store, key) == joined(p1, p2))


def completion_preconditions[S: RefinedStore](store: S) raises:
    """A create-only completion on a held key is ALREADY_EXISTS and a stale
    If-Match is PRECONDITION; each leaves the object and the upload as they
    were, and a matching If-Match then replaces the object."""
    var key = String("mp/c")
    var old = bytes_of(2, 7)
    _ = store.put(Path.parse(key), old)
    var old_etag = store.head(Path.parse(key)).etag
    var upload = store.create_upload(Path.parse(key))
    var data = bytes_of(6, 6)
    var e1 = part(store, key, upload, 1, data.copy())
    var named = List[CompletedPart]()
    named.append(CompletedPart(1, e1))
    assert_equal(
        complete_kind(store, key, upload, named, WritePrecondition.if_none_match_star()),
        Int(STORE_ERR_ALREADY_EXISTS),
    )
    assert_equal(
        complete_kind(store, key, upload, named, WritePrecondition.if_match(String('"stale"'))),
        Int(STORE_ERR_PRECONDITION),
    )
    assert_equal(
        complete_kind(store, String("mp/c-none"), store.create_upload(Path.parse("mp/c-none")), named,
            WritePrecondition.if_match(old_etag)),
        Int(STORE_ERR_INVALID_PART),  # that upload holds no part 1
    )
    assert_true(read_all(store, key) == old)
    _ = store.complete_upload(Path.parse(key), upload, named, WritePrecondition.if_match(old_etag))
    assert_true(read_all(store, key) == data)
    # An If-Match completion on a key with no object is NOT_FOUND.
    var fresh = String("mp/c-fresh")
    var u2 = store.create_upload(Path.parse(fresh))
    var e9 = part(store, fresh, u2, 1, bytes_of(1, 1))
    var one = List[CompletedPart]()
    one.append(CompletedPart(1, e9))
    assert_equal(
        complete_kind(store, fresh, u2, one, WritePrecondition.if_match(old_etag)),
        Int(STORE_ERR_NOT_FOUND),
    )


def uploads_belong_to_their_key[S: RefinedStore](store: S) raises:
    """An upload id used with another key, or one never made, is NOT_FOUND;
    part numbers outside 1..10000 are MALFORMED; a part whose body raises
    stores nothing and keeps the part before; an aborted upload is gone."""
    var key = String("mp/d")
    var upload = store.create_upload(Path.parse(key))
    var other = store.create_upload(Path.parse("mp/other"))
    assert_true(upload.text != other.text)
    assert_equal(part_kind(store, "mp/other", upload, 1), Int(STORE_ERR_NOT_FOUND))
    assert_equal(part_kind(store, key, UploadId(String("no-such-upload")), 1), Int(STORE_ERR_NOT_FOUND))
    assert_equal(part_kind(store, key, UploadId(String("../escape")), 1), Int(STORE_ERR_NOT_FOUND))
    assert_equal(part_kind(store, key, upload, 0), Int(STORE_ERR_MALFORMED))
    assert_equal(part_kind(store, key, upload, 10001), Int(STORE_ERR_MALFORMED))
    _ = part(store, key, upload, 10000, bytes_of(1, 1))
    var kept = bytes_of(5, 5)
    var e1 = part(store, key, upload, 1, kept.copy())
    var broken = Body(bytes_of(9, 9))
    broken.fail_at = 3
    var msg = String("")
    try:
        _ = store.upload_part(Path.parse(key), upload, 1, 4, broken)
    except e:
        msg = String(e)
    assert_equal(msg, String("part broke"))
    var named = List[CompletedPart]()
    named.append(CompletedPart(1, e1))
    _ = store.complete_upload(Path.parse(key), upload, named, WritePrecondition.none())
    assert_true(read_all(store, key) == kept)
    store.abort_upload(Path.parse("mp/other"), other)
    assert_equal(part_kind(store, "mp/other", other, 1), Int(STORE_ERR_NOT_FOUND))
    var k = 0
    try:
        store.abort_upload(Path.parse("mp/other"), other)
    except e:
        k = kind(e)
    assert_equal(k, Int(STORE_ERR_NOT_FOUND))


def run_all[S: RefinedStore](store: S) raises:
    parts_join_in_order(store)
    a_bad_completion_keeps_the_upload(store)
    completion_preconditions(store)
    uploads_belong_to_their_key(store)


def main() raises:
    run_all(SharedInMemoryConditionalStore())
    var root = test_tmpdir() + "/refined_multipart_" + String(UInt64(perf_counter_ns()))
    run_all(LocalFsConditionalStore(root^))
    print("[test_refined_multipart] PASS")
