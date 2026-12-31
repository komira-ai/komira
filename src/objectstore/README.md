# objectstore

A vendor-neutral object-storage layer, with no network code of its own:

- `Path` (a normalized `/`-delimited key; leading and doubled slashes are
  folded, `.` and `..` segments are refused) and `parse` for object URIs
  (`s3://`, `gs://`, `az://`, `abfs://`, `file://`) into a scheme, an
  authority (bucket or account) and a path.
- The value types every backend shares: `ObjectMeta`, `GetRange` (bounded,
  offset or suffix), `RangeSet`, `ListResult`, `WritePrecondition`
  (create-if-absent, If-Match) and `StoreError`.
- The traits a backend conforms to: `ObjectStore` (head, delimiter listing),
  `ConditionalWriteStore` (put, get, ranged get, delete, conditional put and
  compare-and-swap by etag), and the async CAS seam.
- The refining traits, gathered in `RefinedStore`: `StreamingStore` (a get
  into a `ChunkSink` and a put from a `ChunkSource`, in chunks),
  `PagedListStore` (a flat listing in pages, resumed from a `ListCursor`),
  `ConditionalDeleteStore` (`delete_if_match`), `MultipartStore` (create,
  upload a part, complete, abort) and `CopyStore`. `StoreError` tells a
  create that lost (`ALREADY_EXISTS`) from a stale If-Match (`PRECONDITION`)
  and from a concurrent change (`CONFLICT`), and names `BAD_DIGEST`,
  `TOO_LARGE`, `INVALID_PART`, `INVALID_KEY` and `NOT_IMPLEMENTED`.
- User metadata (S3's `x-amz-meta-*`): `put_stream` and `create_upload` take
  a `PutOptions` (after Rust object_store's put options), defaulted to none,
  whose `UserMetadata` the object is written with; `head` answers it in
  `ObjectMeta.user_metadata` (empty for none; the meta a write, a read or a
  listing returns leaves it empty). `UserMetadata.set` keeps a key
  lower-case (keys are case-insensitive) and refuses, as `MALFORMED` naming
  the key, what S3 would refuse or hand back changed: a key that is not a
  header name, a value that is not printable US-ASCII or begins or ends with
  a space or tab, and keys and values past `USER_METADATA_MAX_BYTES` (2048)
  together. The shared in-memory store keeps the metadata, and a copy has
  the source's; `FaultStore` and `GateStore` pass it on; the local store has
  nowhere to keep it and refuses a non-empty one as `NOT_IMPLEMENTED`
  before it writes anything.
- Content type (S3's `Content-Type`): the same `PutOptions` names a
  `ContentType`, none by default. `ContentType(text)` refuses, as
  `MALFORMED`, a text a header could not carry as it is: empty, a byte that
  is not printable US-ASCII or tab, or a space or tab at either end; the
  text is not parsed as a media type. A store that sends one (objectstore_s3)
  puts it on the request that begins the object; the in-memory and local
  stores have no content type, take it and keep nothing, and no meta
  answers it.
- A request that got no answer is one of three `StoreError` kinds, by how
  far it got: `NOT_SENT` (it never reached a store: the name lookup, the
  connect or the TLS handshake failed, the URL was refused, or no
  credential could be had; sending it again, or elsewhere, cannot apply it
  twice), `STALLED` (it was sent and no byte of an answer came within the
  request timeout) and `TRANSPORT` (an answer that started and was cut
  short, or any other failure on the way). A stalled or transport failure
  may have been applied. All three are `is_retryable`, as are `THROTTLED`
  and `CONFLICT`.
- Test wrappers over a `RefinedStore`: `FaultStore` fails the calls it is
  told to and counts every call; `GateStore` holds one call before or after
  the wrapped store answers until the test releases it.
- `plan_coalesce`, which merges nearby byte ranges into fewer requests under a
  `CoalescePolicy` (largest gap to bridge, largest single request) and
  records where each original range lands in the merged buffers.
- The CAS manifest: an ordered sequence of immutable chunks under a key
  prefix, each appended by create-if-absent so every slot has exactly one
  winner, behind a mutable head object, with a per-entry lifecycle (staged,
  published, scheduled for delete); its `MetadataStore` trait, key and codec
  helpers.
- Conformers that need no network: `InMemoryConditionalStore` (and shared,
  slow and latency-injecting variants, for tests) and
  `LocalFsConditionalStore` over a local directory. The shared in-memory
  store and the local store are `RefinedStore`s.

The S3, GCS and Azure backends are packages of their own (for example
`objectstore_s3`).

## Examples

Keys and URIs:

```mojo module
from std.testing import assert_equal, assert_true, assert_false
from objectstore import Path, parse


def main() raises:
    var u = parse("s3://my-bucket/warehouse/sales/part-0.parquet")
    assert_true(u.scheme.is_s3())
    assert_true(u.scheme.is_remote())
    assert_equal(u.authority, "my-bucket")
    assert_equal(u.path.raw(), "warehouse/sales/part-0.parquet")
    assert_false(u.path.is_dir())

    assert_equal(Path.parse("//a//b///c").raw(), "a/b/c")
    assert_true(Path.parse("a/b/").is_dir())
    var refused = False
    try:
        _ = Path.parse("a/../b")
    except:
        refused = True
    assert_true(refused)
```

A request that got no answer, by how far it got:

```mojo module
from std.testing import assert_equal, assert_true, assert_false
from objectstore import STORE_ERR_NOT_SENT, STORE_ERR_STALLED, StoreError


def main() raises:
    var unsent = StoreError.not_sent(String("GetObject s3://lake/k: connect refused"))
    assert_equal(String(unsent.to_error()), "StoreError[NOT_SENT] GetObject s3://lake/k: connect refused")
    assert_equal(StoreError.kind_of(String(unsent.to_error())), STORE_ERR_NOT_SENT)
    assert_true(unsent.is_not_sent() and unsent.is_retryable())
    var stalled = StoreError.stalled(String("GetObject s3://lake/k: no answer"))
    assert_equal(StoreError.kind_of(String(stalled.to_error())), STORE_ERR_STALLED)
    assert_true(stalled.is_stalled() and stalled.is_retryable())
    assert_false(stalled.is_transport())
```

Conditional writes against the in-memory store, the same contract the cloud
backends keep (create-if-absent, compare-and-swap on the etag):

```mojo module
from std.testing import assert_equal, assert_true
from objectstore import InMemoryConditionalStore, Path, WritePrecondition


def main() raises:
    var store = InMemoryConditionalStore()
    var key = Path.parse("manifests/head")
    var v1: List[UInt8] = [1, 2, 3]
    var meta = store.conditional_put(key, v1, WritePrecondition.if_none_match_star())
    assert_equal(meta.size, 3)

    var message = String()
    try:  # a second create-if-absent loses
        _ = store.conditional_put(key, v1, WritePrecondition.if_none_match_star())
    except e:
        message = String(e)
    assert_true("precondition (412)" in message)

    var v2: List[UInt8] = [4, 5]
    var meta2 = store.compare_and_swap(key, v2, meta.etag)  # the etag still matches
    assert_true(meta2.etag != meta.etag)
    message = String()
    try:  # the old etag no longer matches
        _ = store.compare_and_swap(key, v1, meta.etag)
    except e:
        message = String(e)
    assert_true("etag mismatch" in message)

    var now = store.get(key)
    assert_equal(len(now), 2)
    assert_equal(now[0], 4)
    assert_equal(store.get_range(key, 1, 1)[0], 5)
    assert_equal(len(store.list_with_delimiter(Path.parse("manifests/")).objects), 1)
```

Coalesce three reads into two requests: the first two are 100 bytes apart and
merge, the third is too far away:

```mojo module
from std.testing import assert_equal
from objectstore import CoalescePolicy, GetRange, RangeSet, plan_coalesce


def main() raises:
    var ranges = RangeSet.empty()
    ranges.append(GetRange.bounded(0, 100), 0)        # destination offset 0
    ranges.append(GetRange.bounded(200, 300), 100)
    ranges.append(GetRange.bounded(10_000, 10_050), 200)
    var policy = CoalescePolicy(max_gap_bytes=1024, max_request_bytes=1 << 20, max_concurrency=8)
    var plan = plan_coalesce(ranges, policy)
    assert_equal(plan.num_requests(), 2)
    assert_equal(plan.coalesced[0].start, 0)
    assert_equal(plan.coalesced[0].end, 300)
    assert_equal(plan.coalesced[1].start, 10_000)
    assert_equal(plan.total_requested_bytes, 250)
    assert_equal(plan.wasted_bytes(), 100)  # the gap fetched to save a request
```

`LocalFsConditionalStore` keeps objects as files under one directory,
through this package's C file shim; here it opens the working directory
read-only and asks for an object that is not there:

```mojo module
from std.testing import assert_true
from objectstore import LocalFsConditionalStore, Path


def main() raises:
    var store = LocalFsConditionalStore(".")  # an existing directory is reused as it is
    var missing = False
    try:
        _ = store.head(Path.parse("no-such-object"))
    except:
        missing = True  # not found: the file shim's open reported ENOENT
    assert_true(missing)
```

The refining verbs on the shared in-memory store: a streamed put and a ranged
streamed read, a create that loses, a paged listing, a multipart upload, a
copy and a conditional delete; then a `FaultStore` that fails planned calls
(any key, one key prefix, or every call while down) and counts and logs
each, and a `GateStore` gate that took no call. A gate that took one is
waited for with `wait_parked` on another thread and released with
`release`, `release_with(error)` or `fail_post`
(`tests/test_gate_store.mojo` runs those races):

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from objectstore import (
    ChunkSink,
    ChunkSource,
    CompletedPart,
    FaultStore,
    GATE_PRE,
    GateStore,
    GetRange,
    Path,
    STORE_ERR_ALREADY_EXISTS,
    STORE_ERR_CONFLICT,
    STORE_ERR_TRANSPORT,
    STORE_OP_GET,
    STORE_OP_HEAD,
    SharedInMemoryConditionalStore,
    StoreError,
    WritePrecondition,
)


struct Bytes(ChunkSource, Movable):
    var data: List[UInt8]
    var at: Int

    def __init__(out self, var data: List[UInt8]):
        self.data = data^
        self.at = 0

    def read_chunk[o: Origin[mut=True]](mut self, dst: Span[UInt8, o]) raises -> Int:
        var n = min(len(dst), len(self.data) - self.at)  # 0: the body ended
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


def main() raises:
    var store = SharedInMemoryConditionalStore()
    var key = Path.parse("tables/a")
    var body = Bytes([1, 2, 3, 4, 5])
    var meta = store.put_stream(key, WritePrecondition.if_none_match_star(), 2, body)
    var tail = Collect()
    _ = store.get_stream(key, GetRange.suffix(2), 2, tail)
    assert_equal(tail.bytes, [4, 5])

    var again = Bytes([9])
    var kind = UInt8(0)
    try:  # a second create of the same key
        _ = store.put_stream(key, WritePrecondition.if_none_match_star(), 2, again)
    except e:
        kind = StoreError.kind_of(String(e))
    assert_equal(kind, STORE_ERR_ALREADY_EXISTS)

    var upload = store.create_upload(Path.parse("tables/b"))
    var part = Bytes([7, 8])
    var etag = store.upload_part(Path.parse("tables/b"), upload, 1, 2, part)
    var parts = List[CompletedPart]()
    parts.append(CompletedPart(1, etag))
    _ = store.complete_upload(Path.parse("tables/b"), upload, parts, WritePrecondition.none())
    var copied = store.copy_object(key, meta.etag, Path.parse("tables/c"))

    var page = store.list_page(Path.parse("tables/"), None, 2)
    assert_equal(len(page.objects), 2)
    var rest = store.list_page(Path.parse("tables/"), page.next, 2)
    assert_equal(len(rest.objects), 1)
    assert_true(not rest.next)  # the last page

    store.delete_if_match(Path.parse("tables/c"), copied.etag)

    var faulty = FaultStore[SharedInMemoryConditionalStore](store.clone())
    faulty.fail_next(STORE_OP_GET, 1)
    var failed = False
    try:
        _ = faulty.get(key)
    except e:
        failed = StoreError.kind_of(String(e)) == STORE_ERR_TRANSPORT
    assert_true(failed)
    assert_equal(faulty.calls(STORE_OP_GET), 1)
    faulty.fail_next_on(STORE_OP_GET, String("tables/b"), StoreError.conflict(String("raced")))
    _ = faulty.get(key)  # outside the planned prefix: passes
    kind = UInt8(0)
    try:
        _ = faulty.get(Path.parse("tables/b"))
    except e:
        kind = StoreError.kind_of(String(e))
    assert_equal(kind, STORE_ERR_CONFLICT)
    faulty.fail_next_with(STORE_OP_HEAD, StoreError.too_large(String("planned")))
    faulty.set_down(True)  # every call fails with TRANSPORT, a planned one is used up
    kind = UInt8(0)
    try:
        _ = faulty.head(key)
    except e:
        kind = StoreError.kind_of(String(e))
    assert_equal(kind, STORE_ERR_TRANSPORT)
    faulty.set_down(False)
    assert_equal(faulty.head(key).size, 5)
    assert_equal(faulty.calls_on(STORE_OP_GET, String("tables/b")), 1)
    var log = faulty.call_log()
    assert_equal(log[len(log) - 1].op, STORE_OP_HEAD)
    assert_equal(log[len(log) - 1].key, String("tables/a"))

    var gated = GateStore[SharedInMemoryConditionalStore](store.clone())
    var gate = gated.gate(STORE_OP_GET, String("other/"), GATE_PRE)
    assert_equal(len(gated.get(key)), 5)  # another key: not held
    assert_false(gate.is_parked())
    assert_false(gate.release())  # nothing to release
    assert_false(gate.release_with(StoreError.conflict(String("x"))))
    assert_false(gate.fail_post())
```

User metadata: a write names it in its `PutOptions`, the key in any case, and
`head` answers it with the key lower-case; a key S3 could not send is refused
before any store sees it. The options name a content type the same way:

```mojo module
from std.testing import assert_equal, assert_true
from objectstore import (
    ChunkSource,
    ContentType,
    Path,
    PutOptions,
    STORE_ERR_MALFORMED,
    SharedInMemoryConditionalStore,
    StoreError,
    UserMetadata,
    WritePrecondition,
)


struct Bytes(ChunkSource, Movable):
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


def main() raises:
    var store = SharedInMemoryConditionalStore()
    var meta = UserMetadata()
    meta.set("Write-Token", "w-17")
    var body = Bytes([1, 2, 3])
    var key = Path.parse("tables/a")
    _ = store.put_stream(key, WritePrecondition.none(), 2, body, PutOptions(user_metadata=meta^))
    var head = store.head(key)
    assert_equal(head.user_metadata.key_at(0), "write-token")
    assert_equal(head.user_metadata.get("WRITE-TOKEN").value(), "w-17")

    var upload = store.create_upload(Path.parse("tables/b"), PutOptions())  # no metadata
    store.abort_upload(Path.parse("tables/b"), upload)

    var typed = PutOptions(content_type=ContentType("application/octet-stream"))
    assert_equal(typed.content_type.value().text(), "application/octet-stream")
    var body2 = Bytes([4, 5])
    _ = store.put_stream(Path.parse("tables/c"), WritePrecondition.none(), 2, body2, typed^)

    var kind = UInt8(0)
    var refused = UserMetadata()
    try:
        refused.set("write token", "w")  # a space cannot be in a header name
    except e:
        kind = StoreError.kind_of(String(e))
    assert_equal(kind, STORE_ERR_MALFORMED)
    assert_true(refused.is_empty())
```
