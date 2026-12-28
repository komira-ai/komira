# =============================================================================
# objectstore/fault_store.mojo — a wrapper that fails chosen calls, for tests
# =============================================================================
#
# `FaultStore[S]` passes every call to the `RefinedStore` it wraps, unless a
# test told it to fail that call: then the call raises the planned error
# (`StoreError.to_error()`) without reaching the wrapped store. It counts
# and logs every call, failed or not, by kind (store_ops.mojo) and key, so a
# test asserts what a component asked of its store.
#
#   fail_next(op, n)               the next n calls of kind `op` raise
#                                  TRANSPORT ("failed on purpose")
#   fail_next_with(op, error)      the next call of kind `op` raises `error`
#   fail_next_on(op, prefix, err)  the next call of kind `op` on a key that
#                                  starts with `prefix` raises `err`
#   set_down(True)                 every call raises TRANSPORT until
#                                  set_down(False)
#   calls(op), calls_on(op, key), call_log()
#
# Planned failures are used in the order they were planned: a call takes the
# first one of its kind whose prefix its key starts with (an empty prefix
# matches every key). A call takes its planned failure even while the store
# is down, and then raises the "down" error.
#
# `clone()` shares the plan and the counts (they are behind one `ArcPointer`,
# guarded by a `SpinMutex`), so the handles a component clones from it are
# failed and counted as one. This sits beside the slow and latency test
# stores; no production path builds it.
#
# Encapsulation: ZERO UnsafePointer in any signature; the shared plan is an
# `ArcPointer`, the sanctioned shared-ownership pointer.
# =============================================================================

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
    STORE_OP_SLOTS,
    STORE_OP_UPLOAD_PART,
    check_store_op,
    store_op_name,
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


@fieldwise_init
struct StoreCall(Copyable, Movable):
    """One call a wrapper saw: its kind and its key (the prefix of a list)."""

    var op: UInt8
    var key: String


@fieldwise_init
struct _FaultRule(Copyable, Movable):
    var op: UInt8
    var prefix: String
    var error: StoreError


struct _FaultPlan(Movable):
    var lock: SpinMutex
    var rules: List[_FaultRule]
    var down: Bool
    var counts: List[Int64]
    var log: List[StoreCall]

    def __init__(out self):
        self.lock = SpinMutex()
        self.rules = List[_FaultRule]()
        self.down = False
        self.counts = List[Int64](length=STORE_OP_SLOTS, fill=Int64(0))
        self.log = List[StoreCall]()


struct FaultStore[S: RefinedStore](
    CloneableConditionalWriteStore,
    ConditionalWriteStore,
    ObjectStore,
    RefinedStore,
    Movable,
    Deinitable,
):
    """Passes every call to the wrapped store unless it was told to fail it
    (module header)."""

    var _inner: Self.S
    var _plan: ArcPointer[_FaultPlan]

    def __init__(out self, var inner: Self.S):
        """A wrapper that passes everything through."""
        self._inner = inner^
        self._plan = ArcPointer[_FaultPlan](_FaultPlan())

    def __init__(out self, var inner: Self.S, var plan: ArcPointer[_FaultPlan]):
        self._inner = inner^
        self._plan = plan^

    def clone(self) -> Self:
        """A handle over a clone of the wrapped store, sharing the plan and
        the counts."""
        return Self(self._inner.clone(), self._plan.copy())

    def inner(ref self) -> ref [self._inner] Self.S:
        """The wrapped store, to set up or read state without being counted."""
        return self._inner

    # ---- The plan ----

    def fail_next(self, op: UInt8, count: Int) raises:
        """The next `count` calls of kind `op` raise TRANSPORT."""
        check_store_op(op)
        for _ in range(count):
            self._plan_rule(
                op,
                String(""),
                StoreError.transport(store_op_name(op) + " failed on purpose (FaultStore)"),
            )

    def fail_next_with(self, op: UInt8, error: StoreError) raises:
        """The next call of kind `op` raises `error`."""
        check_store_op(op)
        self._plan_rule(op, String(""), error)

    def fail_next_on(self, op: UInt8, key_prefix: String, error: StoreError) raises:
        """The next call of kind `op` on a key that starts with `key_prefix`
        raises `error`; other calls are not affected."""
        check_store_op(op)
        self._plan_rule(op, key_prefix, error)

    def set_down(self, down: Bool):
        """While `down`, every call raises TRANSPORT."""
        ref plan = self._plan[]
        plan.lock.lock()
        plan.down = down
        plan.lock.unlock()

    def calls(self, op: UInt8) raises -> Int64:
        """How many calls of kind `op` were made, the failed ones included."""
        check_store_op(op)
        ref plan = self._plan[]
        plan.lock.lock()
        var n = plan.counts[Int(op)]
        plan.lock.unlock()
        return n

    def calls_on(self, op: UInt8, key: String) raises -> Int64:
        """How many calls of kind `op` were made on exactly `key`, the
        failed ones included."""
        check_store_op(op)
        ref plan = self._plan[]
        plan.lock.lock()
        var n = Int64(0)
        for i in range(len(plan.log)):
            if plan.log[i].op == op and plan.log[i].key == key:
                n += 1
        plan.lock.unlock()
        return n

    def call_log(self) -> List[StoreCall]:
        """Every call made, the failed ones included, in the order made."""
        ref plan = self._plan[]
        plan.lock.lock()
        var out = plan.log.copy()
        plan.lock.unlock()
        return out^

    def _plan_rule(self, op: UInt8, prefix: String, error: StoreError):
        ref plan = self._plan[]
        plan.lock.lock()
        plan.rules.append(_FaultRule(op, prefix, error.copy()))
        plan.lock.unlock()

    def _enter(self, op: UInt8, key: String) raises:
        """Count and log the call; raise its planned failure, if any."""
        ref plan = self._plan[]
        plan.lock.lock()
        plan.counts[Int(op)] += 1
        plan.log.append(StoreCall(op, key))
        var fail = Optional[StoreError]()
        for i in range(len(plan.rules)):
            if plan.rules[i].op == op and starts_with(key, plan.rules[i].prefix):
                var rule = plan.rules.pop(i)
                fail = rule.error.copy()
                break
        if plan.down:
            fail = StoreError.transport(
                store_op_name(op) + " on " + key + ": the store is down (FaultStore)"
            )
        plan.lock.unlock()
        if fail:
            raise fail.value().to_error()

    # ---- ObjectStore ----

    def head(self, path: Path) raises -> ObjectMeta:
        self._enter(STORE_OP_HEAD, path.raw())
        return self._inner.head(path)

    def list_with_delimiter(self, prefix: Path) raises -> ListResult:
        self._enter(STORE_OP_LIST, prefix.raw())
        return self._inner.list_with_delimiter(prefix)

    def coalesce_policy(self) -> CoalescePolicy:
        return self._inner.coalesce_policy()

    # ---- ConditionalWriteStore ----

    def conditional_put(
        self, path: Path, bytes: List[UInt8], precond: WritePrecondition
    ) raises -> ObjectMeta:
        self._enter(STORE_OP_PUT, path.raw())
        return self._inner.conditional_put(path, bytes, precond)

    def compare_and_swap(
        self, path: Path, bytes: List[UInt8], expected_version: String
    ) raises -> ObjectMeta:
        self._enter(STORE_OP_PUT, path.raw())
        return self._inner.compare_and_swap(path, bytes, expected_version)

    def put(self, path: Path, bytes: List[UInt8]) raises -> ObjectMeta:
        self._enter(STORE_OP_PUT, path.raw())
        return self._inner.put(path, bytes)

    def get_range(self, path: Path, start: Int64, length: Int64) raises -> List[UInt8]:
        self._enter(STORE_OP_GET, path.raw())
        return self._inner.get_range(path, start, length)

    def get(self, path: Path) raises -> List[UInt8]:
        self._enter(STORE_OP_GET, path.raw())
        return self._inner.get(path)

    def delete(self, path: Path) raises -> None:
        self._enter(STORE_OP_DELETE, path.raw())
        self._inner.delete(path)

    # ---- Refining verbs ----

    def get_stream[K: ChunkSink](
        self, path: Path, byte_range: Optional[GetRange], chunk_bytes: Int, mut sink: K
    ) raises -> ObjectMeta:
        self._enter(STORE_OP_GET, path.raw())
        return self._inner.get_stream(path, byte_range, chunk_bytes, sink)

    def put_stream[B: ChunkSource](
        self,
        path: Path,
        precond: WritePrecondition,
        chunk_bytes: Int,
        mut body: B,
        opts: PutOptions = PutOptions(),
    ) raises -> ObjectMeta:
        self._enter(STORE_OP_PUT, path.raw())
        return self._inner.put_stream(path, precond, chunk_bytes, body, opts)

    def list_page(
        self, prefix: Path, start: Optional[ListCursor], max_keys: Int
    ) raises -> ListPage:
        self._enter(STORE_OP_LIST, prefix.raw())
        return self._inner.list_page(prefix, start, max_keys)

    def delete_if_match(self, path: Path, etag: String) raises:
        self._enter(STORE_OP_DELETE_IF_MATCH, path.raw())
        self._inner.delete_if_match(path, etag)

    def create_upload(self, path: Path, opts: PutOptions = PutOptions()) raises -> UploadId:
        self._enter(STORE_OP_CREATE_UPLOAD, path.raw())
        return self._inner.create_upload(path, opts)

    def upload_part[B: ChunkSource](
        self, path: Path, upload: UploadId, number: Int, chunk_bytes: Int, mut body: B
    ) raises -> String:
        self._enter(STORE_OP_UPLOAD_PART, path.raw())
        return self._inner.upload_part(path, upload, number, chunk_bytes, body)

    def complete_upload(
        self,
        path: Path,
        upload: UploadId,
        parts: List[CompletedPart],
        precond: WritePrecondition,
    ) raises -> ObjectMeta:
        self._enter(STORE_OP_COMPLETE_UPLOAD, path.raw())
        return self._inner.complete_upload(path, upload, parts, precond)

    def abort_upload(self, path: Path, upload: UploadId) raises:
        self._enter(STORE_OP_ABORT_UPLOAD, path.raw())
        self._inner.abort_upload(path, upload)

    def copy_object(self, source: Path, source_etag: String, dest: Path) raises -> ObjectMeta:
        self._enter(STORE_OP_COPY, dest.raw())
        return self._inner.copy_object(source, source_etag, dest)
