# =============================================================================
# komira_objectstore_conformance/defect_store.mojo -- a store broken in one
#   way at a time, so a test can show that each case finds its defect.
# =============================================================================
#
# `DefectStore[S]` passes every call to the `RefinedStore` it wraps, except
# where its one defect (`DEFECT_*`) changes the answer. With `DEFECT_NONE` it
# is the store it wraps. Each defect is described where it is declared below.
# The defects of the race case break their rule whatever order the racing
# writers run in, so a test of them is deterministic:
#
#   DEFECT_STORES_LOSER    the wrapped store's create decides the winner;
#                          each loser then writes its bytes, after the
#                          winner, so the last bytes written are a loser's.
#   DEFECT_RACY_CHECK      each create looks for the key, then waits until
#                          `RACE_WRITERS` creates have looked, then writes:
#                          every writer of the first race the store sees
#                          finds the key free (later creates no longer wait:
#                          a test of it runs the race case alone).
#   DEFECT_LOSERS_CONFLICT the wrapped store's create decides the winner;
#                          each loser is answered CONFLICT.
#
# Encapsulation: ZERO UnsafePointer in any signature; the state the clones
# share is an `ArcPointer`.
# =============================================================================

from std.memory import ArcPointer

from sync import SpinMutex

from objectstore.path import Path
from objectstore.refined_store import (
    ByteWindow,
    ChunkSink,
    ChunkSource,
    CompletedPart,
    ListCursor,
    ListPage,
    RefinedStore,
    UploadId,
    check_chunk_bytes,
    check_source_count,
    give_chunks,
    page_of,
    resolve_window,
    starts_with,
)
from objectstore.store import CloneableConditionalWriteStore, ConditionalWriteStore, ObjectStore
from objectstore.types import (
    CoalescePolicy,
    GetRange,
    ListResult,
    ObjectMeta,
    STORE_ERR_MALFORMED,
    StoreError,
    WritePrecondition,
)
from objectstore.user_metadata import PutOptions

from .bodies import Collect, PieceSource, same_bytes
from .cases_race import RACE_WRITERS


# The defects. The numbers are the suite's own (no wire or file holds them).
comptime DEFECT_NONE = UInt8(0)
"""No defect: the wrapped store."""
comptime DEFECT_OVERWRITES = UInt8(1)
"""A create-only `conditional_put` writes over a used key."""
comptime DEFECT_STREAM_OVERWRITES = UInt8(2)
"""A create-only `put_stream` writes over a used key."""
comptime DEFECT_PUT_FAILS = UInt8(3)
"""Every `conditional_put` fails (TRANSPORT)."""
comptime DEFECT_STORES_LOSER = UInt8(4)
"""A create refused for a used key writes its bytes all the same."""
comptime DEFECT_ACCEPTS_IDENTICAL = UInt8(5)
"""A create of the bytes a key holds succeeds and changes nothing."""
comptime DEFECT_RACY_CHECK = UInt8(6)
"""A create looks for the key and writes in a second step; the writers of
the first race all look before any writes."""
comptime DEFECT_LOSERS_CONFLICT = UInt8(7)
"""Not a defect for the race: a create of a used key is answered CONFLICT."""
comptime DEFECT_VANISHING_CONFLICT = UInt8(8)
"""Every create is answered CONFLICT and writes nothing."""
comptime DEFECT_KEEPS_FAILED_BODY = UInt8(9)
"""A streamed write whose body fails keeps what the body gave."""
comptime DEFECT_SWALLOWS_BODY_ERROR = UInt8(10)
"""A streamed write whose body fails raises an error of its own."""
comptime DEFECT_WRONG_ETAG = UInt8(11)
"""A write answers an etag that is not the object's."""
comptime DEFECT_CUTS_LAST_BYTE = UInt8(12)
"""A streamed read that reaches the end of the object loses its last byte."""
comptime DEFECT_FLIPS_BYTE = UInt8(13)
"""A streamed read gives the byte at offset 3 of the object changed."""
comptime DEFECT_PAST_END_EMPTY = UInt8(14)
"""A streamed read that starts past the end gives no bytes."""
comptime DEFECT_ABSENT_FORBIDDEN = UInt8(15)
"""A streamed read of an absent key is PERMISSION_DENIED."""
comptime DEFECT_LONG_HEAD = UInt8(16)
"""`head` gives one byte more than the object holds."""
comptime DEFECT_HEAD_FAILS = UInt8(17)
"""Every `head` fails (TRANSPORT)."""
comptime DEFECT_DELETE_ABSENT_FAILS = UInt8(18)
"""`delete` of an absent key is NOT_FOUND."""
comptime DEFECT_LISTS_DELETED = UInt8(19)
"""A deleted key stays in listings."""
comptime DEFECT_DROPS_NON_ASCII = UInt8(20)
"""Listings leave out keys that are not ASCII."""
comptime DEFECT_UNORDERED = UInt8(21)
"""A page gives its keys in reverse order."""
comptime DEFECT_IGNORES_MAX_KEYS = UInt8(22)
"""A page holds every key, whatever `max_keys` says."""
comptime DEFECT_NEVER_ENDS = UInt8(23)
"""Every page says there is another, starting where it started."""
comptime DEFECT_ACCEPTS_ZERO_MAX_KEYS = UInt8(24)
"""A page size below 1 is taken as a large one."""

comptime DEFECT_RANGE_WRONG = UInt8(25)
"""`get_range` gives the byte at offset 3 of the object changed."""
comptime DEFECT_HEAD_FINDS_ABSENT = UInt8(26)
"""`head` of an absent key answers an empty object."""
comptime DEFECT_LARGE_CHUNKS = UInt8(27)
"""A streamed read gives its whole window as one chunk, whatever
`chunk_bytes` says."""

comptime _ARRIVAL_BOUND = 1 << 40
"""How many looks a racy create takes at the count of creates before it
gives up: far more than the writers of a race need to arrive."""


struct _DefectState(Movable, Deinitable):
    """What every clone of one `DefectStore` shares: the creates that have
    looked for their key (`DEFECT_RACY_CHECK`) and the deleted objects
    (`DEFECT_LISTS_DELETED`)."""

    var lock: SpinMutex
    var arrivals: Int
    var ghosts: List[ObjectMeta]

    def __init__(out self):
        self.lock = SpinMutex()
        self.arrivals = 0
        self.ghosts = List[ObjectMeta]()


struct DefectStore[S: RefinedStore](
    CloneableConditionalWriteStore,
    ConditionalWriteStore,
    ObjectStore,
    RefinedStore,
    Movable,
    Deinitable,
):
    """The wrapped store with one defect (module header)."""

    var _inner: Self.S
    var _defect: UInt8
    var _state: ArcPointer[_DefectState]

    def __init__(out self, var inner: Self.S, defect: UInt8):
        """`inner` with `defect` (`DEFECT_NONE` for none)."""
        self._inner = inner^
        self._defect = defect
        self._state = ArcPointer[_DefectState](_DefectState())

    def __init__(out self, var inner: Self.S, defect: UInt8, var state: ArcPointer[_DefectState]):
        self._inner = inner^
        self._defect = defect
        self._state = state^

    def clone(self) -> Self:
        """A handle over a clone of the wrapped store, with the same defect
        and the same shared state."""
        return Self(self._inner.clone(), self._defect, self._state.copy())

    # ---- helpers ----

    def _has(self, d: UInt8) -> Bool:
        return self._defect == d

    def _held(self, path: Path) -> Optional[List[UInt8]]:
        """The bytes the wrapped store holds under `path`, if any."""
        try:
            return self._inner.get(path)
        except:
            return None

    def _arrive(self) raises:
        """Count this create as having looked, and wait until
        `RACE_WRITERS` creates have."""
        ref state = self._state[]
        state.lock.lock()
        state.arrivals += 1
        state.lock.unlock()
        for _ in range(_ARRIVAL_BOUND):
            state.lock.lock()
            var n = state.arrivals
            state.lock.unlock()
            if n >= RACE_WRITERS:
                return
        raise StoreError.transport("the racing writers never all looked (DefectStore)").to_error()

    def _answer(self, var meta: ObjectMeta) -> ObjectMeta:
        """What a write answers: `meta`, with another etag under
        `DEFECT_WRONG_ETAG`."""
        if self._has(DEFECT_WRONG_ETAG):
            meta.etag += "-not-the-object's"
        return meta^

    def _create(
        self,
        path: Path,
        bytes: List[UInt8],
        precond: WritePrecondition,
        streamed: Bool,
        opts: PutOptions = PutOptions(),
    ) raises -> ObjectMeta:
        """A create-form write of `bytes` with the create defects."""
        var key = path.raw()
        if self._has(DEFECT_VANISHING_CONFLICT):
            raise StoreError.conflict(key + ": the create raced (DefectStore)").to_error()
        if self._has(DEFECT_RACY_CHECK):
            if self._held(path):
                raise StoreError.already_exists(key + ": the key holds an object").to_error()
            self._arrive()
            return self._inner.put(path, bytes)
        if self._has(DEFECT_STREAM_OVERWRITES if streamed else DEFECT_OVERWRITES):
            return self._inner.put(path, bytes)
        try:
            return self._write(path, bytes, precond, streamed, opts)
        except e:
            if self._has(DEFECT_STORES_LOSER):
                _ = self._inner.put(path, bytes)
            elif self._has(DEFECT_LOSERS_CONFLICT):
                raise StoreError.conflict(key + ": the create raced (DefectStore)").to_error()
            elif self._has(DEFECT_ACCEPTS_IDENTICAL):
                var held = self._held(path)
                if held and same_bytes(held.value(), bytes):
                    return self._inner.head(path)
            raise e^

    def _write(
        self,
        path: Path,
        bytes: List[UInt8],
        precond: WritePrecondition,
        streamed: Bool,
        opts: PutOptions = PutOptions(),
    ) raises -> ObjectMeta:
        """The wrapped store's own write of `bytes`, a streamed one with the
        user metadata of `opts`."""
        if streamed:
            var source = PieceSource(bytes.copy(), len(bytes) + 1)
            return self._inner.put_stream(path, precond, len(bytes) + 1, source, opts)
        return self._inner.conditional_put(path, bytes, precond)

    # ---- ObjectStore ----

    def head(self, path: Path) raises -> ObjectMeta:
        if self._has(DEFECT_HEAD_FAILS):
            raise StoreError.transport("head failed on purpose (DefectStore)").to_error()
        if self._has(DEFECT_HEAD_FINDS_ABSENT) and not self._held(path):
            return ObjectMeta(path.raw(), Int64(0), String('"absent"'), Int64(-1), String(""))
        var meta = self._inner.head(path)
        if self._has(DEFECT_LONG_HEAD):
            meta.size += 1
        return meta^

    def list_with_delimiter(self, prefix: Path) raises -> ListResult:
        return self._inner.list_with_delimiter(prefix)

    def coalesce_policy(self) -> CoalescePolicy:
        return self._inner.coalesce_policy()

    # ---- ConditionalWriteStore ----

    def conditional_put(
        self, path: Path, bytes: List[UInt8], precond: WritePrecondition
    ) raises -> ObjectMeta:
        if self._has(DEFECT_PUT_FAILS):
            raise StoreError.transport("conditional_put failed on purpose (DefectStore)").to_error()
        if precond.is_create():
            return self._answer(self._create(path, bytes, precond, False))
        return self._answer(self._inner.conditional_put(path, bytes, precond))

    def compare_and_swap(
        self, path: Path, bytes: List[UInt8], expected_version: String
    ) raises -> ObjectMeta:
        return self._inner.compare_and_swap(path, bytes, expected_version)

    def put(self, path: Path, bytes: List[UInt8]) raises -> ObjectMeta:
        return self._inner.put(path, bytes)

    def get_range(self, path: Path, start: Int64, length: Int64) raises -> List[UInt8]:
        var bytes = self._inner.get_range(path, start, length)
        if self._has(DEFECT_RANGE_WRONG) and start <= Int64(3) and Int64(3) < start + Int64(len(bytes)):
            bytes[3 - Int(start)] ^= 0xFF
        return bytes^

    def get(self, path: Path) raises -> List[UInt8]:
        return self._inner.get(path)

    def delete(self, path: Path) raises -> None:
        var held = self._held(path)
        if not held and self._has(DEFECT_DELETE_ABSENT_FAILS):
            raise StoreError.not_found(
                String("delete of ") + path.raw() + ": no object (DefectStore)"
            ).to_error()
        if held and self._has(DEFECT_LISTS_DELETED):
            var meta = self._inner.head(path)
            ref state = self._state[]
            state.lock.lock()
            state.ghosts.append(meta^)
            state.lock.unlock()
        self._inner.delete(path)

    # ---- Refining verbs ----

    def get_stream[K: ChunkSink](
        self, path: Path, byte_range: Optional[GetRange], chunk_bytes: Int, mut sink: K
    ) raises -> ObjectMeta:
        if self._has(DEFECT_ABSENT_FORBIDDEN) and not self._held(path):
            raise StoreError.permission_denied(
                String("get_stream of ") + path.raw() + ": forbidden (DefectStore)"
            ).to_error()
        var read = Collect()
        var meta: ObjectMeta
        try:
            meta = self._inner.get_stream(path, byte_range, chunk_bytes, read)
        except e:
            if (
                self._has(DEFECT_PAST_END_EMPTY)
                and StoreError.kind_of(String(e)) == STORE_ERR_MALFORMED
            ):
                return self._inner.head(path)
            raise e^
        var window = resolve_window(byte_range, meta.size, path.raw())
        var bytes = read.bytes.copy()
        if self._has(DEFECT_FLIPS_BYTE) and window.start <= Int64(3) and Int64(3) < window.end:
            bytes[3 - Int(window.start)] ^= 0xFF
        if self._has(DEFECT_CUTS_LAST_BYTE) and window.end == meta.size and len(bytes) > 0:
            _ = bytes.pop()
        var chunk = max(len(bytes), 1) if self._has(DEFECT_LARGE_CHUNKS) else chunk_bytes
        give_chunks(bytes, ByteWindow(Int64(0), Int64(len(bytes))), chunk, sink)
        return meta^

    def put_stream[B: ChunkSource](
        self,
        path: Path,
        precond: WritePrecondition,
        chunk_bytes: Int,
        mut body: B,
        opts: PutOptions = PutOptions(),
    ) raises -> ObjectMeta:
        var verb = String("put_stream")
        check_chunk_bytes(chunk_bytes, verb)
        var buf = List[UInt8](length=chunk_bytes, fill=UInt8(0))
        var bytes = List[UInt8]()
        while True:
            var n: Int
            try:
                n = check_source_count(body.read_chunk(Span(buf)), chunk_bytes, verb)
            except e:
                if self._has(DEFECT_KEEPS_FAILED_BODY):
                    _ = self._inner.put(path, bytes)
                if self._has(DEFECT_SWALLOWS_BODY_ERROR):
                    raise StoreError.transport(
                        "put_stream: the body failed (DefectStore)"
                    ).to_error()
                raise e^
            if n == 0:
                break
            bytes.extend(Span(buf)[:n])
        if precond.is_create():
            return self._answer(self._create(path, bytes, precond, True, opts))
        return self._answer(self._write(path, bytes, precond, True, opts))

    def list_page(
        self, prefix: Path, start: Optional[ListCursor], max_keys: Int
    ) raises -> ListPage:
        var asked = max_keys
        if self._has(DEFECT_ACCEPTS_ZERO_MAX_KEYS) and asked < 1:
            asked = 1000
        var objects: List[ObjectMeta]
        var next: Optional[ListCursor]
        if self._has(DEFECT_LISTS_DELETED):
            var all = self._inner.list_with_delimiter(prefix).objects.copy()
            ref state = self._state[]
            state.lock.lock()
            for i in range(len(state.ghosts)):
                if starts_with(state.ghosts[i].location, prefix.raw()):
                    all.append(state.ghosts[i].copy())
            state.lock.unlock()
            var page = page_of(all, start, asked)
            objects = page.objects.copy()
            next = page.next.copy()
        else:
            var wide = 1000 if self._has(DEFECT_IGNORES_MAX_KEYS) else asked
            var page = self._inner.list_page(prefix, start, wide)
            objects = page.objects.copy()
            next = page.next.copy()
        if self._has(DEFECT_DROPS_NON_ASCII):
            var kept = List[ObjectMeta]()
            for i in range(len(objects)):
                var ascii = True
                for b in objects[i].location.as_bytes():
                    if b >= 0x80:
                        ascii = False
                if ascii:
                    kept.append(objects[i].copy())
            objects = kept^
        if self._has(DEFECT_UNORDERED):
            objects.reverse()
        if self._has(DEFECT_NEVER_ENDS):
            next = start.copy() if start else Optional(ListCursor(String("")))
        return ListPage(objects^, next^)

    def delete_if_match(self, path: Path, etag: String) raises:
        self._inner.delete_if_match(path, etag)

    def create_upload(self, path: Path, opts: PutOptions = PutOptions()) raises -> UploadId:
        return self._inner.create_upload(path, opts)

    def upload_part[B: ChunkSource](
        self, path: Path, upload: UploadId, number: Int, chunk_bytes: Int, mut body: B
    ) raises -> String:
        return self._inner.upload_part(path, upload, number, chunk_bytes, body)

    def complete_upload(
        self,
        path: Path,
        upload: UploadId,
        parts: List[CompletedPart],
        precond: WritePrecondition,
    ) raises -> ObjectMeta:
        return self._inner.complete_upload(path, upload, parts, precond)

    def abort_upload(self, path: Path, upload: UploadId) raises:
        self._inner.abort_upload(path, upload)

    def copy_object(self, source: Path, source_etag: String, dest: Path) raises -> ObjectMeta:
        return self._inner.copy_object(source, source_etag, dest)
