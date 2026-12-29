# =============================================================================
# tests/test_fault_store.mojo
#   FaultStore fails the calls it was told to, counts every call, and
#   otherwise passes each verb through to the store it wraps.
# =============================================================================

from std.testing import assert_equal, assert_true

from objectstore.fault_store import FaultStore
from objectstore.path import Path
from objectstore.refined_store import ChunkSink, ChunkSource, CompletedPart
from objectstore.shared_in_memory_conditional_store import SharedInMemoryConditionalStore
from objectstore.store_ops import (
    STORE_OP_ABORT_UPLOAD,
    STORE_OP_COMPLETE_UPLOAD,
    STORE_OP_COPY,
    STORE_OP_CREATE_UPLOAD,
    STORE_OP_DELETE,
    STORE_OP_DELETE_IF_MATCH,
    STORE_OP_GET,
    STORE_OP_HEAD,
    STORE_OP_LIST,
    STORE_OP_PUT,
    STORE_OP_UPLOAD_PART,
    store_op_name,
)
from objectstore.types import (
    GetRange,
    STORE_ERR_BAD_DIGEST,
    STORE_ERR_CONFLICT,
    STORE_ERR_TOO_LARGE,
    STORE_ERR_TRANSPORT,
    StoreError,
    WritePrecondition,
)


comptime Faulty = FaultStore[SharedInMemoryConditionalStore]


struct Body(ChunkSource, Movable):
    var data: List[UInt8]
    var at: Int

    def __init__(out self, var data: List[UInt8]):
        self.data = data^
        self.at = 0

    def read_chunk[o: Origin[mut=True]](mut self, dst: Span[UInt8, o]) raises -> Int:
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


def three() -> List[UInt8]:
    var out: List[UInt8] = [1, 2, 3]
    return out^


def put_kind(store: Faulty, key: String) -> Int:
    try:
        _ = store.put(Path.parse(key), three())
    except e:
        return Int(StoreError.kind_of(String(e)))
    return 0


def get_kind(store: Faulty, key: String) -> Int:
    try:
        _ = store.get(Path.parse(key))
    except e:
        return Int(StoreError.kind_of(String(e)))
    return 0


def delete_kind(store: Faulty, key: String) -> Int:
    try:
        store.delete(Path.parse(key))
    except e:
        return Int(StoreError.kind_of(String(e)))
    return 0


def test_planned_failures_never_reach_the_store() raises:
    """fail_next(op, 2) fails the next two calls of that kind with TRANSPORT,
    the third passes; the failed calls are counted but the wrapped store
    never saw them."""
    var store = Faulty(SharedInMemoryConditionalStore())
    store.fail_next(STORE_OP_PUT, 2)
    assert_equal(put_kind(store, "a"), Int(STORE_ERR_TRANSPORT))
    assert_equal(put_kind(store, "a"), Int(STORE_ERR_TRANSPORT))
    assert_equal(put_kind(store, "a"), 0)
    assert_equal(store.calls(STORE_OP_PUT), 3)
    assert_equal(store.inner().n_put(), 1)
    assert_equal(get_kind(store, "a"), 0)  # another kind is not affected


def test_chosen_error_and_key() raises:
    """fail_next_with raises the error given; fail_next_on fails only a key
    under its prefix; each is used once."""
    var store = Faulty(SharedInMemoryConditionalStore())
    _ = store.inner().put(Path.parse("tmp/x"), three())
    _ = store.inner().put(Path.parse("keep/x"), three())
    store.fail_next_with(STORE_OP_GET, StoreError.conflict(String("raced a delete")))
    assert_equal(get_kind(store, "keep/x"), Int(STORE_ERR_CONFLICT))
    assert_equal(get_kind(store, "keep/x"), 0)
    store.fail_next_on(STORE_OP_DELETE, String("tmp/"), StoreError.too_large(String("no")))
    assert_equal(delete_kind(store, "keep/x"), 0)
    assert_equal(delete_kind(store, "tmp/x"), Int(STORE_ERR_TOO_LARGE))
    assert_equal(delete_kind(store, "tmp/x"), 0)


def test_first_matching_plan_is_used() raises:
    """Plans are taken in the order made, by the first one whose kind and
    prefix match the call: a call outside an earlier plan's prefix takes a
    later plan, and the earlier one waits for its key."""
    var store = Faulty(SharedInMemoryConditionalStore())
    store.fail_next_on(STORE_OP_PUT, String("b/"), StoreError.bad_digest(String("b")))
    store.fail_next_with(STORE_OP_PUT, StoreError.conflict(String("any")))
    assert_equal(put_kind(store, "a/x"), Int(STORE_ERR_CONFLICT))
    assert_equal(put_kind(store, "a/x"), 0)
    assert_equal(put_kind(store, "b/x"), Int(STORE_ERR_BAD_DIGEST))
    assert_equal(put_kind(store, "b/x"), 0)


def test_down_fails_everything() raises:
    """While down, every kind raises TRANSPORT without reaching the store,
    and a call still uses up the failure planned for it; once up, calls
    pass again."""
    var store = Faulty(SharedInMemoryConditionalStore())
    _ = store.inner().put(Path.parse("k"), three())
    store.fail_next_with(STORE_OP_GET, StoreError.bad_digest(String("planned")))
    store.set_down(True)
    assert_equal(get_kind(store, "k"), Int(STORE_ERR_TRANSPORT))
    assert_equal(put_kind(store, "k2"), Int(STORE_ERR_TRANSPORT))
    assert_equal(delete_kind(store, "k"), Int(STORE_ERR_TRANSPORT))
    store.set_down(False)
    assert_equal(get_kind(store, "k"), 0)  # the planned failure was used up
    assert_equal(store.inner().n_put(), 1)


def test_every_verb_passes_through_and_is_counted() raises:
    """Each verb reaches the wrapped store with its answer, is counted under
    its kind and key, and the log holds the calls in order."""
    var store = Faulty(SharedInMemoryConditionalStore())
    var k = Path.parse("k")
    var meta = store.conditional_put(k, three(), WritePrecondition.if_none_match_star())
    meta = store.compare_and_swap(k, three(), meta.etag)
    _ = store.put(Path.parse("p/one"), three())
    assert_equal(store.head(k).size, 3)
    assert_equal(len(store.list_with_delimiter(Path.parse("p/")).objects), 1)
    assert_equal(store.coalesce_policy().max_concurrency, store.inner().coalesce_policy().max_concurrency)
    assert_equal(len(store.get_range(k, 1, 2)), 2)
    assert_equal(len(store.get(k)), 3)
    var sink = Collect()
    _ = store.get_stream(k, GetRange.suffix(1), 2, sink)
    assert_equal(len(sink.bytes), 1)
    var body = Body(three())
    meta = store.put_stream(k, WritePrecondition.none(), 2, body)
    assert_equal(len(store.list_page(Path.parse("p/"), None, 5).objects), 1)
    _ = store.copy_object(k, meta.etag, Path.parse("c"))
    var upload = store.create_upload(Path.parse("m"))
    var part = Body(three())
    var etag = store.upload_part(Path.parse("m"), upload, 1, 2, part)
    var named = List[CompletedPart]()
    named.append(CompletedPart(1, etag))
    _ = store.complete_upload(Path.parse("m"), upload, named, WritePrecondition.none())
    var gone = store.create_upload(Path.parse("m2"))
    store.abort_upload(Path.parse("m2"), gone)
    store.delete_if_match(Path.parse("c"), store.head(Path.parse("c")).etag)
    store.delete(k)
    assert_equal(store.calls(STORE_OP_PUT), 4)
    assert_equal(store.calls(STORE_OP_GET), 3)
    assert_equal(store.calls(STORE_OP_HEAD), 2)
    assert_equal(store.calls(STORE_OP_LIST), 2)
    assert_equal(store.calls(STORE_OP_COPY), 1)
    assert_equal(store.calls(STORE_OP_CREATE_UPLOAD), 2)
    assert_equal(store.calls(STORE_OP_UPLOAD_PART), 1)
    assert_equal(store.calls(STORE_OP_COMPLETE_UPLOAD), 1)
    assert_equal(store.calls(STORE_OP_ABORT_UPLOAD), 1)
    assert_equal(store.calls(STORE_OP_DELETE_IF_MATCH), 1)
    assert_equal(store.calls(STORE_OP_DELETE), 1)
    assert_equal(store.calls_on(STORE_OP_PUT, "k"), 3)
    assert_equal(store.calls_on(STORE_OP_COPY, "c"), 1)  # a copy is counted by its destination
    assert_equal(store.calls_on(STORE_OP_LIST, "p/"), 2)  # a list by its prefix
    var log = store.call_log()
    assert_equal(len(log), 19)
    assert_equal(Int(log[0].op), Int(STORE_OP_PUT))
    assert_equal(Int(log[3].op), Int(STORE_OP_HEAD))
    assert_equal(log[18].key, String("k"))
    assert_equal(Int(log[18].op), Int(STORE_OP_DELETE))


def test_clones_share_the_plan() raises:
    """A failure planned on one handle fails the call of a clone, and both
    count it."""
    var store = Faulty(SharedInMemoryConditionalStore())
    var other = store.clone()
    _ = store.put(Path.parse("k"), three())
    store.fail_next(STORE_OP_GET, 1)
    assert_equal(get_kind(other, "k"), Int(STORE_ERR_TRANSPORT))
    assert_equal(store.calls(STORE_OP_GET), 1)
    assert_equal(get_kind(other, "k"), 0)  # the clone reaches the same data


def test_kinds_are_checked() raises:
    """A value that is no kind is refused by name; every kind has a name of
    its own."""
    var store = Faulty(SharedInMemoryConditionalStore())
    var refused = String("")
    try:
        store.fail_next(UInt8(0), 1)
    except e:
        refused = String(e)
    assert_equal(refused, String("not a store call kind: 0"))
    refused = String("")
    try:
        _ = store.calls(UInt8(12))
    except e:
        refused = String(e)
    assert_equal(refused, String("not a store call kind: 12"))
    var names = List[String]()
    for op in range(1, 12):
        var name = store_op_name(UInt8(op))
        assert_true(name != "unknown")
        for j in range(len(names)):
            assert_true(names[j] != name)
        names.append(name)
    assert_equal(store_op_name(UInt8(99)), String("unknown"))


def main() raises:
    test_planned_failures_never_reach_the_store()
    test_chosen_error_and_key()
    test_first_matching_plan_is_used()
    test_down_fails_everything()
    test_every_verb_passes_through_and_is_counted()
    test_clones_share_the_plan()
    test_kinds_are_checked()
    print("[test_fault_store] PASS")
