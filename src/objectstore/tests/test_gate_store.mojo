# =============================================================================
# tests/test_gate_store.mojo
#   GateStore parks the one call a gate takes until the test releases it.
# =============================================================================
#
# A race runs on two threads (`fork_join`): thread 1 is the actor, whose call
# the gate parks; thread 0 is the driver, which waits for the park, looks at
# the store while the call is held, and releases it. The actor writes how
# its call ended into a second store, read after the join. Nothing waits on
# time: the driver waits for the gate's own "parked" state.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from fork_join import ForkJoinBody, fork_join

from objectstore.fault_store import FaultStore
from objectstore.gate_store import GATE_POST, GATE_PRE, GateStore, StoreGate
from objectstore.path import Path
from objectstore.refined_store import ChunkSink, ChunkSource, CompletedPart, UploadId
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
)
from objectstore.types import (
    STORE_ERR_NOT_FOUND,
    STORE_ERR_PRECONDITION,
    STORE_ERR_TRANSPORT,
    StoreError,
    WritePrecondition,
)


comptime Gated = GateStore[SharedInMemoryConditionalStore]

# What the actor does.
comptime ACT_PUT = 1
comptime ACT_DELETE_IF_MATCH = 2

# What the driver does while the call is parked.
comptime DRIVE_RELEASE_PRE = 1  # the store has not seen the put; release
comptime DRIVE_FAIL_POST = 2  # the store did the put; its reply is lost
comptime DRIVE_REFUSE_PRE = 3  # refuse the call before the store sees it
comptime DRIVE_REPLACE_THEN_RELEASE = 4  # another writer replaces the object first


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


def bytes_of(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(text.as_bytes()))
    return out^


def text_of(b: List[UInt8]) -> String:
    return String(StringSlice(unsafe_from_utf8=Span(b)))


struct Race(ForkJoinBody):
    var store: Gated
    var gate: StoreGate
    var outcomes: SharedInMemoryConditionalStore
    var act: Int
    var drive: Int
    var etag: String

    def __init__(
        out self, var store: Gated, var gate: StoreGate, act: Int, drive: Int, etag: String
    ):
        self.store = store^
        self.gate = gate^
        self.outcomes = SharedInMemoryConditionalStore()
        self.act = act
        self.drive = drive
        self.etag = etag

    def run(self, tid: Int) raises:
        if tid == 1:
            self.actor()
        else:
            self.driver()

    def actor(self) raises:
        var how = String("ok")
        try:
            if self.act == ACT_PUT:
                var body = Body(bytes_of("new"))
                _ = self.store.put_stream(Path.parse("k"), WritePrecondition.none(), 2, body)
            else:
                self.store.delete_if_match(Path.parse("k"), self.etag)
        except e:
            how = String(e)
        _ = self.outcomes.put(Path.parse("outcome"), bytes_of(how))

    def driver(self) raises:
        self.gate.wait_parked()
        try:
            assert_true(self.gate.is_parked())
            var held = text_of(self.store.inner().get(Path.parse("k")))
            if self.drive == DRIVE_RELEASE_PRE:
                assert_equal(held, String("old"))  # the store has not seen the put
                assert_true(self.gate.release())
            elif self.drive == DRIVE_FAIL_POST:
                assert_equal(held, String("new"))  # the store did the put
                assert_true(self.gate.fail_post())
            elif self.drive == DRIVE_REFUSE_PRE:
                assert_true(self.gate.release_with(StoreError.precondition(String("refused by the test"))))
            else:
                _ = self.store.inner().put(Path.parse("k"), bytes_of("other"))
                assert_true(self.gate.release())
            assert_false(self.gate.is_parked())
            assert_false(self.gate.release())  # nothing is parked any more
        finally:
            _ = self.gate.release()  # never leave the actor parked


def race(act: Int, drive: Int, phase: UInt8) raises -> Tuple[String, String]:
    """Run one race over a store holding "old" at "k"; return how the
    actor's call ended and what "k" holds afterwards."""
    var store = Gated(SharedInMemoryConditionalStore())
    var meta = store.inner().put(Path.parse("k"), bytes_of("old"))
    var op = STORE_OP_PUT if act == ACT_PUT else STORE_OP_DELETE_IF_MATCH
    var gate = store.gate(op, String("k"), phase)
    var body = Race(store.clone(), gate^, act, drive, meta.etag)
    fork_join(body, 2)
    var how = text_of(body.outcomes.get(Path.parse("outcome")))
    var now = String("<none>")
    try:
        now = text_of(store.inner().get(Path.parse("k")))
    except:
        pass
    return (how^, now^)


def kind(text: String) -> Int:
    return Int(StoreError.kind_of(text))


def test_pre_gate_holds_the_call_before_the_store() raises:
    """At GATE_PRE the store has not seen the parked put; released, the put
    goes on with its own answer."""
    var r = race(ACT_PUT, DRIVE_RELEASE_PRE, GATE_PRE)
    assert_equal(r[0], String("ok"))
    assert_equal(r[1], String("new"))


def test_post_gate_loses_the_reply() raises:
    """At GATE_POST the store has done the put; fail_post makes the caller
    see TRANSPORT though the object was written."""
    var r = race(ACT_PUT, DRIVE_FAIL_POST, GATE_POST)
    assert_equal(kind(r[0]), Int(STORE_ERR_TRANSPORT))
    assert_equal(r[1], String("new"))


def test_refused_before_the_store() raises:
    """release_with at GATE_PRE raises the given error and the store never
    sees the call: the object stays."""
    var r = race(ACT_DELETE_IF_MATCH, DRIVE_REFUSE_PRE, GATE_PRE)
    assert_equal(r[0], String("StoreError[PRECONDITION] refused by the test status=412"))
    assert_equal(r[1], String("old"))


def test_a_write_between_read_and_delete() raises:
    """The race a conditional delete exists for: the actor read etag E and
    deletes if it still matches; another writer replaces the object while
    the delete is parked; released, the delete is PRECONDITION and the new
    object stays."""
    var r = race(ACT_DELETE_IF_MATCH, DRIVE_REPLACE_THEN_RELEASE, GATE_PRE)
    assert_equal(kind(r[0]), Int(STORE_ERR_PRECONDITION))
    assert_equal(r[1], String("other"))


def test_a_gate_takes_one_matching_call() raises:
    """A gate does not take a call of another kind, phase or key; once its
    call went on, later calls pass; a gate with no call answers False to a
    release; a bad phase or kind is refused."""
    var store = Gated(SharedInMemoryConditionalStore())
    var gate = store.gate(STORE_OP_GET, String("held/"), GATE_PRE)
    _ = store.put(Path.parse("free/a"), bytes_of("x"))  # another kind
    _ = store.get(Path.parse("free/a"))  # another key
    assert_false(gate.is_parked())
    assert_false(gate.release())
    assert_false(gate.release_with(StoreError.transport(String("x"))))
    var refused = String("")
    try:
        _ = store.gate(STORE_OP_GET, String(""), UInt8(3))
    except e:
        refused = String(e)
    assert_equal(refused, String("not a gate phase: 3"))
    refused = String("")
    try:
        _ = store.gate(UInt8(0), String(""), GATE_PRE)
    except e:
        refused = String(e)
    assert_equal(refused, String("not a store call kind: 0"))


def test_every_verb_passes_through() raises:
    """With no gate armed every verb reaches the wrapped store with its
    answer; over a store that is down, every verb raises its error through
    the wrapper (both sides of each verb's post hold)."""
    var store = Gated(SharedInMemoryConditionalStore())
    var k = Path.parse("k")
    var meta = store.conditional_put(k, bytes_of("abc"), WritePrecondition.if_none_match_star())
    meta = store.compare_and_swap(k, bytes_of("abc"), meta.etag)
    _ = store.put(Path.parse("p/one"), bytes_of("x"))
    assert_equal(store.head(k).size, 3)
    assert_equal(len(store.list_with_delimiter(Path.parse("p/")).objects), 1)
    assert_equal(store.coalesce_policy().max_concurrency, store.inner().coalesce_policy().max_concurrency)
    assert_equal(len(store.get_range(k, 0, 2)), 2)
    assert_equal(len(store.get(k)), 3)
    var sink = Collect()
    _ = store.get_stream(k, None, 2, sink)
    assert_equal(text_of(sink.bytes), String("abc"))
    var body = Body(bytes_of("defg"))
    meta = store.put_stream(k, WritePrecondition.none(), 2, body)
    assert_equal(len(store.list_page(Path.parse("p/"), None, 5).objects), 1)
    _ = store.copy_object(k, meta.etag, Path.parse("c"))
    var upload = store.create_upload(Path.parse("m"))
    var part = Body(bytes_of("hi"))
    var etag = store.upload_part(Path.parse("m"), upload, 1, 2, part)
    var named = List[CompletedPart]()
    named.append(CompletedPart(1, etag))
    _ = store.complete_upload(Path.parse("m"), upload, named, WritePrecondition.none())
    assert_equal(text_of(store.get(Path.parse("m"))), String("hi"))
    var gone = store.create_upload(Path.parse("m2"))
    store.abort_upload(Path.parse("m2"), gone)
    store.delete_if_match(Path.parse("c"), store.head(Path.parse("c")).etag)
    store.delete(k)
    assert_equal(store.inner().n_put(), 6)

    var faulty = FaultStore[SharedInMemoryConditionalStore](SharedInMemoryConditionalStore())
    faulty.set_down(True)
    var down = GateStore[FaultStore[SharedInMemoryConditionalStore]](faulty^)
    var failures = 0
    try:
        _ = down.head(k)
    except:
        failures += 1
    try:
        _ = down.list_with_delimiter(k)
    except:
        failures += 1
    try:
        _ = down.conditional_put(k, bytes_of("x"), WritePrecondition.none())
    except:
        failures += 1
    try:
        _ = down.get_range(k, 0, 1)
    except:
        failures += 1
    try:
        _ = down.get(k)
    except:
        failures += 1
    try:
        down.delete(k)
    except:
        failures += 1
    var s2 = Collect()
    try:
        _ = down.get_stream(k, None, 2, s2)
    except:
        failures += 1
    var b2 = Body(bytes_of("x"))
    try:
        _ = down.put_stream(k, WritePrecondition.none(), 2, b2)
    except:
        failures += 1
    try:
        _ = down.list_page(k, None, 1)
    except:
        failures += 1
    try:
        down.delete_if_match(k, String('"x"'))
    except:
        failures += 1
    try:
        _ = down.create_upload(k)
    except:
        failures += 1
    var b3 = Body(bytes_of("x"))
    try:
        _ = down.upload_part(k, UploadId(String("u")), 1, 2, b3)
    except:
        failures += 1
    try:
        _ = down.complete_upload(k, UploadId(String("u")), named, WritePrecondition.none())
    except:
        failures += 1
    try:
        down.abort_upload(k, UploadId(String("u")))
    except:
        failures += 1
    try:
        _ = down.copy_object(k, String(""), Path.parse("c"))
    except:
        failures += 1
    assert_equal(failures, 15)
    assert_equal(down.inner().calls(STORE_OP_HEAD), 1)
    assert_equal(down.inner().calls(STORE_OP_COPY), 1)


def main() raises:
    test_pre_gate_holds_the_call_before_the_store()
    test_post_gate_loses_the_reply()
    test_refused_before_the_store()
    test_a_write_between_read_and_delete()
    test_a_gate_takes_one_matching_call()
    test_every_verb_passes_through()
    print("[test_gate_store] PASS")
