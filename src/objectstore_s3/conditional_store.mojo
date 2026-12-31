# =============================================================================
# objectstore_s3/conditional_store.mojo -- S3ConditionalStore, the
# objectstore conformer for one S3 bucket
# =============================================================================
#
# `S3ConditionalStore[RT, C, T, K]` is S3 as objectstore's `RefinedStore`
# (`CloneableConditionalWriteStore`, `ConditionalDeleteStore`, `CopyStore`,
# `MultipartStore`, `PagedListStore`, `StreamingStore`) and
# `RangeFetchStore`: bound to ONE bucket, the trait's `path` is the object
# key in it.
#
# VERBS, each over S3Store (store.mojo):
#   head                 -> HeadObject, with the x-amz-meta-* user metadata
#   list_with_delimiter  -> ListObjectsV2, delimiter "/", every page
#   conditional_put      -> PutObject with If-None-Match / If-Match
#   compare_and_swap     -> PutObject with If-Match: <etag>
#   put                  -> PutObject, unconditional
#   get_range            -> GetObject with Range (half-open -> closed once)
#   get                  -> GetObject
#   get_if_match         -> GetObject with If-Match: <etag>
#   delete               -> DeleteObject (absent is success)
#   delete_if_match      -> DeleteObject with If-Match: <etag> (delete.mojo)
#   delete_objects       -> DeleteObjects, 1000 keys a request (delete.mojo)
#   copy_object          -> CopyObject, or UploadPartCopy parts past
#                           `S3Config.copy_part_bytes` (copy.mojo)
#   get_ranges           -> coalesced ranged GetObjects
#   list_page            -> ListObjectsV2, no delimiter, one page
#   get_stream           -> GetObject, its body in pieces (stream.mojo)
#   put_stream           -> PutObject, or a multipart upload, drawn in
#                           pieces, each with its SHA-256 (stream.mojo); the
#                           user metadata of its PutOptions as x-amz-meta-*,
#                           its content type as Content-Type
#   put_stream_sha256    -> put_stream of a body that must have a SHA-256
#   create_upload        -> CreateMultipartUpload, with the user metadata
#                           and the content type
#   upload_part          -> UploadPart, drawn in pieces (stream.mojo)
#   complete_upload      -> CompleteMultipartUpload with If-None-Match /
#                           If-Match (stream.mojo)
#   abort_upload         -> AbortMultipartUpload (absent is NOT_FOUND)
#
# THE STREAMED VERBS run over a transport of their own, on a second
# connector and a reactor of their own the factories make, with the fixed pieces of
# `S3Config.streams`; both are made on the first streamed verb, so a store
# that never streams takes neither.
#
# THE CAS HANDLE IS THE ETAG, in both `ObjectMeta.etag` and `.version`, as
# S3 returns it (quoted). S3's VersionId is not a CAS handle and is not used.
#
# CLONES. The trait's verbs take `self` immutably, and `clone()` must be
# infallible. So the store is built lazily, behind an `ArcPointer[Optional]`
# reached mutably through the Arc, and a clone gets a NEW empty Arc: no two
# conformers share a store (its connection and HTTP client are not shared
# between threads), and none shares a retry quota. A clone copies the
# configuration, the caller's `HttpClientConfig`, the credential source and
# the clock, so `T` and `K` are Copyable; the connector and reactor
# factories are thin function pointers (code addresses, no heap).
#
# THE RUNTIME. `RT` is the caller's runtime and `mk_reactor` the factory of
# its reactors, kept beside the connector factory (a thin function too): the
# S3 store and the streams are each built with a reactor of their own from
# it, on the first verb that needs them, and so is every clone's. Nothing
# here builds or picks a runtime (store.mojo).
#
# CREDENTIALS THAT EXPIRE. A copy of `T` must not be a copy of a credential
# that goes stale. `StaticCredsSource` is one fixed credential and fits keys
# that do not expire. For temporary credentials (an instance or container
# role, STS, SSO, web identity) `T` is aws_core's
# `SharedCredsSource`, whose copies share ONE refreshing chain: every clone
# of this store signs with the credential the chain holds now, refreshed
# before it expires, and the chain is resolved once for all of them.
# `ProcessCredsSource` is that source over the process's environment and
# files.
#
# No Pointer in any signature, no wildcard origin.
# =============================================================================

from std.builtin.swap import swap
from std.memory import ArcPointer

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from aws_core import AwsClock, AwsCredsSource
from byte_buffer.byte_view import ByteView
from http_client.client import HttpClientConfig
from http_core.transport.io_stream import Connector
from objectstore.path import Path
from objectstore.refined_store import (
    ChunkSink,
    ChunkSource,
    CompletedPart,
    ConditionalDeleteStore,
    CopyStore,
    ListCursor,
    ListPage,
    MultipartStore,
    PagedListStore,
    RefinedStore,
    StreamingStore,
    UploadId,
)
from objectstore.store import (
    CloneableConditionalWriteStore,
    ConditionalWriteStore,
    ObjectStore,
    PREFETCH_DEPTH_S3_STANDARD,
    RangeFetchStore,
)
from objectstore.types import (
    CoalescePolicy,
    GetRange,
    ListResult,
    ObjectMeta,
    RangeFetchResult,
    RangeSet,
    StoreError,
    WritePrecondition,
)
from objectstore.user_metadata import PutOptions

from .config import S3Config
from .copy import _copy_object
from .delete import S3DeleteFailure, _delete_if_match, _delete_objects
from .errors import s3_malformed
from .s3express import S3ExpressSessions
from .store import S3Store
from .stream import S3Streams


struct S3ConditionalStore[
    RT: Runtime,
    C: Connector,
    T: AwsCredsSource & Copyable,
    K: AwsClock & Copyable & Deinitable,
](
    CloneableConditionalWriteStore,
    ConditionalDeleteStore,
    ConditionalWriteStore,
    CopyStore,
    MultipartStore,
    ObjectStore,
    PagedListStore,
    RangeFetchStore,
    RefinedStore,
    StreamingStore,
    Movable,
    Deinitable,
):
    """A `ConditionalWriteStore` over one S3 bucket (module header).

        var store = S3ConditionalStore[
            MyRuntime, KernelTcpConnector, ProcessCredsSource, SystemAwsClock
        ](
            "lake", S3Config.custom_endpoint("us-east-1", "http://127.0.0.1:9000"),
            mk_connector, mk_reactor, HttpClientConfig.defaults(), creds,
            SystemAwsClock(),
        )
        var meta = store.conditional_put(
            Path.parse("manifest/v1.json"), bytes,
            WritePrecondition.if_none_match_star(),
        )
        _ = store.compare_and_swap(Path.parse("manifest/v1.json"), bytes2, meta.etag)
    """

    var _bucket: String
    var _config: S3Config
    var _mk_connector: def () raises thin -> Self.C
    # A code pointer as `_mk_connector`: the store and the streams each take
    # one reactor of the caller's runtime from it (module header).
    var _mk_reactor: def () raises thin -> Reactor[Self.RT.Sink]
    var _http_config: HttpClientConfig
    var _creds: Self.T
    var _clock: Self.K
    var _store: ArcPointer[Optional[S3Store[Self.RT, Self.C, Self.T, Self.K]]]
    # The streamed verbs' transport and pieces, built on the first one.
    var _streams: ArcPointer[Optional[S3Streams[Self.RT, Self.C, Self.K]]]
    # The S3 Express sessions of a directory bucket, shared with clones.
    var _sessions: S3ExpressSessions

    def __init__(
        out self,
        var bucket: String,
        var config: S3Config,
        mk_connector: def () raises thin -> Self.C,
        mk_reactor: def () raises thin -> Reactor[Self.RT.Sink],
        http_config: HttpClientConfig,
        var creds: Self.T,
        var clock: Self.K,
        sessions: S3ExpressSessions = S3ExpressSessions(),
    ):
        """A store bound to `bucket`. Nothing is built or dialed here: the
        S3 store is built on the first verb, with a connector from
        `mk_connector` and a reactor of the caller's runtime `RT` from
        `mk_reactor`. `sessions` holds the S3 Express
        sessions of a directory bucket, shared with every holder of a copy
        of the handle."""
        self._bucket = bucket^
        self._config = config^
        self._mk_connector = mk_connector
        self._mk_reactor = mk_reactor
        self._http_config = http_config.copy()
        self._creds = creds^
        self._clock = clock^
        self._store = ArcPointer[Optional[S3Store[Self.RT, Self.C, Self.T, Self.K]]](
            Optional[S3Store[Self.RT, Self.C, Self.T, Self.K]](None)
        )
        self._streams = ArcPointer[Optional[S3Streams[Self.RT, Self.C, Self.K]]](
            Optional[S3Streams[Self.RT, Self.C, Self.K]](None)
        )
        self._sessions = sessions.copy()

    @staticmethod
    def built(
        var bucket: String,
        var config: S3Config,
        mk_connector: def () raises thin -> Self.C,
        mk_reactor: def () raises thin -> Reactor[Self.RT.Sink],
        http_config: HttpClientConfig,
        var creds: Self.T,
        var clock: Self.K,
        sessions: S3ExpressSessions = S3ExpressSessions(),
    ) raises -> Self:
        """A store whose S3 store is built now, so a failure to build it (a
        bad endpoint, a connector or a reactor that cannot be made) raises here rather
        than on the first verb."""
        var s = Self(
            bucket^, config^, mk_connector, mk_reactor, http_config, creds^, clock^, sessions
        )
        s._build_if_absent()
        return s^

    def clone(self) -> Self:
        """A store on the same bucket and configuration with its OWN, not
        yet built, S3 store and streams (new Arcs), sharing this one's S3
        Express sessions. Infallible."""
        return Self(
            self._bucket.copy(),
            self._config.copy(),
            self._mk_connector,
            self._mk_reactor,
            self._http_config,
            self._creds.copy(),
            self._clock.copy(),
            self._sessions,
        )

    def bucket(self) -> String:
        """The bucket this store is bound to."""
        return self._bucket.copy()

    def _build_if_absent(self) raises:
        ref slot = self._store[]
        if not slot:
            slot = Optional[S3Store[Self.RT, Self.C, Self.T, Self.K]](
                S3Store[Self.RT, Self.C, Self.T, Self.K](
                    self._config.copy(),
                    self._mk_connector,
                    self._mk_reactor,
                    self._http_config,
                    self._creds.copy(),
                    self._clock.copy(),
                    self._sessions,
                )
            )

    def _build_streams_if_absent(self) raises:
        self._build_if_absent()
        ref slot = self._streams[]
        if not slot:
            slot = Optional[S3Streams[Self.RT, Self.C, Self.K]](
                S3Streams[Self.RT, Self.C, Self.K](
                    self._config,
                    self._http_config,
                    self._mk_connector(),
                    self._mk_reactor(),
                    self._clock.copy(),
                )
            )

    # ---- ObjectStore ----------------------------------------------------

    def head(self, path: Path) raises -> ObjectMeta:
        """Size, ETag, last-modified time and user metadata of the object at
        `path`."""
        self._build_if_absent()
        return self._store[].value().head(self._bucket, path.raw())

    def list_with_delimiter(self, prefix: Path) raises -> ListResult:
        """The `/`-delimited listing under `prefix`, every page drained, in
        S3's order: none for a directory bucket (`S3Store.list`)."""
        self._build_if_absent()
        return self._store[].value().list(self._bucket, prefix.raw(), String("/"))

    def coalesce_policy(self) -> CoalescePolicy:
        """The default policy, its concurrency bounded by `max_inflight`."""
        var p = CoalescePolicy.default()
        p.max_concurrency = min(p.max_concurrency, self._config.max_inflight)
        return p

    # ---- ConditionalWriteStore ----------------------------------------------

    def conditional_put(
        self, path: Path, bytes: List[UInt8], precond: WritePrecondition
    ) raises -> ObjectMeta:
        """PutObject under `precond`. A lost condition raises
        `StoreError[PRECONDITION]` (S3Store.conditional_put)."""
        self._build_if_absent()
        return self._store[].value().conditional_put(
            self._bucket, path.raw(), bytes, precond
        )

    def compare_and_swap(
        self, path: Path, bytes: List[UInt8], expected_version: String
    ) raises -> ObjectMeta:
        """Write `bytes` only if the object's ETag is `expected_version`."""
        return self.conditional_put(
            path, bytes, WritePrecondition.if_match(expected_version)
        )

    def put(self, path: Path, bytes: List[UInt8]) raises -> ObjectMeta:
        """Create or overwrite `path`: one unconditional PutObject."""
        return self.conditional_put(path, bytes, WritePrecondition.none())

    def get_range(self, path: Path, start: Int64, length: Int64) raises -> List[UInt8]:
        """Exactly `length` bytes from `start` (half-open). A zero length
        reads nothing; a negative start or length, or fewer bytes than
        asked for (the object ends first), raises."""
        if start < 0 or length < 0:
            raise Error(
                String("S3ConditionalStore.get_range: negative start (")
                + String(start)
                + ") or length ("
                + String(length)
                + ") (key: "
                + path.raw()
                + ")"
            )
        if length == 0:
            return List[UInt8]()
        self._build_if_absent()
        var bytes = self._store[].value().get_range(self._bucket, path.raw(), start, length)
        if Int64(len(bytes)) != length:
            raise Error(
                String("S3ConditionalStore.get_range: short read: asked for ")
                + String(length)
                + " bytes, got "
                + String(len(bytes))
                + " (key: "
                + path.raw()
                + ")"
            )
        return bytes^

    def get(self, path: Path) raises -> List[UInt8]:
        """The whole object at `path`."""
        self._build_if_absent()
        return self._store[].value().get(self._bucket, path.raw())

    def get_if_match(self, path: Path, etag: String) raises -> List[UInt8]:
        """The whole object at `path`, only if its ETag is `etag`: another
        raises PRECONDITION, no object NOT_FOUND."""
        self._build_if_absent()
        return self._store[].value().get(self._bucket, path.raw(), etag)

    def delete(self, path: Path) raises -> None:
        """Delete the object at `path`; an absent one is not an error."""
        self._build_if_absent()
        self._store[].value().delete(self._bucket, path.raw())

    def delete_objects(self, paths: List[Path]) raises -> List[S3DeleteFailure]:
        """Delete every object of `paths` (an absent one counts as deleted),
        1000 a request: the keys S3 did not delete, each with S3's code and
        message, none when all were. A request refused as a whole raises
        (delete.mojo)."""
        var keys = List[String]()
        for i in range(len(paths)):
            keys.append(paths[i].raw())
        if len(keys) == 0:
            return List[S3DeleteFailure]()
        self._build_if_absent()
        return _delete_objects(self._store[].value(), self._bucket, keys)

    # ---- ConditionalDeleteStore ----------------------------------------------

    def delete_if_match(self, path: Path, etag: String) raises:
        """Delete the object at `path` only if its ETag is `etag`. Raises
        NOT_FOUND for no object and PRECONDITION for another ETag (the
        object is left as it was)."""
        self._build_if_absent()
        _delete_if_match(self._store[].value(), self._bucket, path.raw(), etag)

    # ---- CopyStore -------------------------------------------------------------

    def copy_object(self, source: Path, source_etag: String, dest: Path) raises -> ObjectMeta:
        """S3 copies `source` to `dest` (replacing it), only if the source's
        ETag is `source_etag` when that is not empty: one CopyObject, or a
        multipart upload of UploadPartCopy parts past
        `S3Config.copy_part_bytes` (copy.mojo). Raises NOT_FOUND naming the
        source, and PRECONDITION with nothing written."""
        self._build_if_absent()
        return _copy_object(self._store[].value(), self._bucket, source.raw(), source_etag, dest.raw())

    # ---- RangeFetchStore --------------------------------------------------

    def get_ranges[
        dst_origin: Origin[mut=True]
    ](
        mut self,
        path: Path,
        ranges: RangeSet,
        dst: ByteView[mut=True, dst_origin],
        max_concurrency: Int = PREFETCH_DEPTH_S3_STANDARD,
    ) raises -> RangeFetchResult:
        """Every range of `ranges` into `dst` (S3Store.get_ranges_into)."""
        self._build_if_absent()
        return self._store[].value().get_ranges_into(
            self._bucket, path.raw(), ranges, dst, max_concurrency
        )

    # ---- PagedListStore -----------------------------------------------------

    def list_page(
        self, prefix: Path, start: Optional[ListCursor], max_keys: Int
    ) raises -> ListPage:
        """One ListObjectsV2 page of the keys under `prefix`, no delimiter,
        from `start` (the continuation token of the page before; None for
        the first), of at most `max_keys` (S3 sends at most 1000). The next
        cursor is empty only on the last page. Key order for a general
        purpose bucket; a directory bucket's page is in S3's order, which
        is none (`S3Store.list`). Refuses `max_keys` below 1 (MALFORMED),
        and a page that says it is truncated but names no next token."""
        if max_keys < 1:
            raise StoreError.malformed(
                String("S3ConditionalStore.list_page: max_keys must be at least 1, got ")
                + String(max_keys)
            ).to_error()
        var token = String("")
        if start:
            token = start.value().token.copy()
        self._build_if_absent()
        var page = self._store[].value().list_page(
            self._bucket, prefix.raw(), String(""), token, min(max_keys, 1000)
        )
        var next = Optional[ListCursor](None)
        if page.truncated:
            if page.next_token.byte_length() == 0:
                raise s3_malformed(
                    "ListObjectsV2",
                    self._bucket,
                    prefix.raw(),
                    "a truncated page without a NextContinuationToken",
                )
            next = Optional[ListCursor](ListCursor(page.next_token.copy()))
        var objects = List[ObjectMeta]()
        swap(objects, page.objects)
        return ListPage(objects^, next^)

    # ---- StreamingStore -----------------------------------------------------

    def get_stream[K2: ChunkSink](
        self,
        path: Path,
        byte_range: Optional[GetRange],
        chunk_bytes: Int,
        mut sink: K2,
    ) raises -> ObjectMeta:
        """GetObject of the window `byte_range` selects, handed to `sink` in
        chunks of at most `chunk_bytes`, read in at most
        `S3Config.streams.read_pieces` pieces (S3Streams.get)."""
        self._build_streams_if_absent()
        return self._streams[].value().get(
            self._store[].value(), self._bucket, path.raw(), byte_range, chunk_bytes, sink
        )

    def put_stream[S: ChunkSource](
        self,
        path: Path,
        precond: WritePrecondition,
        chunk_bytes: Int,
        mut body: S,
        opts: PutOptions = PutOptions(),
    ) raises -> ObjectMeta:
        """`body` written as `path` under `precond`, with the user metadata
        and the content type of `opts`, drawn in at most
        `S3Config.streams.part_pieces` pieces: one PutObject, or a multipart
        upload of parts of `S3Config.streams.part_bytes()` (S3Streams.put)."""
        self._build_streams_if_absent()
        return self._streams[].value().put(
            self._store[].value(), self._bucket, path.raw(), precond, chunk_bytes, body,
            None, opts.user_metadata, opts.content_type,
        )

    def put_stream_sha256[S: ChunkSource](
        self,
        path: Path,
        precond: WritePrecondition,
        chunk_bytes: Int,
        mut body: S,
        sha256: Array[UInt8, 32],
        opts: PutOptions = PutOptions(),
    ) raises -> ObjectMeta:
        """`put_stream` of a body whose SHA-256 must be `sha256`, with the
        user metadata and the content type of `opts`: a body that does not
        have it raises BAD_DIGEST and nothing is stored (S3 refuses one
        PutObject; a multipart upload is aborted before its completion)."""
        self._build_streams_if_absent()
        return self._streams[].value().put(
            self._store[].value(), self._bucket, path.raw(), precond, chunk_bytes, body,
            Optional[Array[UInt8, 32]](sha256.copy()), opts.user_metadata, opts.content_type,
        )

    # ---- MultipartStore -------------------------------------------------------

    def create_upload(self, path: Path, opts: PutOptions = PutOptions()) raises -> UploadId:
        """CreateMultipartUpload of `path`, with the user metadata and the
        content type of `opts`: the upload's id."""
        self._build_if_absent()
        return UploadId(
            self._store[].value().create_multipart_upload(
                self._bucket, path.raw(), opts.user_metadata, opts.content_type
            )
        )

    def upload_part[S: ChunkSource](
        self,
        path: Path,
        upload: UploadId,
        number: Int,
        chunk_bytes: Int,
        mut body: S,
    ) raises -> String:
        """UploadPart `number` of `upload` from `body`, drawn into the
        streamed verbs' pieces: the part's ETag. A body longer than
        `S3Config.streams.part_bytes()` raises TOO_LARGE, nothing sent;
        NOT_FOUND for an upload S3 does not hold open; MALFORMED for a
        number outside 1..10000 (S3Streams.upload_part)."""
        self._build_streams_if_absent()
        return self._streams[].value().upload_part(
            self._store[].value(), self._bucket, path.raw(), upload.text, number, chunk_bytes, body
        )

    def complete_upload(
        self,
        path: Path,
        upload: UploadId,
        parts: List[CompletedPart],
        precond: WritePrecondition,
    ) raises -> ObjectMeta:
        """CompleteMultipartUpload of `parts` under `precond`; a refused
        one leaves the upload open (S3Streams.complete_upload). The size is
        not in S3's answer: -1."""
        self._build_streams_if_absent()
        return self._streams[].value().complete_upload(
            self._store[].value(), self._bucket, path.raw(), upload.text, parts, precond
        )

    def abort_upload(self, path: Path, upload: UploadId) raises:
        """AbortMultipartUpload; NOT_FOUND for an upload S3 does not hold
        open."""
        self._build_streams_if_absent()
        self._streams[].value().abort_upload(self._store[].value(), self._bucket, path.raw(), upload.text)
