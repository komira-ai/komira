# =============================================================================
# objectstore_s3/stream.mojo -- S3Streams, the streamed GET and PUT
# =============================================================================
#
# `S3Streams[RT, C, K]` sends the requests of objectstore's streamed verbs
# (`get_stream`, `put_stream`) over aws_core's `AwsStreamingTransport`, so
# no body is ever held whole. Its memory is fixed by its
# `S3StreamConfig` (config.mojo) when it is built, and nothing grows:
#
#   * A GET's body is read in the pieces of ONE `BodyPieceWindow` of
#     `read_pieces` pieces of `piece_bytes`; each piece is handed to the sink
#     in chunks of the caller's `chunk_bytes` and given back before the next
#     is read, so at most `read_pieces` pieces are held, whatever the size of
#     the object.
#   * A PUT's body is drawn from the source into `part_pieces` pieces of
#     `piece_bytes` (taken on the first PUT and kept). A body that ends
#     before they are full is ONE PutObject of what they hold. A body that
#     fills them is a multipart upload: each time they are full they are
#     sent as one part, and drawn into again; the last part is what they
#     hold when the body ends. So at most `part_pieces` pieces are held. A
#     body that ends exactly when they are full is an upload of one part.
#
# Every part and every PutObject has a known length, its pieces hashed
# (SHA-256) before it is sent: the payload is signed (`precomputed`), as the
# buffered verbs sign theirs, and the Content-Length is exact (S3 takes no
# chunked body).
#
# THE CHECKSUM. The same SHA-256 rides as `x-amz-checksum-sha256` (base64),
# which S3 checks against the bytes it took and keeps with the object,
# refusing a mismatch as 400 BadDigest (BAD_DIGEST) and storing nothing. A
# multipart upload is begun with `x-amz-checksum-algorithm: SHA256`, each
# part carries its own, and the completion names each part's. A caller may
# name the SHA-256 the whole body must have (`put`'s `sha256`): one PutObject
# carries that one instead, so S3 refuses a body that does not have it; a
# multipart upload's parts carry their own, and the store hashes the whole
# body as it passes and refuses it before the completion (BAD_DIGEST, the
# upload aborted), since S3 keeps no SHA-256 of an object made of parts.
#
# THE MULTIPART VERBS (`upload_part`, `complete_upload`, `abort_upload`) are
# objectstore's MultipartStore steps, a part numbered by the caller and drawn
# into the same pieces: a part longer than they hold is refused (TOO_LARGE).
# Their parts carry no checksum but the signed SHA-256 of the payload, since
# a completion names a part by its number and ETag only.
#
# THE PRECONDITION of a PUT rides on the request that makes the object:
# the PutObject, or the CompleteMultipartUpload of an upload (`If-None-Match:
# *` or `If-Match: <etag>`; S3 takes both on the completion). A refused
# create raises ALREADY_EXISTS, a refused `If-Match` PRECONDITION (or
# NOT_FOUND for no object), and S3's 409 ConditionalRequestConflict (a race
# with another conditional write) CONFLICT. An upload that fails at any step,
# the source's error included, is aborted before the error is raised, so
# nothing staged is left; the abort's own failure is not raised over the
# error that caused it.
#
# THE USER METADATA AND THE CONTENT TYPE of a `put` ride on the request that
# begins the object: the PutObject, or the CreateMultipartUpload of an upload
# (s3_metadata.mojo; the content type as its `Content-Type`).
#
# ONE ATTEMPT. Each request is sent once (aws_core's streaming transport
# retries nothing, aws_stream.mojo): a failure raises, and the caller sends
# again. A request that got no answer raises NOT_SENT, STALLED or TRANSPORT
# by how far it got (errors.mojo, `s3_send_error`), a body cut short after
# its head TRANSPORT; an S3 error answer raises the kind errors.mojo gives
# its status. A directory bucket's requests are
# signed with its S3 Express session (`S3Store.stream_signing`); one S3
# refuses as signed with an expired session is not resent here.
#
# THE RUNTIME. The streams take their caller's runtime type `RT` and a
# reactor of it, which they keep: every request is sent on that reactor and
# every answer's body read on it (aws_core's forms that take one), so they
# start no runtime. The store each verb is given signs on its own reactor
# (store.mojo).
#
# ALL REQUESTS OF ONE VERB GO OVER THE ONE TRANSPORT of this value (through
# trust.mojo's `_S3Dial`: TLS trusting `S3Config.ca_file` when it names one),
# which is not shared between threads: a store that is cloned for another thread
# builds its own (conditional_store.mojo). The store's own buffered
# transport is used only for the HEAD that settles a range S3 answered 416.
# =============================================================================

from std.memory import ArcPointer

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from aws_core import (
    AwsClock,
    AwsCredsSource,
    AwsPayloadSigning,
    AwsRequest,
    AwsStreamingResponse,
    AwsStreamingTransport,
    EndpointRuleSet,
    Header,
    HttpResult,
    ResolvedEndpoint,
    aws_xml_body_is_error,
    aws_xml_error_info,
    send_sigv4_signed_streaming_request,
)
from aws_s3.aws_s3 import (
    S3AbortMultipartUploadRequest,
    S3CompleteMultipartUploadRequest,
    S3CompletedMultipartUpload,
    S3CompletedPart,
    S3CreateMultipartUploadRequest,
    S3EndpointConfig,
    S3GetObjectRequest,
    S3PutObjectRequest,
    S3UploadPartRequest,
    aws_s3_endpoint_rules,
    build_abort_multipart_upload_request,
    build_complete_multipart_upload_request,
    build_create_multipart_upload_request,
    build_get_object_request,
    build_put_object_request,
    build_upload_part_request,
    parse_complete_multipart_upload_response,
    parse_create_multipart_upload_response,
    resolve_abort_multipart_upload_endpoint,
    resolve_complete_multipart_upload_endpoint,
    resolve_create_multipart_upload_endpoint,
    resolve_get_object_endpoint,
    resolve_put_object_endpoint,
    resolve_upload_part_endpoint,
)
from crypto import Sha256, hex_lower_array_32
from encoding import base64_encode
from http_client.body import BytesBody, EmptyBody, RequestBody
from http_client.body_pieces import BodyPiece, BodyPieceWindow
from http_client.client import HttpClientConfig
from http_core.transport.io_stream import Connector
from objectstore.refined_store import (
    ChunkSink,
    ChunkSource,
    CompletedPart,
    check_chunk_bytes,
    check_completed_order,
    check_part_number,
    check_source_count,
    resolve_window,
)
from objectstore.types import GetRange, ObjectMeta, StoreError, WritePrecondition
from objectstore.user_metadata import ContentType, UserMetadata

from .config import S3Config, S3StreamConfig
from .errors import s3_malformed, s3_send_error, s3_store_error, s3_transport_error, s3_write_error
from .ranges import s3_offset_range_header, s3_parse_content_range, s3_suffix_range_header
from .request_headers import s3_request_headers
from .s3_metadata import s3_content_type_field, s3_metadata_field
from .store import S3Store
from .store_types import S3_MAX_PART_NUMBER
from .trust import _S3Dial


struct _PiecesBody[o: Origin](RequestBody, Movable, Deinitable):
    """The first `length` bytes of a run of equal pieces, as a request body
    the HTTP client draws from as it writes the wire. It borrows the pieces:
    nothing is copied but into the client's own buffer."""

    var _pieces: Span[List[UInt8], Self.o]
    var _length: Int
    var _at: Int

    def __init__(out self, pieces: Span[List[UInt8], Self.o], length: Int):
        self._pieces = pieces
        self._length = length
        self._at = 0

    def content_length(self) -> Int:
        return self._length

    def read_chunk[d: Origin[mut=True]](mut self, dst: Span[UInt8, d]) -> Int:
        var n = min(len(dst), self._length - self._at)
        var piece_bytes = len(self._pieces[0])
        for i in range(n):
            var at = self._at + i
            dst[i] = self._pieces[at // piece_bytes][at % piece_bytes]
        self._at += n
        return n

    def replayable(self) -> Bool:
        return True

    def rewind(mut self) raises:
        self._at = 0


def _sha256_of(
    pieces: Span[List[UInt8], _], length: Int, mut whole: Sha256, hash_whole: Bool
) -> Array[UInt8, 32]:
    """The SHA-256 of the first `length` bytes of `pieces`, those bytes also
    added to `whole` when `hash_whole` (the hash of a whole body, part by
    part)."""
    var h = Sha256()
    var left = length
    var i = 0
    while left > 0:
        var n = min(left, len(pieces[i]))
        h.update(Span(pieces[i])[0:n])
        if hash_whole:
            whole.update(Span(pieces[i])[0:n])
        left -= n
        i += 1
    var digest = Array[UInt8, 32](fill=0)
    h.finalize_into(Span(digest))
    return digest^


def _sha256_hex_of(bytes: List[UInt8]) -> String:
    """The lower-case hex SHA-256 of `bytes`."""
    var h = Sha256()
    h.update(Span(bytes))
    var digest = Array[UInt8, 32](fill=0)
    h.finalize_into(Span(digest))
    return hex_lower_array_32(digest)


def _base64_of(digest: Array[UInt8, 32]) -> String:
    """`digest` in base64, as `x-amz-checksum-sha256` carries it."""
    return base64_encode(Span(digest))


def _without_request_checksum(req: AwsRequest) -> AwsRequest:
    """`req` without the `x-amz-checksum-*` and `x-amz-sdk-checksum-algorithm`
    headers the generated builder adds to a request built without its body
    (they would name the checksum of no bytes)."""
    var out = req.copy()
    out.header_names = List[String]()
    out.header_values = List[String]()
    for i in range(len(req.header_names)):
        var n = req.header_names[i].lower()
        if n.startswith("x-amz-checksum-") or n == "x-amz-sdk-checksum-algorithm":
            continue
        out.header_names.append(req.header_names[i].copy())
        out.header_values.append(req.header_values[i].copy())
    return out^


def _precondition_headers(
    precond: WritePrecondition, config: S3Config, op: String, bucket: String, key: String
) raises -> List[Header]:
    """The header a write carries for `precond`, as `S3Store.conditional_put`
    sends it: `If-Match` (an ETag), `If-None-Match: *`, or `If-None-Match:
    <etag>`, which only a custom endpoint is sent (S3 takes only `*`). An
    empty ETag, or an ETag `If-None-Match` to AWS's own endpoint, is refused
    as MALFORMED before anything is sent."""
    var out = List[Header]()
    if precond.is_if_match():
        if precond.etag.byte_length() == 0:
            raise s3_malformed(op, bucket, key, "If-Match with an empty ETag")
        out.append(Header(String("If-Match"), precond.etag.copy()))
    elif precond.is_if_none_match_star():
        out.append(Header(String("If-None-Match"), String("*")))
    elif precond.is_if_none_match():
        if config.endpoint.byte_length() == 0:
            raise s3_malformed(op, bucket, key, "S3 takes If-None-Match only as *, not an ETag")
        if precond.etag.byte_length() == 0:
            raise s3_malformed(op, bucket, key, "If-None-Match with an empty ETag")
        out.append(Header(String("If-None-Match"), precond.etag.copy()))
    return out^


def _range_header(byte_range: Optional[GetRange]) raises -> String:
    """The Range a GET asks for `byte_range`, "" for the whole object. An
    empty bounded window asks for its first byte, which is not handed on:
    the answer still says whether the window starts inside the object."""
    if not byte_range:
        return String("")
    var r = byte_range.value()
    if r.is_suffix():
        return s3_suffix_range_header(r.suffix_n())
    if r.is_offset():
        return s3_offset_range_header(r.offset_start())
    var start = r.bounded_start()
    var last = max(r.bounded_end(), start + 1) - 1
    return String("bytes=") + String(start) + "-" + String(last)


def _send_streamed[
    RT: Runtime,
    C: Connector,
    K: AwsClock & Movable & Deinitable,
    C2: Connector,
    T: AwsCredsSource,
    K2: AwsClock & Movable & Deinitable,
    B: RequestBody,
](
    mut transport: AwsStreamingTransport[C],
    mut clock: K,
    mut reactor: Reactor[RT.Sink],
    mut store: S3Store[RT, C2, T, K2],
    op: String,
    bucket: String,
    key: String,
    req: AwsRequest,
    resolved: ResolvedEndpoint,
    var body: B,
    payload: AwsPayloadSigning,
    more: List[Header],
) raises -> AwsStreamingResponse[C.Stream]:
    """`req` with `body`, signed as `store` signs a request of `bucket` and
    sent once through `transport`, on `reactor`, where `resolved` says. The headers are the
    endpoint's, the request's (Content-Type passed on its own;
    `s3_request_headers`), then `more`. No answer raises `s3_send_error`,
    NOT_SENT, STALLED or TRANSPORT by how far the request got. A free
    function, not a method of S3Streams: a body borrows the pieces of the
    S3Streams whose transport sends it."""
    var signing = store.stream_signing(bucket, resolved)
    ref target = signing[0]
    var extra = List[Header]()
    var content_type = s3_request_headers(req, target, extra)
    for i in range(len(more)):
        extra.append(more[i].copy())
    try:
        return send_sigv4_signed_streaming_request[RT](
            transport,
            clock,
            req.method.copy(),
            signing[1],
            target.signing_region.copy(),
            target.signing_name.copy(),
            target.endpoint.with_host_prefix(req.host_prefix),
            req.uri.copy(),
            content_type^,
            body^,
            extra^,
            payload,
            reactor,
            s3express_session=target.s3express_session,
        )
    except e:
        var where = String("s3://") + bucket + "/" + key
        raise s3_send_error(transport.last_outcome(), op, where, String(e))


struct S3Streams[RT: Runtime, C: Connector, K: AwsClock & Movable & Deinitable](Movable):
    """The streamed GET and PUT of one store (module header). Built with a
    connector and a reactor of the caller's runtime `RT` of its own and the
    store's signing clock; it signs through the `S3Store` each verb is
    given."""

    var _config: S3Config
    var _rules: EndpointRuleSet
    var _endpoint_config: S3EndpointConfig
    var _transport: AwsStreamingTransport[_S3Dial[Self.C]]
    var _clock: Self.K
    # The reactor every request is sent, and every body read, on.
    var _reactor: Reactor[Self.RT.Sink]
    var _window: BodyPieceWindow
    # The pieces a PUT is drawn into: none until the first PUT, then
    # `part_pieces` of `piece_bytes`, kept.
    var _pieces: List[List[UInt8]]
    # The most bytes a small answer (CreateMultipartUpload,
    # CompleteMultipartUpload) is read to: the caller's response cap.
    var _small_cap: Int

    def __init__(
        out self,
        config: S3Config,
        http_config: HttpClientConfig,
        var connector: Self.C,
        var reactor: Reactor[Self.RT.Sink],
        var clock: Self.K,
    ) raises:
        """The streams of a store with `config`, sending on `reactor`, over `connector` (with TLS
        trusting `config.ca_file` over it when that names one), through an
        HTTP client built from `http_config` (its request deadline bounds
        each request, body included; its response cap bounds an error
        answer). The read window is made here; the PUT pieces on the first
        PUT."""
        self._config = config.copy()
        self._rules = aws_s3_endpoint_rules()
        self._endpoint_config = config.endpoint_config()
        if not self._endpoint_config.region and config.region.byte_length() > 0:
            self._endpoint_config.region = Optional[String](config.region)
        self._transport = AwsStreamingTransport[_S3Dial[Self.C]](
            http_config, _S3Dial[Self.C](config, connector^)
        )
        self._clock = clock^
        self._reactor = reactor^
        self._window = BodyPieceWindow(
            config.streams.read_pieces, config.streams.piece_bytes
        )
        self._pieces = List[List[UInt8]]()
        self._small_cap = http_config.max_response_body_bytes

    def set_test_clock(mut self, clock_cell: ArcPointer[Int]):
        """Drive the request deadline of these streams' HTTP client from
        `clock_cell` (microseconds) instead of the system clock. Production
        code never calls this."""
        self._transport.set_test_clock(clock_cell)

    def read_window(ref self) -> ref [self._window] BodyPieceWindow:
        """The window a GET's body is read in: `held()` is the pieces lent
        out now, `pieces()` the most there are."""
        return self._window

    def put_pieces(self) -> Int:
        """The pieces a PUT is drawn into: 0 before the first PUT, then
        `part_pieces`."""
        return len(self._pieces)

    def _next(
        mut self,
        mut resp: AwsStreamingResponse[_S3Dial[Self.C].Stream],
        op: String,
        bucket: String,
        key: String,
    ) raises -> Optional[BodyPiece]:
        """The next piece of `resp`'s body, or None at its end. A failed
        read raises TRANSPORT."""
        try:
            return self._transport.next_piece[Self.RT](resp, self._window, self._reactor)
        except e:
            raise s3_transport_error(op, bucket, key, String(e))

    def _small_answer(
        mut self,
        var resp: AwsStreamingResponse[_S3Dial[Self.C].Stream],
        op: String,
        bucket: String,
        key: String,
        precond: WritePrecondition,
    ) raises -> HttpResult:
        """The whole answer of a request whose answer is a short XML
        document, its body read to the response cap. An error answer, and
        S3's 200 whose body is an <Error>, raise (`s3_write_error`)."""
        if resp.is_error():
            var res = resp.error_result()
            var info = aws_xml_error_info(res.status, res.body, String(""))
            raise s3_write_error(op, bucket, key, res.status, info.code, info.message, precond)
        var body = List[UInt8]()
        while True:
            var got = self._next(resp, op, bucket, key)
            if not got:
                break
            var piece = got.take()
            var over = len(body) + len(piece) > self._small_cap
            if not over:
                body.extend(piece.bytes())
            self._window.give_back(piece^)
            if over:
                raise s3_malformed(
                    op, bucket, key, String("an answer longer than ") + String(self._small_cap) + " bytes"
                )
        var res = HttpResult(resp.status, body^)
        if aws_xml_body_is_error(res.to_response()):
            var info = aws_xml_error_info(500, res.body, String(""))
            raise s3_write_error(op, bucket, key, 500, info.code, info.message, precond)
        return res^

    # ---- GET --------------------------------------------------------------

    def get[
        C2: Connector, T: AwsCredsSource, K2: AwsClock & Movable & Deinitable, SK: ChunkSink
    ](
        mut self,
        mut store: S3Store[Self.RT, C2, T, K2],
        bucket: String,
        key: String,
        byte_range: Optional[GetRange],
        chunk_bytes: Int,
        mut sink: SK,
    ) raises -> ObjectMeta:
        """GetObject of the window `byte_range` selects (None: the whole
        object), handed to `sink` in order in chunks of at most
        `chunk_bytes`, read in the pieces of the read window. Returns the
        object's size and ETag. Raises NOT_FOUND for no object, MALFORMED
        for a range that starts past the end (one that starts at the end
        gives no bytes), and the sink's error unchanged."""
        var op = String("GetObject")
        check_chunk_bytes(chunk_bytes, op + " s3://" + bucket + "/" + key)
        var input = S3GetObjectRequest(bucket, key)
        var range_header = _range_header(byte_range)
        if range_header.byte_length() > 0:
            input.set_range_(range_header)
        var resp = _send_streamed(
            self._transport,
            self._clock,
            self._reactor,
            store,
            op,
            bucket,
            key,
            build_get_object_request(input),
            resolve_get_object_endpoint(self._rules, self._endpoint_config, input),
            EmptyBody.new(),
            AwsPayloadSigning.hashed(),
            List[Header](),
        )
        if resp.is_error():
            if resp.status == 416 and byte_range:
                # The window starts at or past the end: which one, the
                # object's size says.
                var meta = store.head(bucket, key)
                _ = resolve_window(byte_range, meta.size, key)
                return meta^
            var res = resp.error_result()
            var info = aws_xml_error_info(res.status, res.body, String(""))
            raise s3_store_error(op, bucket, key, res.status, info.code, info.message)
        var etag = resp.header("etag")
        var size = Int64(-1)
        var first = Int64(0)
        if resp.status == 206:
            var sent = Int64(0)
            try:
                var cr = s3_parse_content_range(resp.header("content-range"))
                size = cr.total
                first = cr.first
                sent = cr.last + 1 - cr.first
            except e:
                raise s3_malformed(op, bucket, key, String("a 206 with a bad Content-Range: ") + String(e))
            if size < 0:
                raise s3_malformed(op, bucket, key, "a 206 that does not state the object's length")
            var asked = resolve_window(byte_range, size, key)
            if first != asked.start or first + sent < asked.end:
                raise s3_malformed(
                    op,
                    bucket,
                    key,
                    String("a 206 of bytes ") + String(first) + "-" + String(first + sent - 1)
                    + " for the window " + String(asked.start) + "-" + String(asked.end),
                )
        else:
            try:
                size = Int64(Int(resp.header("content-length")))
            except:
                raise s3_malformed(op, bucket, key, "a 200 without a Content-Length")
        var window = resolve_window(byte_range, size, key)
        var meta = ObjectMeta(key, size, etag.copy(), Int64(-1), etag^)
        # The bytes of the body before the window, and the window's end, as
        # offsets in the body.
        var skip = Int(window.start - first)
        var stop = skip + Int(window.length())
        var at = 0
        while at < stop:
            var got = self._next(resp, op, bucket, key)
            if not got:
                raise s3_malformed(
                    op, bucket, key, String("the body ended after ") + String(at) + " of " + String(stop) + " bytes"
                )
            var piece = got.take()
            var lo = max(skip - at, 0)
            var hi = min(stop - at, len(piece))
            try:
                while lo < hi:
                    var end = min(lo + chunk_bytes, hi)
                    sink.take_chunk(piece.bytes()[lo:end])
                    lo = end
            except e:
                self._window.give_back(piece^)
                raise e^
            at += len(piece)
            self._window.give_back(piece^)
        return meta^

    # ---- PUT --------------------------------------------------------------

    def _fill[B: ChunkSource](
        mut self, chunk_bytes: Int, mut body: B, verb: String
    ) raises -> Tuple[Int, Bool]:
        """Draw `body` into the pieces, `chunk_bytes` at most per read, until
        they are full or the body ends: the bytes drawn, and whether the
        body ended. The body's error is raised unchanged; a count it should
        not return (below 0, above what it was given) raises MALFORMED."""
        var piece_bytes = self._config.streams.piece_bytes
        var cap = len(self._pieces) * piece_bytes
        var filled = 0
        while filled < cap:
            var p = filled // piece_bytes
            var at = filled % piece_bytes
            var room = min(chunk_bytes, piece_bytes - at)
            var n = check_source_count(
                body.read_chunk(Span(self._pieces[p])[at : at + room]), room, verb
            )
            if n == 0:
                return (filled, True)
            filled += n
        return (filled, False)


    def _pieces_ready(mut self):
        """The pieces a PUT is drawn into: made on the first PUT, then kept."""
        if len(self._pieces) == 0:
            for _ in range(self._config.streams.part_pieces):
                self._pieces.append(List[UInt8](length=self._config.streams.piece_bytes, fill=0))

    def put[
        C2: Connector, T: AwsCredsSource, K2: AwsClock & Movable & Deinitable, B: ChunkSource
    ](
        mut self,
        mut store: S3Store[Self.RT, C2, T, K2],
        bucket: String,
        key: String,
        precond: WritePrecondition,
        chunk_bytes: Int,
        mut body: B,
        sha256: Optional[Array[UInt8, 32]] = None,
        metadata: UserMetadata = UserMetadata(),
        content_type: Optional[ContentType] = None,
    ) raises -> ObjectMeta:
        """`body` written as the object `key` under `precond` (module
        header): one PutObject when it ends before the pieces are full, a
        multipart upload of parts of `part_pieces * piece_bytes` when it
        does not; either carries `metadata` as the object's user metadata
        and `content_type`, when it is set, as its `Content-Type`.
        Returns the new object's size and ETag. With `sha256`, the
        body must hash to it (module header, THE CHECKSUM): a body that does
        not raises BAD_DIGEST and nothing is stored."""
        var where = String(" s3://") + bucket + "/" + key
        check_chunk_bytes(chunk_bytes, String("PutObject") + where)
        var conditions = _precondition_headers(precond, self._config, "PutObject", bucket, key)
        self._pieces_ready()
        var drawn = self._fill(chunk_bytes, body, String("PutObject") + where)
        if drawn[1]:
            return self._put_object(
                store, bucket, key, drawn[0], conditions, precond, sha256, metadata, content_type
            )
        var upload = self._create_upload(store, bucket, key, precond, metadata, content_type)
        # The whole body's hash, kept only when the caller named one.
        var whole = Sha256()
        try:
            var parts = List[S3CompletedPart]()
            var total = 0
            while True:
                if drawn[0] > 0:
                    if len(parts) == S3_MAX_PART_NUMBER:
                        raise StoreError.too_large(
                            String("UploadPart") + where + ": a body longer than "
                            + String(S3_MAX_PART_NUMBER) + " parts of "
                            + String(self._config.streams.part_bytes()) + " bytes"
                        ).to_error()
                    var sent = self._upload_part(
                        store, bucket, key, upload, len(parts) + 1, drawn[0], True, whole, Bool(sha256)
                    )
                    var part = S3CompletedPart()
                    part.set_part_number(Int32(len(parts) + 1))
                    part.set_e_tag(sent[0].copy())
                    part.set_checksum_sha256(sent[1].copy())
                    parts.append(part^)
                    total += drawn[0]
                if drawn[1]:
                    break
                drawn = self._fill(chunk_bytes, body, String("UploadPart") + where)
            if sha256:
                _check_whole(whole, sha256.value(), bucket, key)
            return self._complete_upload(store, bucket, key, upload, parts^, total, conditions, precond)
        except e:
            self._abort_upload(store, bucket, key, upload)
            raise e^

    def _put_object[
        C2: Connector, T: AwsCredsSource, K2: AwsClock & Movable & Deinitable
    ](
        mut self,
        mut store: S3Store[Self.RT, C2, T, K2],
        bucket: String,
        key: String,
        length: Int,
        conditions: List[Header],
        precond: WritePrecondition,
        sha256: Optional[Array[UInt8, 32]],
        metadata: UserMetadata,
        content_type: Optional[ContentType],
    ) raises -> ObjectMeta:
        """One PutObject of the first `length` bytes of the pieces, carrying
        their SHA-256 as its checksum, or `sha256` when it is set,
        `metadata` as the object's user metadata, and `content_type`, when it
        is set, as its `Content-Type`."""
        var op = String("PutObject")
        var input = S3PutObjectRequest(bucket, key)
        input.metadata = s3_metadata_field(metadata)
        input.content_type = s3_content_type_field(content_type)
        var unused = Sha256()
        var digest = _sha256_of(Span(self._pieces), length, unused, False)
        if sha256:
            input.set_checksum_sha256(_base64_of(sha256.value()))
        else:
            input.set_checksum_sha256(_base64_of(digest))
        var resp = _send_streamed(
            self._transport,
            self._clock,
            self._reactor,
            store,
            op,
            bucket,
            key,
            build_put_object_request(input),
            resolve_put_object_endpoint(self._rules, self._endpoint_config, input),
            _PiecesBody(Span(self._pieces), length),
            AwsPayloadSigning.precomputed(hex_lower_array_32(digest)),
            conditions,
        )
        if resp.is_error():
            var res = resp.error_result()
            var info = aws_xml_error_info(res.status, res.body, String(""))
            raise s3_write_error(op, bucket, key, res.status, info.code, info.message, precond)
        var etag = resp.header("etag")
        if etag.byte_length() == 0:
            raise s3_malformed(op, bucket, key, "a success without an ETag")
        return ObjectMeta(key, Int64(length), etag.copy(), Int64(-1), etag^)

    def _create_upload[
        C2: Connector, T: AwsCredsSource, K2: AwsClock & Movable & Deinitable
    ](
        mut self,
        mut store: S3Store[Self.RT, C2, T, K2],
        bucket: String,
        key: String,
        precond: WritePrecondition,
        metadata: UserMetadata,
        content_type: Optional[ContentType],
    ) raises -> String:
        """CreateMultipartUpload whose parts carry SHA-256 checksums, of an
        object with `metadata` and, when it is set, `content_type`: the
        UploadId of the upload."""
        var op = String("CreateMultipartUpload")
        var input = S3CreateMultipartUploadRequest(bucket, key)
        input.set_checksum_algorithm(String("SHA256"))
        input.metadata = s3_metadata_field(metadata)
        input.content_type = s3_content_type_field(content_type)
        var req = build_create_multipart_upload_request(input)
        var resp = _send_streamed(
            self._transport,
            self._clock,
            self._reactor,
            store,
            op,
            bucket,
            key,
            req,
            resolve_create_multipart_upload_endpoint(self._rules, self._endpoint_config, input),
            EmptyBody.new(),
            AwsPayloadSigning.hashed(),
            List[Header](),
        )
        var res = self._small_answer(resp^, op, bucket, key, precond)
        var out = parse_create_multipart_upload_response(res^.into_response())
        if not out.upload_id or out.upload_id.value().byte_length() == 0:
            raise s3_malformed(op, bucket, key, "a success without an UploadId")
        return out.upload_id.value().copy()

    def _upload_part[
        C2: Connector, T: AwsCredsSource, K2: AwsClock & Movable & Deinitable
    ](
        mut self,
        mut store: S3Store[Self.RT, C2, T, K2],
        bucket: String,
        key: String,
        upload: String,
        number: Int,
        length: Int,
        checksum: Bool,
        mut whole: Sha256,
        hash_whole: Bool,
    ) raises -> Tuple[String, String]:
        """UploadPart `number` of the first `length` bytes of the pieces:
        its ETag, and the base64 SHA-256 it carried as its checksum ("" when
        `checksum` is False: it carries none). With `hash_whole` its bytes
        are added to `whole`."""
        var op = String("UploadPart")
        var input = S3UploadPartRequest(bucket, key, Int32(number), upload)
        var digest = _sha256_of(Span(self._pieces), length, whole, hash_whole)
        var sum = String("")
        if checksum:
            sum = _base64_of(digest)
            input.set_checksum_sha256(sum)
        var req = build_upload_part_request(input)
        if not checksum:
            req = _without_request_checksum(req)
        var resp = _send_streamed(
            self._transport,
            self._clock,
            self._reactor,
            store,
            op,
            bucket,
            key,
            req,
            resolve_upload_part_endpoint(self._rules, self._endpoint_config, input),
            _PiecesBody(Span(self._pieces), length),
            AwsPayloadSigning.precomputed(hex_lower_array_32(digest)),
            List[Header](),
        )
        if resp.is_error():
            var res = resp.error_result()
            var info = aws_xml_error_info(res.status, res.body, String(""))
            raise s3_store_error(op, bucket, key, res.status, info.code, info.message)
        var etag = resp.header("etag")
        if etag.byte_length() == 0:
            raise s3_malformed(op, bucket, key, "a success without an ETag")
        return (etag^, sum^)

    def _complete_upload[
        C2: Connector, T: AwsCredsSource, K2: AwsClock & Movable & Deinitable
    ](
        mut self,
        mut store: S3Store[Self.RT, C2, T, K2],
        bucket: String,
        key: String,
        upload: String,
        var parts: List[S3CompletedPart],
        total: Int,
        conditions: List[Header],
        precond: WritePrecondition,
    ) raises -> ObjectMeta:
        """CompleteMultipartUpload of `parts` under `precond`: the new
        object, `total` bytes (-1: not known)."""
        var op = String("CompleteMultipartUpload")
        var doc = S3CompletedMultipartUpload()
        doc.set_parts(parts^)
        var input = S3CompleteMultipartUploadRequest(bucket, key, upload)
        input.set_multipart_upload(doc^)
        var req = build_complete_multipart_upload_request(input)
        var sha = _sha256_hex_of(req.body)
        var resp = _send_streamed(
            self._transport,
            self._clock,
            self._reactor,
            store,
            op,
            bucket,
            key,
            req,
            resolve_complete_multipart_upload_endpoint(self._rules, self._endpoint_config, input),
            BytesBody.from_bytes(req.body.copy()),
            AwsPayloadSigning.precomputed(sha),
            conditions,
        )
        var res = self._small_answer(resp^, op, bucket, key, precond)
        var out = parse_complete_multipart_upload_response(res^.into_response())
        if not out.e_tag or out.e_tag.value().byte_length() == 0:
            raise s3_malformed(op, bucket, key, "a success without an ETag")
        var etag = out.e_tag.value().copy()
        return ObjectMeta(key, Int64(total), etag.copy(), Int64(-1), etag^)

    def _abort_upload[
        C2: Connector, T: AwsCredsSource, K2: AwsClock & Movable & Deinitable
    ](
        mut self,
        mut store: S3Store[Self.RT, C2, T, K2],
        bucket: String,
        key: String,
        upload: String,
    ):
        """AbortMultipartUpload, on the way out of a failed upload: its
        answer and its failure are not raised, so the error that caused it
        is. An upload an abort did not reach costs storage until a bucket
        lifecycle rule ends it."""
        try:
            self.abort_upload(store, bucket, key, upload)
        except:
            pass

    # ---- the multipart verbs (objectstore's MultipartStore) -----------------

    def upload_part[
        C2: Connector, T: AwsCredsSource, K2: AwsClock & Movable & Deinitable, B: ChunkSource
    ](
        mut self,
        mut store: S3Store[Self.RT, C2, T, K2],
        bucket: String,
        key: String,
        upload: String,
        number: Int,
        chunk_bytes: Int,
        mut body: B,
    ) raises -> String:
        """UploadPart `number` of the upload `upload` of `key` from `body`,
        drawn into the pieces: the part's ETag (module header, THE MULTIPART
        VERBS). A body longer than the pieces hold (`part_bytes()`) raises
        TOO_LARGE and nothing is sent. Raises MALFORMED for a number outside
        1..10000 or `chunk_bytes` below 1, NOT_FOUND for an upload S3 does
        not hold open, and the body's error unchanged."""
        var verb = String("UploadPart s3://") + bucket + "/" + key
        check_chunk_bytes(chunk_bytes, verb)
        check_part_number(number, key)
        self._pieces_ready()
        var drawn = self._fill(chunk_bytes, body, verb)
        if not drawn[1]:
            # The pieces are full: the body must end here.
            var probe = List[UInt8](length=1, fill=0)
            if check_source_count(body.read_chunk(Span(probe)), 1, verb) > 0:
                raise StoreError.too_large(
                    verb + ": a part longer than the " + String(self._config.streams.part_bytes())
                    + " bytes of the pieces it is drawn into"
                ).to_error()
        var unused = Sha256()
        var sent = self._upload_part(store, bucket, key, upload, number, drawn[0], False, unused, False)
        return sent[0].copy()

    def complete_upload[
        C2: Connector, T: AwsCredsSource, K2: AwsClock & Movable & Deinitable
    ](
        mut self,
        mut store: S3Store[Self.RT, C2, T, K2],
        bucket: String,
        key: String,
        upload: String,
        parts: List[CompletedPart],
        precond: WritePrecondition,
    ) raises -> ObjectMeta:
        """CompleteMultipartUpload of `parts`, in that order, under
        `precond`: the object's ETag (S3's answer does not state its size:
        -1). Raises INVALID_PART for an empty list or one not in ascending
        order (nothing is sent) and for a part S3 does not hold with that
        ETag; NOT_FOUND for an upload S3 does not hold open, or an
        `if_match` on a key with no object; ALREADY_EXISTS, PRECONDITION and
        CONFLICT as `put` does. A refused completion leaves the upload
        open."""
        check_completed_order(parts, key)
        var conditions = _precondition_headers(precond, self._config, "CompleteMultipartUpload", bucket, key)
        var listed = List[S3CompletedPart]()
        for i in range(len(parts)):
            var p = S3CompletedPart()
            p.set_part_number(Int32(parts[i].number))
            p.set_e_tag(parts[i].etag.copy())
            listed.append(p^)
        return self._complete_upload(store, bucket, key, upload, listed^, -1, conditions, precond)

    def abort_upload[
        C2: Connector, T: AwsCredsSource, K2: AwsClock & Movable & Deinitable
    ](
        mut self,
        mut store: S3Store[Self.RT, C2, T, K2],
        bucket: String,
        key: String,
        upload: String,
    ) raises:
        """AbortMultipartUpload: the upload and every part it holds are
        dropped. Raises NOT_FOUND for an upload S3 does not hold open."""
        var op = String("AbortMultipartUpload")
        var input = S3AbortMultipartUploadRequest(bucket, key, upload)
        var resp = _send_streamed(
            self._transport,
            self._clock,
            self._reactor,
            store,
            op,
            bucket,
            key,
            build_abort_multipart_upload_request(input),
            resolve_abort_multipart_upload_endpoint(self._rules, self._endpoint_config, input),
            EmptyBody.new(),
            AwsPayloadSigning.hashed(),
            List[Header](),
        )
        if resp.is_error():
            var res = resp.error_result()
            var info = aws_xml_error_info(res.status, res.body, String(""))
            raise s3_store_error(op, bucket, key, res.status, info.code, info.message)


def _check_whole(mut whole: Sha256, named: Array[UInt8, 32], bucket: String, key: String) raises:
    """Refuse a body whose SHA-256, `whole` over all of it, is not `named`
    (BAD_DIGEST): nothing was stored, and the upload is aborted."""
    var got = Array[UInt8, 32](fill=0)
    whole.finalize_into(Span(got))
    for i in range(32):
        if got[i] != named[i]:
            raise StoreError.bad_digest(
                String("PutObject s3://") + bucket + "/" + key + ": the body's SHA-256 is "
                + hex_lower_array_32(got) + ", not the " + hex_lower_array_32(named)
                + " it was named by; nothing was stored"
            ).to_error()
