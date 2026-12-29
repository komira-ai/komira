# =============================================================================
# objectstore/refined_store.mojo — the refining traits of a full object store
# =============================================================================
#
# `ConditionalWriteStore` moves whole bodies as `List[UInt8]` and lists with
# one unpaged call. A store that serves objects of any size (an S3 front, a
# cache that fills from an upstream) needs more, and each extra verb is a
# trait of its own, so a conformer opts in to exactly the verbs it has
# (traits carry no default bodies, so adding a verb to an existing trait
# would break every conformer of it):
#
#   StreamingStore          get_stream / put_stream: the body as chunks of at
#                           most `chunk_bytes`, so a caller holds one chunk,
#                           not the object.
#   PagedListStore          list_page: a flat listing in pages, resumed by a
#                           cursor the store gave.
#   ConditionalDeleteStore  delete_if_match: delete only the object read.
#   MultipartStore          create_upload / upload_part / complete_upload /
#                           abort_upload.
#   CopyStore               copy_object: a copy made by the store itself.
#   RefinedStore            every one of the above, on a clone-shared store:
#                           the bound of the fault and gate test wrappers.
#
# THE OPTIONS. `put_stream` and `create_upload` take a `PutOptions` (types.mojo),
# defaulted to none, so a call that names none is the write it was. Its user
# metadata is kept with the object, and `head` answers it; a store that cannot
# keep it refuses a non-empty one with `NOT_IMPLEMENTED` before it writes
# anything. Its content type is sent by a store that sends one (S3's
# `Content-Type`); a store that has none takes it and keeps nothing.
#
# THE ERRORS. Every verb raises `StoreError(...).to_error()`, so its kind
# reads back with `StoreError.kind_of(String(e))`. The kinds each verb
# raises are in its docstring; `MALFORMED` is also raised for an argument
# the verb refuses before it reaches the store (a `chunk_bytes` or
# `max_keys` below 1, a part number outside 1..10000).
#
# Pointer discipline: ZERO UnsafePointer in any signature. Bodies cross the
# trait boundary as `Span`s with concrete origins, lent for one call.
# =============================================================================

from objectstore.path import Path
from objectstore.store import CloneableConditionalWriteStore, ConditionalWriteStore, ObjectStore
from objectstore.types import GetRange, ObjectMeta, StoreError, WritePrecondition
from objectstore.user_metadata import PutOptions


comptime MULTIPART_MAX_PARTS = 10000
"""The highest part number of a multipart upload (S3's limit)."""


# -----------------------------------------------------------------------------
# Bodies as chunks
# -----------------------------------------------------------------------------


trait ChunkSink:
    """Where a streamed read puts the bytes it reads, one chunk at a time."""

    def take_chunk[o: Origin](mut self, chunk: Span[UInt8, o]) raises:
        """Take the next `chunk` of the body, in order. The span is lent for
        this call only. Raising ends the read: the store stops and the read
        raises this error."""
        ...


trait ChunkSource:
    """Where a streamed write takes its body from, one chunk at a time."""

    def read_chunk[o: Origin[mut=True]](mut self, dst: Span[UInt8, o]) raises -> Int:
        """Write the next bytes of the body into the front of `dst` (at most
        `len(dst)`) and return how many; 0 means the body has ended. Raising
        ends the body with that error: the store keeps nothing of it and the
        write raises the same error (a checksum the source checks at its end
        refuses the body this way, with `StoreError.bad_digest`)."""
        ...


# -----------------------------------------------------------------------------
# The window a range selects of an object
# -----------------------------------------------------------------------------


@fieldwise_init
struct ByteWindow(Copyable, ImplicitlyCopyable, Movable):
    """The bytes `[start, end)` of an object that a read returns."""

    var start: Int64
    var end: Int64

    def length(self) -> Int64:
        return self.end - self.start


def resolve_window(byte_range: Optional[GetRange], size: Int64, key: String) raises -> ByteWindow:
    """The window `byte_range` selects of an object of `size` bytes, cut at
    its end.

    No range: the whole object. `bounded(start, end)`: `[start, end)`, cut at
    the end of the object. `offset(start)`: from `start` to the end.
    `suffix(n)`: the last `n` bytes, or all of a shorter object. A range that
    starts at the end gives no bytes; one that starts past it raises
    `MALFORMED` naming `key` (S3 answers it 416).
    """
    if not byte_range:
        return ByteWindow(Int64(0), size)
    var r = byte_range.value()
    if r.is_suffix():
        var n = r.suffix_n()
        if n > size:
            n = size
        return ByteWindow(size - n, size)
    var start = r.offset_start()
    if start > size:
        raise StoreError.malformed(
            String("read of ") + key + ": range starts at " + String(start)
            + ", past the end of the object (" + String(size) + " bytes)"
        ).to_error()
    var end = size
    if r.is_bounded() and r.bounded_end() < size:
        end = r.bounded_end()
    return ByteWindow(start, end)


def read_body[S: ChunkSource](chunk_bytes: Int, mut body: S, verb: String) raises -> List[UInt8]:
    """Read all of `body` through one buffer of `chunk_bytes`, for a store
    that holds its objects in memory anyway. The body's error is raised
    unchanged."""
    var buf = List[UInt8](length=chunk_bytes, fill=UInt8(0))
    var out = List[UInt8]()
    while True:
        var n = check_source_count(body.read_chunk(Span(buf)), chunk_bytes, verb)
        if n == 0:
            return out^
        out.extend(Span(buf)[:n])


def check_source_count(n: Int, cap: Int, verb: String) raises -> Int:
    """`n`, the count a `ChunkSource` returned for a span of `cap` bytes;
    a count below 0 or above `cap` is a broken source (`MALFORMED`)."""
    if n < 0 or n > cap:
        raise StoreError.malformed(
            verb + ": the body source returned " + String(n)
            + " bytes for a span of " + String(cap)
        ).to_error()
    return n


def give_chunks[K: ChunkSink](
    bytes: List[UInt8], window: ByteWindow, chunk_bytes: Int, mut sink: K
) raises:
    """Hand the bytes of `window` of `bytes` to `sink`, in order, in chunks
    of at most `chunk_bytes`."""
    var at = Int(window.start)
    var end = Int(window.end)
    while at < end:
        var stop = min(at + chunk_bytes, end)
        sink.take_chunk(Span(bytes)[at:stop])
        at = stop


def check_chunk_bytes(chunk_bytes: Int, verb: String) raises:
    """Refuse a chunk size below 1 (`MALFORMED`)."""
    if chunk_bytes < 1:
        raise StoreError.malformed(
            verb + ": chunk_bytes must be at least 1, got " + String(chunk_bytes)
        ).to_error()


# -----------------------------------------------------------------------------
# StreamingStore
# -----------------------------------------------------------------------------


trait StreamingStore(ConditionalWriteStore):
    """A store that reads and writes bodies as chunks."""

    def get_stream[K: ChunkSink](
        self,
        path: Path,
        byte_range: Optional[GetRange],
        chunk_bytes: Int,
        mut sink: K,
    ) raises -> ObjectMeta:
        """Give the bytes `byte_range` selects of the object (`resolve_window`; all
        of it for none) to `sink` in order, in chunks of at most
        `chunk_bytes`, and return the meta of the object they were read from
        (one object: never the etag of an object the key held before or
        after). The body is complete only when the call returns; a read that
        raises after some chunks gave less than was asked.

        Raises: `NOT_FOUND` if no object has the key; `MALFORMED` for a range
        that starts past the end, or `chunk_bytes` below 1; the sink's error.
        """
        ...

    def put_stream[S: ChunkSource](
        self,
        path: Path,
        precond: WritePrecondition,
        chunk_bytes: Int,
        mut body: S,
        opts: PutOptions = PutOptions(),
    ) raises -> ObjectMeta:
        """Write the object at `path` from `body`, read in chunks of at most
        `chunk_bytes`, with the user metadata of `opts` (and its content
        type, where the store sends one), and return its meta. The object appears under the key only after the body has ended
        without an error, and only if `precond` holds then; otherwise the key
        is left as it was and nothing of the body stays behind.

        `precond`: `none()` creates or replaces; a create form
        (`if_none_match_star()` / `if_none_match(etag)`) only creates;
        `if_match(etag)` only replaces the object with that etag.

        Raises: `ALREADY_EXISTS` for a create on a key that holds an object;
        `NOT_FOUND` for an `if_match` on a key with no object;
        `PRECONDITION` for an `if_match` on an object with another etag;
        `INVALID_KEY` for a key the store cannot hold; `MALFORMED` for
        `chunk_bytes` below 1; `NOT_IMPLEMENTED` for user metadata the store
        cannot keep; the body's error, unchanged.
        """
        ...


# -----------------------------------------------------------------------------
# PagedListStore
# -----------------------------------------------------------------------------


@fieldwise_init
struct ListCursor(Copyable, Movable):
    """Where a paged listing goes on: the cursor a page gave, handed back
    unchanged. A store that lists in key order puts the last key of the page
    in it; another store may put a token of its own. A caller reads nothing
    from it."""

    var token: String


@fieldwise_init
struct ListPage(Movable):
    """A page of `list_page`: its objects, and the cursor of the next page,
    empty only when the listing has ended."""

    var objects: List[ObjectMeta]
    var next: Optional[ListCursor]


trait PagedListStore(ObjectStore):
    """A store that lists every object under a prefix (no delimiter) in pages."""

    def list_page(
        self, prefix: Path, start: Optional[ListCursor], max_keys: Int
    ) raises -> ListPage:
        """At most `max_keys` objects whose key starts with `prefix`, from
        where `start` (the cursor of the page before; the beginning for none)
        says, and the cursor of the next page. Every object held all through
        a listing is on exactly one page. Only a page whose `next` is empty
        is the last.

        Raises: `MALFORMED` for `max_keys` below 1.
        """
        ...


# -----------------------------------------------------------------------------
# ConditionalDeleteStore
# -----------------------------------------------------------------------------


trait ConditionalDeleteStore(ConditionalWriteStore):
    """A store that deletes an object only if it still has the etag read."""

    def delete_if_match(self, path: Path, etag: String) raises:
        """Delete the object at `path` only if its etag is `etag`. The
        in-memory store checks and deletes in one step; the local store
        reads the etag, then deletes (the window of its If-Match write,
        local_fs_refined.mojo).

        Raises: `NOT_FOUND` if no object has the key; `PRECONDITION` if the
        object has another etag (it is left as it was).
        """
        ...


# -----------------------------------------------------------------------------
# MultipartStore
# -----------------------------------------------------------------------------


@fieldwise_init
struct UploadId(Copyable, Movable):
    """The id of an open multipart upload, as `create_upload` gave it. It
    names an upload of one key only."""

    var text: String


@fieldwise_init
struct CompletedPart(Copyable, Movable):
    """A part a completion names: its number and the etag `upload_part`
    gave it."""

    var number: Int
    var etag: String


trait MultipartStore(ConditionalWriteStore):
    """A store that writes an object as parts sent apart, then joined.

    The parts of an upload are kept apart from the objects: no listing,
    head or read finds them.
    """

    def create_upload(self, path: Path, opts: PutOptions = PutOptions()) raises -> UploadId:
        """Open an upload of the object `path` and return its id. The object
        its completion makes has the user metadata of `opts` (and its
        content type, where the store sends one).

        Raises: `INVALID_KEY` for a key the store cannot hold;
        `NOT_IMPLEMENTED` for user metadata the store cannot keep.
        """
        ...

    def upload_part[S: ChunkSource](
        self,
        path: Path,
        upload: UploadId,
        number: Int,
        chunk_bytes: Int,
        mut body: S,
    ) raises -> String:
        """Store part `number` of the upload from `body`, in place of a part
        of that number if there is one, and return the part's etag. A body
        that ends with an error stores nothing, and the part before (if
        any) stays.

        Raises: `NOT_FOUND` if `upload` is not an open upload of `path`;
        `MALFORMED` for a number outside 1..`MULTIPART_MAX_PARTS`, or
        `chunk_bytes` below 1; the body's error, unchanged.
        """
        ...

    def complete_upload(
        self,
        path: Path,
        upload: UploadId,
        parts: List[CompletedPart],
        precond: WritePrecondition,
    ) raises -> ObjectMeta:
        """Make the object `path` from the `parts` named, in that order, under
        `precond` (as `put_stream` reads it), and return its meta (the etag is
        the one `head` then gives the object). The upload and all its
        parts, named or not, are gone afterwards. Where `precond` does not
        hold, the upload stays open and the key as it was.

        Raises: `NOT_FOUND` if `upload` is not an open upload of `path`, or
        for an `if_match` on a key with no object; `INVALID_PART` if `parts`
        is empty, not in strictly ascending order of number, or names a part
        that was not uploaded or has another etag; `ALREADY_EXISTS` and
        `PRECONDITION` as for `put_stream`.
        """
        ...

    def abort_upload(self, path: Path, upload: UploadId) raises:
        """Drop the upload and every part it holds.

        Raises: `NOT_FOUND` if `upload` is not an open upload of `path`.
        """
        ...


def check_part_number(number: Int, key: String) raises:
    """Refuse a part number outside 1..`MULTIPART_MAX_PARTS` (`MALFORMED`)."""
    if number < 1 or number > MULTIPART_MAX_PARTS:
        raise StoreError.malformed(
            String("upload of ") + key + ": part number " + String(number)
            + " is outside 1.." + String(MULTIPART_MAX_PARTS)
        ).to_error()


def check_completed_order(parts: List[CompletedPart], key: String) raises:
    """Refuse an empty part list, or one not in strictly ascending order of
    number (`INVALID_PART`)."""
    if len(parts) == 0:
        raise StoreError.invalid_part(
            String("completion of ") + key + " names no part"
        ).to_error()
    for i in range(1, len(parts)):
        if parts[i].number <= parts[i - 1].number:
            raise StoreError.invalid_part(
                String("completion of ") + key + ": part " + String(parts[i].number)
                + " follows part " + String(parts[i - 1].number)
                + "; parts must be in ascending order of number"
            ).to_error()


# -----------------------------------------------------------------------------
# CopyStore
# -----------------------------------------------------------------------------


trait CopyStore(ConditionalWriteStore):
    """A store that copies one of its objects to another key itself, with no
    byte passing through the caller."""

    def copy_object(
        self, source: Path, source_etag: String, dest: Path
    ) raises -> ObjectMeta:
        """Copy the object at `source` to `dest`, replacing an object `dest`
        holds, and return the meta of the copy. The copy has the source's
        user metadata, as an S3 copy has. With a non-empty
        `source_etag` the copy is made only if the source has that etag.

        Raises: `NOT_FOUND` naming the source if it has no object;
        `PRECONDITION` if the source has another etag (nothing is written);
        `INVALID_KEY` for a `dest` the store cannot hold.
        """
        ...


# -----------------------------------------------------------------------------
# RefinedStore — every refining verb on a clone-shared store
# -----------------------------------------------------------------------------


trait RefinedStore(
    CloneableConditionalWriteStore,
    ConditionalDeleteStore,
    CopyStore,
    MultipartStore,
    PagedListStore,
    StreamingStore,
):
    """A clone-shared store with every refining verb: the bound the fault
    and gate wrappers (`fault_store.mojo`, `gate_store.mojo`) wrap, and what
    the in-memory and local stores conform to."""

    pass


# -----------------------------------------------------------------------------
# Shared helpers of the in-process conformers
# -----------------------------------------------------------------------------


def key_less(a: String, b: String) -> Bool:
    """True iff `a` sorts before `b` byte by byte (S3's listing order)."""
    var x = a.as_bytes()
    var y = b.as_bytes()
    var n = min(len(x), len(y))
    for i in range(n):
        if x[i] != y[i]:
            return x[i] < y[i]
    return len(x) < len(y)


def sort_by_key(mut metas: List[ObjectMeta]):
    """Sort `metas` by key, byte by byte (a merge sort: n log n compares)."""
    var n = len(metas)
    if n < 2:
        return
    var src = metas.copy()
    var dst = metas.copy()
    var width = 1
    while width < n:
        var lo = 0
        while lo < n:
            var mid = min(lo + width, n)
            var hi = min(lo + 2 * width, n)
            var i = lo
            var j = mid
            var k = lo
            while k < hi:
                if i < mid and (j >= hi or not key_less(src[j].location, src[i].location)):
                    dst[k] = src[i].copy()
                    i += 1
                else:
                    dst[k] = src[j].copy()
                    j += 1
                k += 1
            lo = hi
        src = dst.copy()
        width *= 2
    metas = src^


def page_of(
    mut metas: List[ObjectMeta], start: Optional[ListCursor], max_keys: Int
) raises -> ListPage:
    """The page of `metas` (every object under the prefix, in any order) a
    key-ordered store gives: sorted by key, after the key in `start`, at most
    `max_keys`, with a cursor naming the last key when an object is left."""
    if max_keys < 1:
        raise StoreError.malformed(
            String("list_page: max_keys must be at least 1, got ") + String(max_keys)
        ).to_error()
    sort_by_key(metas)
    var page = List[ObjectMeta]()
    var more = False
    for i in range(len(metas)):
        if start and not key_less(start.value().token, metas[i].location):
            continue
        if len(page) == max_keys:
            more = True
            break
        page.append(metas[i].copy())
    var next = Optional[ListCursor]()
    if more:
        next = ListCursor(page[len(page) - 1].location)
    return ListPage(page^, next^)


def starts_with(s: String, prefix: String) -> Bool:
    """True iff the bytes of `s` begin with the bytes of `prefix`."""
    var sb = s.as_bytes()
    var pb = prefix.as_bytes()
    if len(sb) < len(pb):
        return False
    for i in range(len(pb)):
        if sb[i] != pb[i]:
            return False
    return True
