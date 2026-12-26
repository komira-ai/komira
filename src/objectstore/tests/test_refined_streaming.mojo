# =============================================================================
# tests/test_refined_streaming.mojo
#   The refining traits' streamed get and put, paged listing, conditional
#   delete and copy, on the in-memory and the local store alike.
# =============================================================================
#
# Every case is generic over `S: RefinedStore` and runs once on a
# `SharedInMemoryConditionalStore` and once on a `LocalFsConditionalStore`
# under a fresh scratch root, so both conformers are held to one contract
# (refined_store.mojo's docstrings). Each case uses keys of its own.
# =============================================================================

from std.testing import assert_equal, assert_true
from std.time import perf_counter_ns

from objectstore.cas_manifest import is_not_found, is_precondition
from objectstore.local_fs_conditional_store import LocalFsConditionalStore
from objectstore.path import Path
from objectstore.refined_store import ChunkSink, ChunkSource, ListCursor, RefinedStore
from objectstore.shared_in_memory_conditional_store import SharedInMemoryConditionalStore
from objectstore.types import (
    GetRange,
    STORE_ERR_ALREADY_EXISTS,
    STORE_ERR_BAD_DIGEST,
    STORE_ERR_MALFORMED,
    STORE_ERR_NOT_FOUND,
    STORE_ERR_PRECONDITION,
    StoreError,
    WritePrecondition,
)
from runtime_paths import test_tmpdir


# ---- bodies and sinks -------------------------------------------------------


struct Body(ChunkSource, Movable):
    """A body of `data`, given `step` bytes per read; it raises `fail` once
    `fail_at` bytes were given (never for -1), and with `overclaim` it says
    it wrote one byte more than the span holds."""

    var data: List[UInt8]
    var at: Int
    var step: Int
    var fail_at: Int
    var fail: String
    var overclaim: Bool

    def __init__(out self, var data: List[UInt8], step: Int):
        self.data = data^
        self.at = 0
        self.step = step
        self.fail_at = -1
        self.fail = String("")
        self.overclaim = False

    def read_chunk[o: Origin[mut=True]](mut self, dst: Span[UInt8, o]) raises -> Int:
        if self.overclaim:
            return len(dst) + 1
        if self.fail_at >= 0 and self.at >= self.fail_at:
            raise Error(self.fail)
        var n = min(self.step, min(len(dst), len(self.data) - self.at))
        for i in range(n):
            dst[i] = self.data[self.at + i]
        self.at += n
        return n


struct Collect(ChunkSink, Movable):
    """Keeps every chunk; raises "sink refused" at chunk `fail_at`."""

    var bytes: List[UInt8]
    var chunks: Int
    var largest: Int
    var fail_at: Int

    def __init__(out self):
        self.bytes = List[UInt8]()
        self.chunks = 0
        self.largest = 0
        self.fail_at = -1

    def take_chunk[o: Origin](mut self, chunk: Span[UInt8, o]) raises:
        if self.chunks == self.fail_at:
            raise Error("sink refused")
        self.chunks += 1
        self.largest = max(self.largest, len(chunk))
        self.bytes.extend(chunk)


def bytes_of(n: Int, seed: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(n):
        out.append(UInt8((i * 7 + seed) % 251))
    return out^


def slice_of(b: List[UInt8], start: Int, end: Int) -> List[UInt8]:
    var out = List[UInt8]()
    for i in range(start, end):
        out.append(b[i])
    return out^


def kind(e: Error) -> Int:
    return Int(StoreError.kind_of(String(e)))


def read_all[S: RefinedStore](store: S, key: String, chunk: Int) raises -> List[UInt8]:
    var sink = Collect()
    _ = store.get_stream(Path.parse(key), None, chunk, sink)
    return sink.bytes.copy()


def put_all[S: RefinedStore](
    store: S, key: String, var data: List[UInt8], precond: WritePrecondition
) raises -> String:
    var body = Body(data^, 5)
    return store.put_stream(Path.parse(key), precond, 4, body).etag


def put_kind[S: RefinedStore](
    store: S, key: String, var data: List[UInt8], precond: WritePrecondition
) -> Int:
    try:
        _ = put_all(store, key, data^, precond)
    except e:
        return kind(e)
    return 0


def get_kind[S: RefinedStore](store: S, key: String, byte_range: Optional[GetRange], chunk: Int) -> Int:
    var sink = Collect()
    try:
        _ = store.get_stream(Path.parse(key), byte_range, chunk, sink)
    except e:
        return kind(e)
    return 0


# ---- streamed put and get ---------------------------------------------------


def roundtrip_in_chunks[S: RefinedStore](store: S) raises:
    """A streamed put and a streamed get move the body in chunks of at most
    `chunk_bytes`, the bytes come back whole and in order, and the meta of
    both is the meta `head` gives."""
    var data = bytes_of(23, 1)
    var body = Body(data.copy(), 3)
    var put_meta = store.put_stream(Path.parse("rt/a"), WritePrecondition.none(), 4, body)
    assert_equal(put_meta.size, 23)
    var sink = Collect()
    var got_meta = store.get_stream(Path.parse("rt/a"), None, 5, sink)
    assert_true(sink.bytes == data)
    assert_equal(sink.chunks, 5)  # 23 bytes in chunks of at most 5
    assert_true(sink.largest <= 5)
    var head = store.head(Path.parse("rt/a"))
    assert_equal(got_meta.etag, head.etag)
    assert_equal(put_meta.etag, head.etag)
    assert_equal(got_meta.size, 23)
    assert_true(store.get(Path.parse("rt/a")) == data)  # the old verb reads it too
    # An empty body is an empty object.
    var empty = Body(List[UInt8](), 3)
    assert_equal(store.put_stream(Path.parse("rt/empty"), WritePrecondition.none(), 4, empty).size, 0)
    assert_equal(len(read_all(store, "rt/empty", 4)), 0)


def ranges_resolve_against_size[S: RefinedStore](store: S) raises:
    """Bounded ranges are cut at the end, an offset runs to the end, a suffix
    longer than the object is the object, a range starting at the end is
    empty and one past it is MALFORMED."""
    var data = bytes_of(10, 2)
    _ = put_all(store, "rg/a", data.copy(), WritePrecondition.none())
    var ranges = List[Optional[GetRange]]()
    var starts = List[Int]()
    var ends = List[Int]()
    ranges.append(GetRange.bounded(2, 7))
    starts.append(2)
    ends.append(7)
    ranges.append(GetRange.bounded(6, 99))
    starts.append(6)
    ends.append(10)
    ranges.append(GetRange.offset(3))
    starts.append(3)
    ends.append(10)
    ranges.append(GetRange.suffix(4))
    starts.append(6)
    ends.append(10)
    ranges.append(GetRange.suffix(50))
    starts.append(0)
    ends.append(10)
    ranges.append(GetRange.offset(10))
    starts.append(10)
    ends.append(10)
    for i in range(len(ranges)):
        var sink = Collect()
        var meta = store.get_stream(Path.parse("rg/a"), ranges[i], 3, sink)
        assert_true(sink.bytes == slice_of(data, starts[i], ends[i]), "case " + String(i))
        assert_true(sink.largest <= 3)
        assert_equal(meta.size, 10)  # the object's size, not the window's
    assert_equal(get_kind(store, "rg/a", GetRange.offset(11), 3), Int(STORE_ERR_MALFORMED))
    assert_equal(get_kind(store, "rg/a", GetRange.bounded(12, 20), 3), Int(STORE_ERR_MALFORMED))


def preconditions_of_a_streamed_put[S: RefinedStore](store: S) raises:
    """A create on a held key is ALREADY_EXISTS (not the conditional_put
    412) and leaves the object; If-Match on no object is NOT_FOUND, on
    another etag PRECONDITION; a matching If-Match and `none()` replace."""
    var first = bytes_of(6, 3)
    var etag = put_all(store, "pc/a", first.copy(), WritePrecondition.if_none_match_star())
    assert_equal(
        put_kind(store, "pc/a", bytes_of(2, 9), WritePrecondition.if_none_match_star()),
        Int(STORE_ERR_ALREADY_EXISTS),
    )
    assert_equal(
        put_kind(store, "pc/a", bytes_of(2, 9), WritePrecondition.if_none_match(String('"x"'))),
        Int(STORE_ERR_ALREADY_EXISTS),
    )
    assert_true(read_all(store, "pc/a", 4) == first)
    assert_equal(
        put_kind(store, "pc/none", bytes_of(2, 9), WritePrecondition.if_match(etag)),
        Int(STORE_ERR_NOT_FOUND),
    )
    assert_equal(
        put_kind(store, "pc/a", bytes_of(2, 9), WritePrecondition.if_match(String('"stale"'))),
        Int(STORE_ERR_PRECONDITION),
    )
    assert_true(read_all(store, "pc/a", 4) == first)
    var second = bytes_of(4, 4)
    var etag2 = put_all(store, "pc/a", second.copy(), WritePrecondition.if_match(etag))
    assert_true(read_all(store, "pc/a", 4) == second)
    var third = bytes_of(3, 5)
    _ = put_all(store, "pc/a", third.copy(), WritePrecondition.none())
    assert_true(read_all(store, "pc/a", 4) == third)
    assert_true(etag2 != etag)
    # A create-only loss still reads as a lost conditional write to the CAS
    # readers (`status=412`), and a NOT_FOUND as absence.
    var lost = False
    try:
        _ = put_all(store, "pc/a", bytes_of(1, 1), WritePrecondition.if_none_match_star())
    except e:
        lost = is_precondition(String(e))
    assert_true(lost)
    var absent = False
    try:
        _ = read_all(store, "pc/missing", 4)
    except e:
        absent = is_not_found(String(e))
    assert_true(absent)


def failed_body_leaves_nothing[S: RefinedStore](store: S) raises:
    """A body that raises after some chunks raises that same error, creates
    no object, and leaves a replaced object as it was; a body ending in a
    BAD_DIGEST is refused with that kind; a source that claims more bytes
    than its span is MALFORMED."""
    var body = Body(bytes_of(20, 6), 4)
    body.fail_at = 8
    body.fail = String("the body broke")
    var msg = String("")
    try:
        _ = store.put_stream(Path.parse("fb/a"), WritePrecondition.none(), 4, body)
    except e:
        msg = String(e)
    assert_equal(msg, String("the body broke"))
    assert_equal(get_kind(store, "fb/a", None, 4), Int(STORE_ERR_NOT_FOUND))
    var kept = bytes_of(5, 7)
    _ = put_all(store, "fb/b", kept.copy(), WritePrecondition.none())
    var digest = Body(bytes_of(9, 8), 4)
    digest.fail_at = 9
    digest.fail = String(StoreError.bad_digest(String("the body of fb/b does not hash to its name")).to_error())
    var k = 0
    try:
        _ = store.put_stream(Path.parse("fb/b"), WritePrecondition.none(), 4, digest)
    except e:
        k = kind(e)
    assert_equal(k, Int(STORE_ERR_BAD_DIGEST))
    assert_true(read_all(store, "fb/b", 4) == kept)
    var liar = Body(bytes_of(3, 1), 1)
    liar.overclaim = True
    k = 0
    try:
        _ = store.put_stream(Path.parse("fb/c"), WritePrecondition.none(), 4, liar)
    except e:
        k = kind(e)
    assert_equal(k, Int(STORE_ERR_MALFORMED))
    assert_equal(get_kind(store, "fb/c", None, 4), Int(STORE_ERR_NOT_FOUND))


def bad_reads_and_chunk_sizes[S: RefinedStore](store: S) raises:
    """A read of no object is NOT_FOUND; a sink that raises stops the read
    with its error; a chunk size below 1 is MALFORMED for a get and a put."""
    assert_equal(get_kind(store, "br/missing", None, 4), Int(STORE_ERR_NOT_FOUND))
    _ = put_all(store, "br/a", bytes_of(12, 1), WritePrecondition.none())
    var sink = Collect()
    sink.fail_at = 1
    var msg = String("")
    try:
        _ = store.get_stream(Path.parse("br/a"), None, 4, sink)
    except e:
        msg = String(e)
    assert_equal(msg, String("sink refused"))
    assert_equal(sink.chunks, 1)
    assert_equal(get_kind(store, "br/a", None, 0), Int(STORE_ERR_MALFORMED))
    var body = Body(bytes_of(2, 1), 1)
    var k = 0
    try:
        _ = store.put_stream(Path.parse("br/b"), WritePrecondition.none(), 0, body)
    except e:
        k = kind(e)
    assert_equal(k, Int(STORE_ERR_MALFORMED))


# ---- paged listing ----------------------------------------------------------


def pages_cover_every_key_once[S: RefinedStore](store: S) raises:
    """Pages list every key under the prefix exactly once, in byte order,
    whatever order they were written in; only the last page has no cursor;
    a page that ends exactly at the last key has none; a key outside the
    prefix is never listed; max_keys below 1 is MALFORMED."""
    var keys = List[String]()
    keys.append("pg/d")
    keys.append("pg/a")
    keys.append("pg/e")
    keys.append("pg/c")
    keys.append("pg/b")
    for i in range(len(keys)):
        _ = put_all(store, keys[i], bytes_of(i + 1, i), WritePrecondition.none())
    _ = put_all(store, "pgx", bytes_of(1, 1), WritePrecondition.none())
    var seen = List[String]()
    var cursor = Optional[ListCursor]()
    var pages = 0
    while True:
        var page = store.list_page(Path.parse("pg/"), cursor, 2)
        pages += 1
        assert_true(len(page.objects) <= 2)
        for j in range(len(page.objects)):
            seen.append(page.objects[j].location)
            assert_equal(page.objects[j].etag, store.head(Path.parse(page.objects[j].location)).etag)
        if not page.next:
            break
        cursor = page.next.value().copy()
    assert_equal(pages, 3)
    assert_equal(len(seen), 5)
    assert_equal(seen[0], String("pg/a"))
    assert_equal(seen[4], String("pg/e"))
    for j in range(1, len(seen)):
        assert_true(seen[j - 1] < seen[j])
    var whole = store.list_page(Path.parse("pg/"), None, 5)
    assert_equal(len(whole.objects), 5)
    assert_true(not whole.next)
    assert_equal(whole.objects[1].size, 5)  # pg/b was written fifth
    var k = 0
    try:
        _ = store.list_page(Path.parse("pg/"), None, 0)
    except e:
        k = kind(e)
    assert_equal(k, Int(STORE_ERR_MALFORMED))
    assert_equal(len(store.list_page(Path.parse("nothing/"), None, 3).objects), 0)


# ---- conditional delete and copy --------------------------------------------


def delete_only_the_object_read[S: RefinedStore](store: S) raises:
    """delete_if_match removes the object with that etag; another etag is
    PRECONDITION and keeps it; no object is NOT_FOUND."""
    var etag = put_all(store, "dm/a", bytes_of(3, 1), WritePrecondition.none())
    var k = 0
    try:
        store.delete_if_match(Path.parse("dm/a"), String('"other"'))
    except e:
        k = kind(e)
    assert_equal(k, Int(STORE_ERR_PRECONDITION))
    assert_equal(len(read_all(store, "dm/a", 4)), 3)
    store.delete_if_match(Path.parse("dm/a"), etag)
    assert_equal(get_kind(store, "dm/a", None, 4), Int(STORE_ERR_NOT_FOUND))
    k = 0
    try:
        store.delete_if_match(Path.parse("dm/a"), etag)
    except e:
        k = kind(e)
    assert_equal(k, Int(STORE_ERR_NOT_FOUND))


def copy_checks_the_source[S: RefinedStore](store: S) raises:
    """copy_object writes the source's bytes under the destination, replacing
    what was there; with the source's etag it copies, with another it is
    PRECONDITION and writes nothing; no source is NOT_FOUND."""
    var data = bytes_of(9, 3)
    var etag = put_all(store, "cp/src", data.copy(), WritePrecondition.none())
    _ = put_all(store, "cp/dst", bytes_of(2, 2), WritePrecondition.none())
    var meta = store.copy_object(Path.parse("cp/src"), etag, Path.parse("cp/dst"))
    assert_equal(meta.size, 9)
    assert_true(read_all(store, "cp/dst", 4) == data)
    assert_equal(meta.etag, store.head(Path.parse("cp/dst")).etag)
    _ = store.copy_object(Path.parse("cp/src"), String(""), Path.parse("cp/any"))
    assert_true(read_all(store, "cp/any", 4) == data)
    var k = 0
    try:
        _ = store.copy_object(Path.parse("cp/src"), String('"old"'), Path.parse("cp/no"))
    except e:
        k = kind(e)
    assert_equal(k, Int(STORE_ERR_PRECONDITION))
    assert_equal(get_kind(store, "cp/no", None, 4), Int(STORE_ERR_NOT_FOUND))
    k = 0
    try:
        _ = store.copy_object(Path.parse("cp/missing"), String(""), Path.parse("cp/no"))
    except e:
        k = kind(e)
        assert_true(String(e).find("cp/missing").or_else(-1) >= 0, "the source is named")
    assert_equal(k, Int(STORE_ERR_NOT_FOUND))


def run_all[S: RefinedStore](store: S) raises:
    roundtrip_in_chunks(store)
    ranges_resolve_against_size(store)
    preconditions_of_a_streamed_put(store)
    failed_body_leaves_nothing(store)
    bad_reads_and_chunk_sizes(store)
    pages_cover_every_key_once(store)
    delete_only_the_object_read(store)
    copy_checks_the_source(store)


def main() raises:
    run_all(SharedInMemoryConditionalStore())
    var root = test_tmpdir() + "/refined_streaming_" + String(UInt64(perf_counter_ns()))
    run_all(LocalFsConditionalStore(root^))
    print("[test_refined_streaming] PASS")
