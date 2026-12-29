# =============================================================================
# objectstore/gate_store.mojo — a wrapper that parks a chosen call, for tests
# =============================================================================
#
# `GateStore[S]` passes every call to the `RefinedStore` it wraps, except the
# one a `StoreGate` takes: that call parks on its thread until the test
# releases it, so a test can make two calls meet in one exact order (a write
# that lands between another's read and its delete, a reply lost after the
# store did the call).
#
#   var gate = store.gate(STORE_OP_PUT, "k", GATE_PRE)
#   ...another thread calls store.put_stream(...) on "k..."...
#   gate.wait_parked()        # returns once the gate took that call
#   ...the test does what must happen while it is parked...
#   _ = gate.release()        # the call goes on as if never held
#
# A gate takes the FIRST call of its kind (store_ops.mojo) on a key that
# starts with its prefix that reaches its phase, and no other call:
#
#   GATE_PRE   before the call reaches the wrapped store: the store has not
#              seen it.
#   GATE_POST  after the wrapped store answered (whether it succeeded or
#              raised): the store has done it, the caller has not been told.
#
# `release()` lets the call go on with its own answer; `release_with(error)`
# makes it raise `error` instead (at GATE_PRE the wrapped store never sees
# it; at GATE_POST it did the call and the caller is told it failed);
# `fail_post()` is `release_with` a TRANSPORT error. Each answers False, and
# does nothing, when no call is parked: none was taken yet, or it was
# released already.
#
# The parked thread waits on the gate's state, re-reading it under the
# wrapper's `SpinMutex` with a short `usleep` between reads; nothing here
# measures time, so a test never depends on how long anything takes. A test
# makes one wrapper per actor of a race (each over a clone of one store), so
# a gate holds only that actor's call; `clone()` of a wrapper shares its
# gates.
#
# Encapsulation: ZERO UnsafePointer in any signature; the gates are behind one
# `ArcPointer`, the sanctioned shared-ownership pointer.
# =============================================================================

from std.ffi import external_call
from std.memory import ArcPointer

from sync import SpinMutex

from objectstore.path import Path
from objectstore.refined_store import (
    ChunkSink,
    ChunkSource,
    CompletedPart,
    ListCursor,
    ListPage,
    RefinedStore,
    UploadId,
    starts_with,
)
from objectstore.store import CloneableConditionalWriteStore, ConditionalWriteStore, ObjectStore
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
    check_store_op,
)
from objectstore.types import (
    CoalescePolicy,
    GetRange,
    ListResult,
    ObjectMeta,
    StoreError,
    WritePrecondition,
)
from objectstore.user_metadata import PutOptions


comptime GATE_PRE = UInt8(1)
comptime GATE_POST = UInt8(2)

comptime _WAITING = 0  # no call taken yet
comptime _PARKED = 1  # a call is parked, not yet released
comptime _PASS = 2  # released with its own answer
comptime _FAIL = 3  # released with `error` in place of its answer
comptime _DONE = 4  # the released call has gone on

comptime _POLL_US = UInt32(100)


@fieldwise_init
struct _GateSlot(Copyable, Movable):
    var op: UInt8
    var prefix: String
    var phase: UInt8
    var state: Int
    var error: StoreError


struct _GateHub(Movable):
    var lock: SpinMutex
    var slots: List[_GateSlot]

    def __init__(out self):
        self.lock = SpinMutex()
        self.slots = List[_GateSlot]()


def _pause():
    """Yield the thread between two reads of a gate's state."""
    # FFI-BOUNDARY: libc usleep(3), a synchronous call that takes one
    # integer and returns one; no pointer crosses and nothing is owned or
    # freed on either side.
    _ = external_call["usleep", Int32](_POLL_US)


struct StoreGate(Movable):
    """The test's hold on one call (module header)."""

    var _hub: ArcPointer[_GateHub]
    var _index: Int

    def __init__(out self, var hub: ArcPointer[_GateHub], index: Int):
        self._hub = hub^
        self._index = index

    def _state(self) -> Int:
        ref hub = self._hub[]
        hub.lock.lock()
        var s = hub.slots[self._index].state
        hub.lock.unlock()
        return s

    def is_parked(self) -> Bool:
        """True iff a call is parked here now."""
        return self._state() == _PARKED

    def wait_parked(self):
        """Return once the gate has taken its call (at once if it did
        already, even if the call was released since)."""
        while self._state() == _WAITING:
            _pause()

    def release(self) -> Bool:
        """Let the parked call go on with its own answer."""
        return self._release(_PASS, StoreError.transport(String("")))

    def release_with(self, error: StoreError) -> Bool:
        """Let the parked call go on, raising `error` in place of its answer."""
        return self._release(_FAIL, error)

    def fail_post(self) -> Bool:
        """`release_with` a TRANSPORT error: at GATE_POST, the answer of a call
        the store did and whose reply was lost."""
        return self.release_with(
            StoreError.transport(String("the call failed after the store did it, on purpose (GateStore)"))
        )

    def _release(self, how: Int, error: StoreError) -> Bool:
        ref hub = self._hub[]
        hub.lock.lock()
        var parked = hub.slots[self._index].state == _PARKED
        if parked:
            hub.slots[self._index].error = error.copy()
            hub.slots[self._index].state = how
        hub.lock.unlock()
        return parked


struct GateStore[S: RefinedStore](
    CloneableConditionalWriteStore,
    ConditionalWriteStore,
    ObjectStore,
    RefinedStore,
    Movable,
    Deinitable,
):
    """Passes every call to the wrapped store except the ones a `StoreGate`
    takes, which park until the test releases them (module header)."""

    var _inner: Self.S
    var _hub: ArcPointer[_GateHub]

    def __init__(out self, var inner: Self.S):
        """A wrapper with no gate, which passes everything through."""
        self._inner = inner^
        self._hub = ArcPointer[_GateHub](_GateHub())

    def __init__(out self, var inner: Self.S, var hub: ArcPointer[_GateHub]):
        self._inner = inner^
        self._hub = hub^

    def clone(self) -> Self:
        """A handle over a clone of the wrapped store, sharing the gates."""
        return Self(self._inner.clone(), self._hub.copy())

    def inner(ref self) -> ref [self._inner] Self.S:
        """The wrapped store, to set up or read state without a gate."""
        return self._inner

    def gate(self, op: UInt8, key_prefix: String, phase: UInt8) raises -> StoreGate:
        """Hold the next call of kind `op` on a key that starts with
        `key_prefix` (for a list, the prefix listed; for a copy, the
        destination) at `phase` until the returned gate releases it. A call
        already under way that has not reached `phase` yet is held too."""
        check_store_op(op)
        if phase != GATE_PRE and phase != GATE_POST:
            raise Error("not a gate phase: " + String(Int(phase)))
        ref hub = self._hub[]
        hub.lock.lock()
        hub.slots.append(
            _GateSlot(op, key_prefix, phase, _WAITING, StoreError.transport(String("")))
        )
        var index = len(hub.slots) - 1
        hub.lock.unlock()
        return StoreGate(self._hub.copy(), index)

    def _hold(self, op: UInt8, key: String, phase: UInt8) raises:
        """Park the call at `phase` if a gate takes it; raise the error a
        release put in place of its answer."""
        ref hub = self._hub[]
        hub.lock.lock()
        var index = -1
        for i in range(len(hub.slots)):
            ref slot = hub.slots[i]
            if (
                slot.state == _WAITING
                and slot.op == op
                and slot.phase == phase
                and starts_with(key, slot.prefix)
            ):
                slot.state = _PARKED
                index = i
                break
        hub.lock.unlock()
        if index < 0:
            return
        while True:
            hub.lock.lock()
            var state = hub.slots[index].state
            var error = hub.slots[index].error.copy()
            if state != _PARKED:
                hub.slots[index].state = _DONE
            hub.lock.unlock()
            if state == _PASS:
                return
            if state == _FAIL:
                raise error.to_error()
            _pause()

    # ---- ObjectStore ----

    def head(self, path: Path) raises -> ObjectMeta:
        var key = path.raw()
        self._hold(STORE_OP_HEAD, key, GATE_PRE)
        var out: ObjectMeta
        try:
            out = self._inner.head(path)
        except e:
            self._hold(STORE_OP_HEAD, key, GATE_POST)
            raise e^
        self._hold(STORE_OP_HEAD, key, GATE_POST)
        return out^

    def list_with_delimiter(self, prefix: Path) raises -> ListResult:
        var key = prefix.raw()
        self._hold(STORE_OP_LIST, key, GATE_PRE)
        var out: ListResult
        try:
            out = self._inner.list_with_delimiter(prefix)
        except e:
            self._hold(STORE_OP_LIST, key, GATE_POST)
            raise e^
        self._hold(STORE_OP_LIST, key, GATE_POST)
        return out^

    def coalesce_policy(self) -> CoalescePolicy:
        return self._inner.coalesce_policy()

    # ---- ConditionalWriteStore ----

    def conditional_put(
        self, path: Path, bytes: List[UInt8], precond: WritePrecondition
    ) raises -> ObjectMeta:
        var key = path.raw()
        self._hold(STORE_OP_PUT, key, GATE_PRE)
        var out: ObjectMeta
        try:
            out = self._inner.conditional_put(path, bytes, precond)
        except e:
            self._hold(STORE_OP_PUT, key, GATE_POST)
            raise e^
        self._hold(STORE_OP_PUT, key, GATE_POST)
        return out^

    def compare_and_swap(
        self, path: Path, bytes: List[UInt8], expected_version: String
    ) raises -> ObjectMeta:
        return self.conditional_put(path, bytes, WritePrecondition.if_match(expected_version))

    def put(self, path: Path, bytes: List[UInt8]) raises -> ObjectMeta:
        return self.conditional_put(path, bytes, WritePrecondition.none())

    def get_range(self, path: Path, start: Int64, length: Int64) raises -> List[UInt8]:
        var key = path.raw()
        self._hold(STORE_OP_GET, key, GATE_PRE)
        var out: List[UInt8]
        try:
            out = self._inner.get_range(path, start, length)
        except e:
            self._hold(STORE_OP_GET, key, GATE_POST)
            raise e^
        self._hold(STORE_OP_GET, key, GATE_POST)
        return out^

    def get(self, path: Path) raises -> List[UInt8]:
        var key = path.raw()
        self._hold(STORE_OP_GET, key, GATE_PRE)
        var out: List[UInt8]
        try:
            out = self._inner.get(path)
        except e:
            self._hold(STORE_OP_GET, key, GATE_POST)
            raise e^
        self._hold(STORE_OP_GET, key, GATE_POST)
        return out^

    def delete(self, path: Path) raises -> None:
        var key = path.raw()
        self._hold(STORE_OP_DELETE, key, GATE_PRE)
        try:
            self._inner.delete(path)
        except e:
            self._hold(STORE_OP_DELETE, key, GATE_POST)
            raise e^
        self._hold(STORE_OP_DELETE, key, GATE_POST)

    # ---- Refining verbs ----

    def get_stream[K: ChunkSink](
        self, path: Path, byte_range: Optional[GetRange], chunk_bytes: Int, mut sink: K
    ) raises -> ObjectMeta:
        var key = path.raw()
        self._hold(STORE_OP_GET, key, GATE_PRE)
        var out: ObjectMeta
        try:
            out = self._inner.get_stream(path, byte_range, chunk_bytes, sink)
        except e:
            self._hold(STORE_OP_GET, key, GATE_POST)
            raise e^
        self._hold(STORE_OP_GET, key, GATE_POST)
        return out^

    def put_stream[B: ChunkSource](
        self,
        path: Path,
        precond: WritePrecondition,
        chunk_bytes: Int,
        mut body: B,
        opts: PutOptions = PutOptions(),
    ) raises -> ObjectMeta:
        var key = path.raw()
        self._hold(STORE_OP_PUT, key, GATE_PRE)
        var out: ObjectMeta
        try:
            out = self._inner.put_stream(path, precond, chunk_bytes, body, opts)
        except e:
            self._hold(STORE_OP_PUT, key, GATE_POST)
            raise e^
        self._hold(STORE_OP_PUT, key, GATE_POST)
        return out^

    def list_page(
        self, prefix: Path, start: Optional[ListCursor], max_keys: Int
    ) raises -> ListPage:
        var key = prefix.raw()
        self._hold(STORE_OP_LIST, key, GATE_PRE)
        var out: ListPage
        try:
            out = self._inner.list_page(prefix, start, max_keys)
        except e:
            self._hold(STORE_OP_LIST, key, GATE_POST)
            raise e^
        self._hold(STORE_OP_LIST, key, GATE_POST)
        return out^

    def delete_if_match(self, path: Path, etag: String) raises:
        var key = path.raw()
        self._hold(STORE_OP_DELETE_IF_MATCH, key, GATE_PRE)
        try:
            self._inner.delete_if_match(path, etag)
        except e:
            self._hold(STORE_OP_DELETE_IF_MATCH, key, GATE_POST)
            raise e^
        self._hold(STORE_OP_DELETE_IF_MATCH, key, GATE_POST)

    def create_upload(self, path: Path, opts: PutOptions = PutOptions()) raises -> UploadId:
        var key = path.raw()
        self._hold(STORE_OP_CREATE_UPLOAD, key, GATE_PRE)
        var out: UploadId
        try:
            out = self._inner.create_upload(path, opts)
        except e:
            self._hold(STORE_OP_CREATE_UPLOAD, key, GATE_POST)
            raise e^
        self._hold(STORE_OP_CREATE_UPLOAD, key, GATE_POST)
        return out^

    def upload_part[B: ChunkSource](
        self, path: Path, upload: UploadId, number: Int, chunk_bytes: Int, mut body: B
    ) raises -> String:
        var key = path.raw()
        self._hold(STORE_OP_UPLOAD_PART, key, GATE_PRE)
        var out: String
        try:
            out = self._inner.upload_part(path, upload, number, chunk_bytes, body)
        except e:
            self._hold(STORE_OP_UPLOAD_PART, key, GATE_POST)
            raise e^
        self._hold(STORE_OP_UPLOAD_PART, key, GATE_POST)
        return out^

    def complete_upload(
        self,
        path: Path,
        upload: UploadId,
        parts: List[CompletedPart],
        precond: WritePrecondition,
    ) raises -> ObjectMeta:
        var key = path.raw()
        self._hold(STORE_OP_COMPLETE_UPLOAD, key, GATE_PRE)
        var out: ObjectMeta
        try:
            out = self._inner.complete_upload(path, upload, parts, precond)
        except e:
            self._hold(STORE_OP_COMPLETE_UPLOAD, key, GATE_POST)
            raise e^
        self._hold(STORE_OP_COMPLETE_UPLOAD, key, GATE_POST)
        return out^

    def abort_upload(self, path: Path, upload: UploadId) raises:
        var key = path.raw()
        self._hold(STORE_OP_ABORT_UPLOAD, key, GATE_PRE)
        try:
            self._inner.abort_upload(path, upload)
        except e:
            self._hold(STORE_OP_ABORT_UPLOAD, key, GATE_POST)
            raise e^
        self._hold(STORE_OP_ABORT_UPLOAD, key, GATE_POST)

    def copy_object(self, source: Path, source_etag: String, dest: Path) raises -> ObjectMeta:
        var key = dest.raw()
        self._hold(STORE_OP_COPY, key, GATE_PRE)
        var out: ObjectMeta
        try:
            out = self._inner.copy_object(source, source_etag, dest)
        except e:
            self._hold(STORE_OP_COPY, key, GATE_POST)
            raise e^
        self._hold(STORE_OP_COPY, key, GATE_POST)
        return out^
