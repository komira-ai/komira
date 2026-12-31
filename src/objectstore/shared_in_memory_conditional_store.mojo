# =============================================================================
# objectstore/shared_in_memory_conditional_store.mojo
#   A THREAD-SAFE, SHARED in-process `ConditionalWriteStore`
# =============================================================================
#
# A `ConditionalWriteStore` conformer whose state is SHARED across `clone()`s
# (one logical store, many handles) and protected by an atomic spinlock, so
# K real OS-thread writers can race the SAME manifest-append CAS lineage
# OFFLINE — characterizing the pure-CAS-loop contention distribution (412
# rate, p50/p99/p999, terminal-fail, livelock bound) WITHOUT a live object
# store. This is the offline twin of the live-MinIO C-4 gate: it exercises the
# IDENTICAL `CasManifestStore` append loop under genuine concurrency, isolating
# the CAS-manifest contention behavior from any backend transport.
#
# DIFFERENCE FROM `InMemoryConditionalStore`: that one is single-threaded and
# each value is independent (each test gets a fresh map). THIS one SHARES its
# map across clones via `ArcPointer[_SharedMap]`, so `store.clone()` handed to
# each writer thread reaches the SAME entries — that is what makes K threads
# actually contend on one manifest. The shared map is guarded by an
# `Atomic[int32]` spinlock (acquire/release around every map mutation/read).
#
# CONDITIONAL-WRITE SEMANTICS: identical to the single-threaded store —
# If-None-Match create-if-absent (412 on a lost slot), If-Match CAS,
# monotone-integer etags, 404 on missing. The spinlock makes each verb
# LINEARIZABLE, which is exactly the S3 conditional-write contract (S3
# linearizes conditional PUTs server-side; the spinlock models that).
#
# Encapsulation discipline:
#   * ZERO Pointer in any public signature.
#   * ZERO wildcard origins / `unsafe_from_address`.
#   * Shared state behind `ArcPointer` (the sanctioned shared-ownership
#     pointer — this is genuinely shared cross-thread
#     state, the canonical ArcPointer use, not a fork-join barrier nor a
#     List-element Copyable hack). The lock is an `Atomic`, not a wildcard.
# =============================================================================

from atomic_alias import AtomicI32
from std.memory import ArcPointer, OwnedPointer, Pointer
from std.memory.alloc import unsafe_alloc

from objectstore.path import Path
from objectstore.refined_store import (
    ChunkSink,
    ChunkSource,
    CompletedPart,
    ListCursor,
    ListPage,
    RefinedStore,
    UploadId,
    check_chunk_bytes,
    check_completed_order,
    check_part_number,
    give_chunks,
    page_of,
    read_body,
    resolve_window,
)
from objectstore.store import (
    CloneableConditionalWriteStore,
    ConditionalWriteStore,
    ObjectStore,
)
from objectstore.types import (
    CoalescePolicy,
    GetRange,
    ListResult,
    ObjectMeta,
    StoreError,
    WritePrecondition,
)
from objectstore.user_metadata import PutOptions, UserMetadata


@fieldwise_init
struct _SharedEntry(Movable, Copyable, Deinitable):
    """One object: its key, bytes, etag and the user metadata it was
    written with (none for a whole-body write)."""

    var key: String
    var bytes: List[UInt8]
    var etag: String
    var meta: UserMetadata


@fieldwise_init
struct _SharedPart(Movable, Copyable, Deinitable):
    """One stored part of an open multipart upload."""

    var number: Int
    var bytes: List[UInt8]
    var etag: String


@fieldwise_init
struct _SharedUpload(Movable, Copyable, Deinitable):
    """An open multipart upload: its id, its key, the user metadata its
    object is made with and the parts it holds. Kept apart from `entries`,
    so no listing, head or read finds a part."""

    var id: String
    var key: String
    var meta: UserMetadata
    var parts: List[_SharedPart]


struct _SharedMap(Movable, Deinitable):
    """The shared map + an atomic spinlock guarding it. One instance per
    logical store, shared across all clones via ArcPointer.

    The lock is `OwnedPointer[Atomic[int32]]` because `Atomic` is
    non-movable — it cannot be a direct field of a Movable struct (the
    async notify pattern). The heap slot is stable for the map's lifetime.

    OP COUNTERS (`n_get` / `n_head` / `n_put` / `n_get_range`): per-verb call
    tallies, shared across every clone (they live in this Arc-shared map). They
    let an OFFLINE test assert the EXACT object-store op count of a broker
    operation (the win of an op-elision is invisible on a single-MinIO rig —
    same latency, one fewer round-trip — but is exact + deterministic on this
    in-memory conformer). Mutated under the spinlock, alongside the verb's map
    access, so the count is linearizable with the verb itself."""

    var entries: List[_SharedEntry]
    var etag_counter: Int64
    var lock: OwnedPointer[AtomicI32]  # 0 = free, 1 = held
    var n_get: Int64
    var n_head: Int64
    var n_put: Int64
    var n_get_range: Int64
    var n_list: Int64
    # BYTE COUNTERS (`b_get` / `b_put`) — the payload volume that crossed the
    # store boundary, tallied under the SAME spinlock as the verb that moved it.
    #
    # Why bytes and not just ops: an op count alone cannot tell "we read 3 small
    # objects" from "we read the whole repository". A git host's closure walk
    # over the current refs issues one GET per object already in the repo, so its op count
    # AND its byte volume are both O(repo) — and only the byte figure is
    # comparable against the size of the push that triggered it. A GET-count
    # assertion catches the round-trip cost; a byte assertion catches the
    # bandwidth + resident-memory cost. The O(N)-vs-O(new) question needs both.
    #
    # `b_get` counts `get` + `get_range` response bytes; `b_put` counts
    # `conditional_put` (hence `put` / `compare_and_swap`) request bytes,
    # INCLUDING writes that then fail their precondition — a 412 still spent the
    # upload. Test-substrate-only, additive; zero production behavior.
    var b_get: Int64
    var b_put: Int64
    # ADAPTIVE INDEX SHARDING: a SECOND LIST tally that counts
    # ONLY LISTs whose prefix contains the `/_lineage/` shard-discovery segment.
    # The total `n_list` mixes the WAL-head + catalog-enumeration LISTs the
    # dual-tier LEAF issues with the ONE shard-DISCOVERY LIST; this counter
    # isolates the discovery LIST so a falsifier can assert the
    # ZERO-LIST steady state precisely (the 2nd+ read serves discovery from the
    # per-index cache). Test-substrate-only, additive; zero production behavior.
    var n_list_lineage: Int64
    # RTT SLEEP TALLY (`n_rtt_sleeps` / `rtt_slept_us`): the waits a
    # `SharedInMemoryLatencyStore` over this map asked for, in count and total
    # microseconds. A test asserts the requested round-trip from these, never
    # from elapsed time. Test-substrate-only, additive.
    var n_rtt_sleeps: Int64
    var rtt_slept_us: Int64
    # The open multipart uploads (`MultipartStore`), and the counter their
    # ids are drawn from.
    var uploads: List[_SharedUpload]
    var upload_counter: Int64

    def __init__(out self):
        self.entries = List[_SharedEntry]()
        self.etag_counter = Int64(0)
        var raw = unsafe_alloc[AtomicI32](1)
        raw[] = AtomicI32(Int32(0))
        self.lock = OwnedPointer[AtomicI32](
            unsafe_from_raw_pointer=raw
        )
        self.n_get = Int64(0)
        self.n_head = Int64(0)
        self.n_put = Int64(0)
        self.n_get_range = Int64(0)
        self.n_list = Int64(0)
        self.b_get = Int64(0)
        self.b_put = Int64(0)
        self.n_list_lineage = Int64(0)
        self.n_rtt_sleeps = Int64(0)
        self.rtt_slept_us = Int64(0)
        self.uploads = List[_SharedUpload]()
        self.upload_counter = Int64(0)


struct SharedInMemoryConditionalStore(
    CloneableConditionalWriteStore,
    ConditionalWriteStore,
    ObjectStore,
    RefinedStore,
    Movable,
    Deinitable,
):
    """THREAD-SAFE, clone-shared `ConditionalWriteStore` (offline C-4 twin).

    `clone()` shares the SAME `_map` (Arc) so K writer threads contend on one
    manifest. Every verb acquires the spinlock, mutates/reads the shared map,
    and releases — modelling S3's server-side linearization of conditional
    writes. Use for the offline K-thread CAS contention characterization.
    """

    var _map: ArcPointer[_SharedMap]

    def __init__(out self):
        self._map = ArcPointer[_SharedMap](_SharedMap())

    def __init__(out self, var map: ArcPointer[_SharedMap]):
        self._map = map^

    def clone(self) -> Self:
        """Return a handle SHARING the same underlying map (Arc copy). This
        is what makes K writer threads contend on ONE manifest."""
        return Self(map=self._map.copy())

    # ---- spinlock helpers (acquire/release around shared-map access) ----

    @always_inline
    def _acquire(self):
        # SAFETY (interior mut via Arc): the lock is an Atomic in the shared
        # _SharedMap; concurrent acquire from K threads is the whole point.
        # Spin on CAS 0→1. The critical sections are O(entries) and tiny, so
        # a spin (no futex) is fine for the offline characterization.
        ref m = self._map[]
        while True:
            var expected = Int32(0)
            if m.lock[].compare_exchange(expected, Int32(1)):
                return

    @always_inline
    def _release(self):
        ref m = self._map[]
        AtomicI32.store(
            Pointer(to=m.lock[]).unsafe_bitcast[Scalar[DType.int32]](), Int32(0)
        )

    def _find(self, key: String) -> Int:
        ref m = self._map[]
        for i in range(len(m.entries)):
            if m.entries[i].key == key:
                return i
        return -1

    def _next_etag(self) -> String:
        ref m = self._map[]
        m.etag_counter += Int64(1)
        return String('"') + String(m.etag_counter) + String('"')

    # ---- op-count accessors (offline op-elision assertions) ----
    # Read the per-verb call tallies (shared across every clone of this store).
    # Used by OFFLINE tests to assert the EXACT object-store op count of a
    # broker op — the only place the op-elision win is observable (a single
    # round-trip is identical wall-time on a single-MinIO rig; the op count is
    # exact + deterministic here). Each acquires the spinlock for a consistent
    # read (the verbs mutate these under the same lock).

    def n_get(self) -> Int64:
        self._acquire()
        var v = self._map[].n_get
        self._release()
        return v

    def n_head(self) -> Int64:
        self._acquire()
        var v = self._map[].n_head
        self._release()
        return v

    def n_put(self) -> Int64:
        self._acquire()
        var v = self._map[].n_put
        self._release()
        return v

    def n_get_range(self) -> Int64:
        self._acquire()
        var v = self._map[].n_get_range
        self._release()
        return v

    def n_list(self) -> Int64:
        """The LIST (`list_with_delimiter`) call tally — the round-trip the
        sub-lineage serve path's authoritative head reads + shard enumeration
        issue. Used by the SERVE-PERF op-elision proof: the cache removes the
        crash-fix's redundant `_base` + per-shard authoritative LISTs."""
        self._acquire()
        var v = self._map[].n_list
        self._release()
        return v

    def n_list_lineage(self) -> Int64:
        """The shard-DISCOVERY LIST tally — LISTs whose prefix contains the
        `/_lineage/` segment (adaptive-index-sharding read discovery). The
        discovery falsifier asserts this is EXACTLY 1 on the first read of a
        fresh 1-shard index and 0 on every subsequent unchanged read (served from
        the per-index discovery cache — the zero-overhead proof).
        Isolated from `n_list` (which also counts the LEAF's WAL-head + catalog
        LISTs). Shared across every clone."""
        self._acquire()
        var v = self._map[].n_list_lineage
        self._release()
        return v

    def b_get(self) -> Int64:
        """Total response BYTES returned by `get` + `get_range`. The read volume
        that crossed the store boundary — the figure that makes an O(repo) read
        distinguishable from an O(new-objects) one at a single repo size."""
        self._acquire()
        var v = self._map[].b_get
        self._release()
        return v

    def b_put(self) -> Int64:
        """Total request BYTES handed to `conditional_put` (hence `put` /
        `compare_and_swap`), INCLUDING writes whose precondition then failed — a
        412 still spent the upload."""
        self._acquire()
        var v = self._map[].b_put
        self._release()
        return v

    def n_rtt_sleeps(self) -> Int64:
        """How many RTT waits a `SharedInMemoryLatencyStore` over this map
        requested (see `note_rtt_sleep`)."""
        self._acquire()
        var v = self._map[].n_rtt_sleeps
        self._release()
        return v

    def rtt_slept_us(self) -> Int64:
        """The total microseconds those waits requested."""
        self._acquire()
        var v = self._map[].rtt_slept_us
        self._release()
        return v

    def note_rtt_sleep(self, us: Int64):
        """Record one RTT wait of `us` microseconds. Called by
        `SharedInMemoryLatencyStore` just before it sleeps."""
        self._acquire()
        ref m = self._map[]
        m.n_rtt_sleeps += Int64(1)
        m.rtt_slept_us += us
        self._release()

    def reset_op_counts(self):
        """Zero all op AND byte counters (so a test can isolate the ops of ONE
        subsequent operation from any setup/warm-up traffic)."""
        self._acquire()
        ref m = self._map[]
        m.n_get = Int64(0)
        m.n_head = Int64(0)
        m.n_put = Int64(0)
        m.n_get_range = Int64(0)
        m.n_list = Int64(0)
        m.b_get = Int64(0)
        m.b_put = Int64(0)
        m.n_list_lineage = Int64(0)
        m.n_rtt_sleeps = Int64(0)
        m.rtt_slept_us = Int64(0)
        self._release()

    # ---- ObjectStore base surface ----

    def head(self, path: Path) raises -> ObjectMeta:
        self._acquire()
        self._map[].n_head += Int64(1)
        var idx = self._find(path.raw())
        if idx < 0:
            self._release()
            raise Error(
                "SharedInMemoryConditionalStore.head: not_found (404) key="
                + path.raw()
            )
        ref e = self._map[].entries[idx]
        var out = ObjectMeta(
            e.key, Int64(len(e.bytes)), e.etag, Int64(-1), String(""), e.meta
        )
        self._release()
        return out^

    def list_with_delimiter(self, prefix: Path) raises -> ListResult:
        self._acquire()
        self._map[].n_list += Int64(1)
        var p = prefix.raw()
        # Isolate the shard-DISCOVERY LIST (the `/_lineage/` keyspace) from the
        # LEAF's WAL-head + catalog LISTs (adaptive index sharding).
        if p.find("/_lineage/").or_else(-1) >= 0:
            self._map[].n_list_lineage += Int64(1)
        var objects = List[ObjectMeta]()
        ref m = self._map[]
        for i in range(len(m.entries)):
            ref e = m.entries[i]
            if _starts_with(e.key, p):
                objects.append(
                    ObjectMeta(
                        e.key,
                        Int64(len(e.bytes)),
                        e.etag,
                        Int64(-1),
                        String(""),
                    )
                )
        self._release()
        return ListResult(objects^, List[String]())

    def coalesce_policy(self) -> CoalescePolicy:
        return CoalescePolicy.default()

    # ---- ConditionalWriteStore surface ----

    def conditional_put(
        self, path: Path, bytes: List[UInt8], precond: WritePrecondition
    ) raises -> ObjectMeta:
        self._acquire()
        self._map[].n_put += Int64(1)
        # Tallied BEFORE the precondition check on purpose: a 412 still spent the
        # upload bytes on the wire against a real backend.
        self._map[].b_put += Int64(len(bytes))
        var key = path.raw()
        var idx = self._find(key)
        var exists = idx >= 0
        if precond.is_create():
            if exists:
                self._release()
                raise Error(
                    "SharedInMemoryConditionalStore.conditional_put:"
                    " precondition (412) — key exists (If-None-Match): " + key
                )
        elif precond.is_if_match():
            if not exists:
                self._release()
                raise Error(
                    "SharedInMemoryConditionalStore.conditional_put:"
                    " precondition (412) — If-Match on absent key: " + key
                )
            if self._map[].entries[idx].etag != precond.etag:
                self._release()
                raise Error(
                    "SharedInMemoryConditionalStore.conditional_put:"
                    " precondition (412) — If-Match etag mismatch: " + key
                )
        var new_etag = self._next_etag()
        ref m = self._map[]
        if exists:
            m.entries[idx].bytes = bytes.copy()
            m.entries[idx].etag = new_etag
            m.entries[idx].meta = UserMetadata()
        else:
            m.entries.append(_SharedEntry(key, bytes.copy(), new_etag, UserMetadata()))
        var out = ObjectMeta(
            key, Int64(len(bytes)), new_etag^, Int64(-1), String("")
        )
        self._release()
        return out^

    def compare_and_swap(
        self, path: Path, bytes: List[UInt8], expected_version: String
    ) raises -> ObjectMeta:
        return self.conditional_put(
            path, bytes, WritePrecondition.if_match(expected_version)
        )

    def put(self, path: Path, bytes: List[UInt8]) raises -> ObjectMeta:
        return self.conditional_put(path, bytes, WritePrecondition.none())

    def get_range(
        self, path: Path, start: Int64, length: Int64
    ) raises -> List[UInt8]:
        if length <= Int64(0):
            return List[UInt8]()
        self._acquire()
        self._map[].n_get_range += Int64(1)
        var idx = self._find(path.raw())
        if idx < 0:
            self._release()
            raise Error(
                "SharedInMemoryConditionalStore.get_range: not_found (404)"
                " key=" + path.raw()
            )
        ref e = self._map[].entries[idx]
        var s = Int(start)
        var ln = Int(length)
        if s < 0 or s + ln > len(e.bytes):
            self._release()
            raise Error(
                "SharedInMemoryConditionalStore.get_range: out-of-range key="
                + path.raw()
            )
        var out = List[UInt8]()
        for i in range(s, s + ln):
            out.append(e.bytes[i])
        self._map[].b_get += Int64(len(out))
        self._release()
        return out^

    def get(self, path: Path) raises -> List[UInt8]:
        self._acquire()
        self._map[].n_get += Int64(1)
        var idx = self._find(path.raw())
        if idx < 0:
            self._release()
            raise Error(
                "SharedInMemoryConditionalStore.get: not_found (404) key="
                + path.raw()
            )
        var out = self._map[].entries[idx].bytes.copy()
        self._map[].b_get += Int64(len(out))
        self._release()
        return out^

    def delete(self, path: Path) raises -> None:
        self._acquire()
        var key = path.raw()
        var keep = List[_SharedEntry]()
        ref m = self._map[]
        for i in range(len(m.entries)):
            if m.entries[i].key != key:
                keep.append(m.entries[i].copy())
        m.entries = keep^
        self._release()

    # ---- Refining verbs (refined_store.mojo) ----
    # A body is read from its source BEFORE the lock is taken, and the bytes
    # of a read are handed to the sink AFTER it is released, so a source or a
    # sink that calls this store again never spins on its own lock. The
    # verbs count into the same tallies: a streamed read is a GET, a streamed
    # write a PUT, a page a LIST.

    def _write_refusal(
        self, idx: Int, precond: WritePrecondition, key: String, verb: String
    ) -> Optional[StoreError]:
        """Why `precond` refuses a write of `key` (entry `idx`, -1 if none),
        or nothing. The caller holds the lock."""
        if precond.is_create():
            if idx >= 0:
                return StoreError.already_exists(
                    verb + ": the key holds an object: " + key
                )
        elif precond.is_if_match():
            if idx < 0:
                return StoreError.not_found(
                    verb + ": If-Match on a key with no object: " + key
                )
            if self._map[].entries[idx].etag != precond.etag:
                return StoreError.precondition(
                    verb + ": If-Match etag mismatch: " + key
                )
        return None

    def _put_locked(
        self, idx: Int, key: String, var bytes: List[UInt8], meta: UserMetadata
    ) -> ObjectMeta:
        """Write `bytes` as the object `key` (entry `idx`, -1 if none) with
        the user metadata `meta`, under a fresh etag. The caller holds the
        lock."""
        var etag = self._next_etag()
        var size = Int64(len(bytes))
        ref m = self._map[]
        if idx >= 0:
            m.entries[idx].bytes = bytes^
            m.entries[idx].etag = etag
            m.entries[idx].meta = meta.copy()
        else:
            m.entries.append(_SharedEntry(key, bytes^, etag, meta.copy()))
        return ObjectMeta(key, size, etag^, Int64(-1), String(""))

    def _find_upload(self, key: String, id: String) -> Int:
        ref m = self._map[]
        for i in range(len(m.uploads)):
            if m.uploads[i].id == id and m.uploads[i].key == key:
                return i
        return -1

    def get_stream[K: ChunkSink](
        self,
        path: Path,
        byte_range: Optional[GetRange],
        chunk_bytes: Int,
        mut sink: K,
    ) raises -> ObjectMeta:
        var verb = String("SharedInMemoryConditionalStore.get_stream")
        check_chunk_bytes(chunk_bytes, verb)
        var key = path.raw()
        self._acquire()
        self._map[].n_get += Int64(1)
        var idx = self._find(key)
        if idx < 0:
            self._release()
            raise StoreError.not_found(verb + ": no object at " + key).to_error()
        var bytes = self._map[].entries[idx].bytes.copy()
        var etag = self._map[].entries[idx].etag
        self._release()
        var meta = ObjectMeta(key, Int64(len(bytes)), etag^, Int64(-1), String(""))
        var window = resolve_window(byte_range, meta.size, key)
        self._acquire()
        self._map[].b_get += window.length()
        self._release()
        give_chunks(bytes, window, chunk_bytes, sink)
        return meta^

    def put_stream[S: ChunkSource](
        self,
        path: Path,
        precond: WritePrecondition,
        chunk_bytes: Int,
        mut body: S,
        opts: PutOptions = PutOptions(),
    ) raises -> ObjectMeta:
        var verb = String("SharedInMemoryConditionalStore.put_stream")
        check_chunk_bytes(chunk_bytes, verb)
        var bytes = read_body(chunk_bytes, body, verb)
        var key = path.raw()
        self._acquire()
        self._map[].n_put += Int64(1)
        self._map[].b_put += Int64(len(bytes))
        var idx = self._find(key)
        var refusal = self._write_refusal(idx, precond, key, verb)
        if refusal:
            self._release()
            raise refusal.value().to_error()
        var meta = self._put_locked(idx, key, bytes^, opts.user_metadata)
        self._release()
        return meta^

    def list_page(
        self, prefix: Path, start: Optional[ListCursor], max_keys: Int
    ) raises -> ListPage:
        var p = prefix.raw()
        var metas = List[ObjectMeta]()
        self._acquire()
        self._map[].n_list += Int64(1)
        ref m = self._map[]
        for i in range(len(m.entries)):
            ref e = m.entries[i]
            if _starts_with(e.key, p):
                metas.append(
                    ObjectMeta(e.key, Int64(len(e.bytes)), e.etag, Int64(-1), String(""))
                )
        self._release()
        return page_of(metas, start, max_keys)

    def delete_if_match(self, path: Path, etag: String) raises:
        var verb = String("SharedInMemoryConditionalStore.delete_if_match")
        var key = path.raw()
        self._acquire()
        var idx = self._find(key)
        if idx < 0:
            self._release()
            raise StoreError.not_found(verb + ": no object at " + key).to_error()
        if self._map[].entries[idx].etag != etag:
            self._release()
            raise StoreError.precondition(
                verb + ": the object has another etag: " + key
            ).to_error()
        _ = self._map[].entries.pop(idx)
        self._release()

    def create_upload(self, path: Path, opts: PutOptions = PutOptions()) raises -> UploadId:
        self._acquire()
        ref m = self._map[]
        m.upload_counter += Int64(1)
        var id = String("upload-") + String(m.upload_counter)
        m.uploads.append(
            _SharedUpload(id, path.raw(), opts.user_metadata.copy(), List[_SharedPart]())
        )
        self._release()
        return UploadId(id^)

    def upload_part[S: ChunkSource](
        self,
        path: Path,
        upload: UploadId,
        number: Int,
        chunk_bytes: Int,
        mut body: S,
    ) raises -> String:
        var verb = String("SharedInMemoryConditionalStore.upload_part")
        var key = path.raw()
        check_part_number(number, key)
        check_chunk_bytes(chunk_bytes, verb)
        var bytes = read_body(chunk_bytes, body, verb)
        self._acquire()
        var u = self._find_upload(key, upload.text)
        if u < 0:
            self._release()
            raise StoreError.not_found(
                verb + ": no open upload " + upload.text + " of " + key
            ).to_error()
        var etag = self._next_etag()
        ref parts = self._map[].uploads[u].parts
        var at = -1
        for i in range(len(parts)):
            if parts[i].number == number:
                at = i
        if at >= 0:
            parts[at] = _SharedPart(number, bytes^, etag)
        else:
            parts.append(_SharedPart(number, bytes^, etag))
        self._release()
        return etag^

    def complete_upload(
        self,
        path: Path,
        upload: UploadId,
        parts: List[CompletedPart],
        precond: WritePrecondition,
    ) raises -> ObjectMeta:
        var verb = String("SharedInMemoryConditionalStore.complete_upload")
        var key = path.raw()
        check_completed_order(parts, key)
        self._acquire()
        var u = self._find_upload(key, upload.text)
        if u < 0:
            self._release()
            raise StoreError.not_found(
                verb + ": no open upload " + upload.text + " of " + key
            ).to_error()
        var body = List[UInt8]()
        for i in range(len(parts)):
            var found = False
            ref held = self._map[].uploads[u].parts
            for j in range(len(held)):
                if held[j].number == parts[i].number and held[j].etag == parts[i].etag:
                    body.extend(Span(held[j].bytes))
                    found = True
            if not found:
                self._release()
                raise StoreError.invalid_part(
                    verb + ": part " + String(parts[i].number) + " with etag "
                    + parts[i].etag + " was not uploaded to " + upload.text
                ).to_error()
        var idx = self._find(key)
        var refusal = self._write_refusal(idx, precond, key, verb)
        if refusal:
            self._release()
            raise refusal.value().to_error()
        self._map[].n_put += Int64(1)
        var upload_meta = self._map[].uploads[u].meta.copy()
        var meta = self._put_locked(idx, key, body^, upload_meta)
        _ = self._map[].uploads.pop(u)
        self._release()
        return meta^

    def abort_upload(self, path: Path, upload: UploadId) raises:
        var key = path.raw()
        self._acquire()
        var u = self._find_upload(key, upload.text)
        if u < 0:
            self._release()
            raise StoreError.not_found(
                "SharedInMemoryConditionalStore.abort_upload: no open upload "
                + upload.text + " of " + key
            ).to_error()
        _ = self._map[].uploads.pop(u)
        self._release()

    def copy_object(
        self, source: Path, source_etag: String, dest: Path
    ) raises -> ObjectMeta:
        var verb = String("SharedInMemoryConditionalStore.copy_object")
        var src = source.raw()
        self._acquire()
        var s = self._find(src)
        if s < 0:
            self._release()
            raise StoreError.not_found(verb + ": no source object at " + src).to_error()
        if source_etag.byte_length() > 0 and self._map[].entries[s].etag != source_etag:
            self._release()
            raise StoreError.precondition(
                verb + ": the source has another etag: " + src
            ).to_error()
        var bytes = self._map[].entries[s].bytes.copy()
        var source_meta = self._map[].entries[s].meta.copy()
        var d = self._find(dest.raw())
        self._map[].n_put += Int64(1)
        var meta = self._put_locked(d, dest.raw(), bytes^, source_meta)
        self._release()
        return meta^


@always_inline
def _starts_with(s: String, prefix: String) -> Bool:
    if prefix.byte_length() == 0:
        return True
    var sb = s.as_bytes()
    var pb = prefix.as_bytes()
    if len(sb) < len(pb):
        return False
    for i in range(len(pb)):
        if sb[i] != pb[i]:
            return False
    return True
