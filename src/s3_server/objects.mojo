# =============================================================================
# objects.mojo -- GetObject, HeadObject, PutObject, DeleteObject, CopyObject
# =============================================================================
#
# Each verb is one call of the store, with S3's headers around it.
#
# GET and HEAD answer `etag` (as the store gave it), `content-length`,
# `content-type: application/octet-stream` and `accept-ranges: bytes`, and
# `last-modified` when the store knows the time. A Range of one window
# (`bytes=a-b`, `bytes=a-`, `bytes=-n`) is 206 with its Content-Range; a
# window that starts at or past the end (a suffix of 0, any window of an
# empty object) is 416 InvalidRange with `content-range: bytes */<size>`;
# any other Range text, or `a-b` with b below a, is not a range, and the
# whole object is answered, as S3 does. If-Match that names another ETag is
# 412; If-None-Match that names the object's ETag is 304. If-Modified-Since
# and If-Unmodified-Since are NotImplemented (501): the stores keep no time
# to compare. A GET's answer is held whole until it is sent, so a window of
# more than `max_get_bytes` is NotImplemented, and the client asks for
# ranges.
#
# PUT streams the body into the store (body.mojo checks it on the way):
# If-None-Match `*` creates only, If-None-Match with an ETag refuses that
# version, If-Match writes over that version only; both headers on one write
# are NotImplemented. The answer is 200 with the object's ETag.
#
# DELETE answers 204, also for a key that is not there; with If-Match it
# deletes that version only (412 for another, 404 for none).
#
# COPY is a PUT with x-amz-copy-source `[/]<bucket>/<key>` (percent-encoded,
# `?versionId=null` allowed): a source in another bucket is NoSuchBucket, a
# copy onto itself is 400 InvalidRequest (it would change nothing, as S3
# says), x-amz-copy-source-if-match is the source's ETag the copy needs, and
# the other copy-source conditions, If-Match and If-None-Match on the
# destination, and a REPLACE metadata directive are NotImplemented: the
# store's copy takes no destination condition and keeps no metadata or
# times.
# =============================================================================

from aws_core import Header, SigV4ChunkChain
from datetime import format_http_date
from http_core.codec.types import HttpResponse
from http_server.request_body import RequestBodyReader
from objectstore.refined_store import ChunkSink, RefinedStore
from objectstore.types import STORE_ERR_MALFORMED, GetRange, ObjectMeta, StoreError, WritePrecondition

from .auth import S3Signed, header_value
from .body import RequestBody, body_check
from .config import S3ServerConfig
from .request import decimal, key_path, percent_decode
from .s3_error import S3Error, store_refusal
from .xml_bodies import copy_document


def empty_answer(status: Int) -> HttpResponse:
    """An answer of `status` with no body."""
    var r = HttpResponse(status=Int32(status))
    r.headers[String("content-length")] = String("0")
    return r^


def xml_answer(document: String) -> HttpResponse:
    """A 200 whose body is the XML `document`."""
    var r = HttpResponse(status=Int32(200))
    r.headers[String("content-type")] = String("application/xml")
    r.body.extend(Span(document.as_bytes()))
    r.headers[String("content-length")] = String(len(r.body))
    return r^


def object_headers(mut r: HttpResponse, meta: ObjectMeta) raises S3Error:
    """The headers of an object's answer: ETag, Accept-Ranges, Content-Type,
    and Last-Modified when the store keeps the time (-1 when it does not).
    A time outside the years 0000 to 9999 is 500 InternalError."""
    r.headers[String("etag")] = meta.etag
    r.headers[String("accept-ranges")] = String("bytes")
    r.headers[String("content-type")] = String("application/octet-stream")
    if meta.last_modified_unix_ms >= 0:
        try:
            r.headers[String("last-modified")] = format_http_date(Int(meta.last_modified_unix_ms // 1000))
        except:
            raise S3Error.internal()


def _bare_etag(text: String) -> String:
    """`text` trimmed, without a weak marker and its surrounding quotes."""
    var t = String(text.strip())
    if t.startswith("W/"):
        var t_cut = String(t[byte=2:])
        t = t_cut^
    if t.byte_length() >= 2 and t.startswith('"') and t.endswith('"'):
        var t_cut = String(t[byte = 1 : t.byte_length() - 1])
        t = t_cut^
    return t^


def etag_matches(header: String, etag: String) -> Bool:
    """True when the If-Match or If-None-Match value `header` (a list of
    ETags, or `*`) names `etag`."""
    var want = _bare_etag(etag)
    for item in header.split(","):
        var t = String(String(item).strip())
        if t == "*" or _bare_etag(t) == want:
            return True
    return False


comptime _RANGE_NONE: UInt8 = 0
comptime _RANGE_BOUNDED: UInt8 = 1
comptime _RANGE_FROM: UInt8 = 2
comptime _RANGE_SUFFIX: UInt8 = 3


@fieldwise_init
struct RangeSpec(Copyable, Movable):
    """A Range header read as S3 reads it (module header): `kind` and its
    numbers (`first`, `last` of `bytes=first-last`, `first` of
    `bytes=first-`, `last` holding n of `bytes=-n`)."""

    var kind: UInt8
    var first: Int
    var last: Int


def parse_range(header: Optional[String]) -> RangeSpec:
    """The window `header` asks for (module header); kind none for no
    header and for one that is not a single window."""
    var none = RangeSpec(_RANGE_NONE, 0, 0)
    if not header:
        return none^
    var text = String(header.value().strip())
    if not text.startswith("bytes="):
        return none^
    var spec = String(text[byte=6:])
    var dash = spec.find("-").or_else(-1)
    if dash < 0:
        return none^
    var a = String(spec[byte=0:dash])
    var b = String(spec[byte = dash + 1 :])
    if a.byte_length() == 0:
        var n = decimal(b.as_bytes(), 18)
        return RangeSpec(_RANGE_SUFFIX, 0, n) if n >= 0 else none^
    var first = decimal(a.as_bytes(), 18)
    if first < 0:
        return none^
    if b.byte_length() == 0:
        return RangeSpec(_RANGE_FROM, first, 0)
    var last = decimal(b.as_bytes(), 18)
    if last < 0 or last < first:
        return none^
    return RangeSpec(_RANGE_BOUNDED, first, last)


@fieldwise_init
struct Window(Copyable, Movable):
    """The bytes `[start, end)` a range selects of an object of `size`
    bytes; `satisfiable` is False when it selects none (416)."""

    var satisfiable: Bool
    var start: Int
    var end: Int
    var size: Int


def window_of(spec: RangeSpec, size: Int) -> Window:
    """The window `spec` selects of an object of `size` bytes (module
    header): the whole object for no range."""
    if spec.kind == _RANGE_NONE:
        return Window(True, 0, size, size)
    if spec.kind == _RANGE_SUFFIX:
        if spec.last == 0 or size == 0:
            return Window(False, 0, 0, size)
        return Window(True, max(0, size - spec.last), size, size)
    if spec.first >= size:
        return Window(False, 0, 0, size)
    if spec.kind == _RANGE_FROM:
        return Window(True, spec.first, size, size)
    return Window(True, spec.first, min(spec.last + 1, size), size)


def _store_range(spec: RangeSpec) raises -> Optional[GetRange]:
    """The store's form of a satisfiable-looking `spec`: a parsed range is
    one the store's constructors take (no negative number, `last` not
    before `first`, a suffix of at least one byte)."""
    if spec.kind == _RANGE_BOUNDED:
        return Optional[GetRange](GetRange.bounded(Int64(spec.first), Int64(spec.last + 1)))
    if spec.kind == _RANGE_FROM:
        return Optional[GetRange](GetRange.offset(Int64(spec.first)))
    if spec.kind == _RANGE_SUFFIX:
        return Optional[GetRange](GetRange.suffix(Int64(spec.last)))
    return Optional[GetRange]()


def _unsatisfiable(size: Int) -> S3Error:
    var err = S3Error(String("InvalidRange"), String("The requested range is not satisfiable"))
    err.content_range = String("bytes */") + String(size)
    return err^


struct _Collect(ChunkSink, Movable):
    """A GET's bytes, at most `cap` of them."""

    var bytes: List[UInt8]
    var cap: Int
    var over: Bool

    def __init__(out self, cap: Int):
        self.bytes = List[UInt8]()
        self.cap = cap
        self.over = False

    def into_bytes(deinit self) -> List[UInt8]:
        return self.bytes^

    def take_chunk[o: Origin](mut self, chunk: Span[UInt8, o]) raises:
        if len(self.bytes) + len(chunk) > self.cap:
            self.over = True
            raise Error("s3_server: the answer is larger than max_get_bytes")
        self.bytes.extend(chunk)


def _refuse_time_conditions(headers: List[Header]) raises S3Error:
    for name in [String("if-modified-since"), String("if-unmodified-since")]:
        if header_value(headers, name):
            raise S3Error.not_implemented(String("If-Modified-Since and If-Unmodified-Since: the store keeps no times"))


def _read_conditions(headers: List[Header], etag: String) raises S3Error -> Bool:
    """Apply If-Match and If-None-Match to the object of `etag`: raise 412,
    or return True when the answer is 304 Not Modified."""
    var im = header_value(headers, String("if-match"))
    if im and not etag_matches(im.value(), etag):
        raise S3Error(String("PreconditionFailed"), String("At least one of the pre-conditions you specified did not hold"))
    var inm = header_value(headers, String("if-none-match"))
    return Bool(inm) and etag_matches(inm.value(), etag)


def _not_modified(meta: ObjectMeta) raises S3Error -> HttpResponse:
    var r = empty_answer(304)
    object_headers(r, meta)
    return r^


def _head_of[S: RefinedStore](store: S, path: String) raises S3Error -> ObjectMeta:
    var p = key_path(path)
    try:
        return store.head(p)
    except e:
        raise store_refusal(String(e), False)


def get_object[S: RefinedStore](
    store: S, config: S3ServerConfig, key: String, headers: List[Header], head: Bool
) raises S3Error -> HttpResponse:
    """GetObject, or HeadObject with `head` (module header)."""
    _refuse_time_conditions(headers)
    var path = key_path(key)
    var spec = parse_range(header_value(headers, String("range")))
    if head:
        var meta = _head_of(store, key)
        if _read_conditions(headers, meta.etag):
            return _not_modified(meta)
        var w = window_of(spec, Int(meta.size))
        if not w.satisfiable:
            raise _unsatisfiable(Int(meta.size))
        return _object_answer(meta, spec, w, List[UInt8]())
    if spec.kind == _RANGE_SUFFIX and spec.last == 0:
        raise _unsatisfiable(Int(_head_of(store, key).size))
    var sink = _Collect(config.max_get_bytes)
    var meta: ObjectMeta
    try:
        meta = store.get_stream(path, _store_range(spec), config.piece_bytes, sink)
    except e:
        if sink.over:
            raise S3Error.not_implemented(
                String("a GET of more than ") + String(config.max_get_bytes) + " bytes in one answer: ask for a range"
            )
        var text = String(e)
        if spec.kind != _RANGE_NONE and StoreError.kind_of(text) == STORE_ERR_MALFORMED:
            # A window that starts past the end (resolve_window's refusal).
            raise _unsatisfiable(Int(_head_of(store, key).size))
        raise store_refusal(text, False)
    if _read_conditions(headers, meta.etag):
        return _not_modified(meta)
    var w = window_of(spec, Int(meta.size))
    if not w.satisfiable:
        raise _unsatisfiable(Int(meta.size))
    return _object_answer(meta, spec, w, sink^.into_bytes())


def _object_answer(meta: ObjectMeta, spec: RangeSpec, w: Window, var bytes: List[UInt8]) raises S3Error -> HttpResponse:
    var r = HttpResponse(status=Int32(200 if spec.kind == _RANGE_NONE else 206))
    object_headers(r, meta)
    if spec.kind != _RANGE_NONE:
        r.headers[String("content-range")] = (
            String("bytes ") + String(w.start) + "-" + String(w.end - 1) + "/" + String(w.size)
        )
    r.headers[String("content-length")] = String(w.end - w.start)
    r.body = bytes^
    return r^


def write_precondition(headers: List[Header]) raises S3Error -> WritePrecondition:
    """The precondition of a write (module header: PUT)."""
    var im = header_value(headers, String("if-match"))
    var inm = header_value(headers, String("if-none-match"))
    if im:
        if inm:
            raise S3Error.not_implemented(String("If-Match and If-None-Match on one write"))
    if inm:
        var v = String(inm.value().strip())
        if v == "*":
            return WritePrecondition.if_none_match_star()
        return WritePrecondition.if_none_match(v)
    if im:
        return WritePrecondition.if_match(String(im.value().strip()))
    return WritePrecondition.none()


def body_refusal[o: MutOrigin](body: RequestBody[o], text: String, upload: Bool) -> S3Error:
    """The answer to a store write that raised `text` while reading `body`:
    the body's own refusal when it made one, else the store's."""
    if body.failure:
        return body.failure.value().copy()
    return store_refusal(text, upload)


def put_object[S: RefinedStore](
    store: S,
    config: S3ServerConfig,
    key: String,
    headers: List[Header],
    signed: S3Signed,
    mut reader: RequestBodyReader,
) raises S3Error -> HttpResponse:
    """PutObject (module header)."""
    var path = key_path(key)
    var precond = write_precondition(headers)
    var check = body_check(headers, signed.payload, True)
    var body = RequestBody(reader, check^, config.piece_bytes, Optional[SigV4ChunkChain](signed.verified.chunk_chain()))
    var meta: ObjectMeta
    try:
        meta = store.put_stream(path, precond, config.piece_bytes, body)
    except e:
        raise body_refusal(body, String(e), False)
    var r = empty_answer(200)
    r.headers[String("etag")] = meta.etag
    return r^


def delete_object[S: RefinedStore](store: S, key: String, headers: List[Header]) raises S3Error -> HttpResponse:
    """DeleteObject (module header)."""
    var path = key_path(key)
    var im = header_value(headers, String("if-match"))
    try:
        if im:
            store.delete_if_match(path, String(im.value().strip()))
        else:
            store.delete(path)
    except e:
        raise store_refusal(String(e), False)
    return empty_answer(204)


def copy_source(text: String, bucket: String) raises S3Error -> String:
    """The source key x-amz-copy-source `text` names in `bucket` (module
    header: COPY)."""
    var spec = text
    var q = spec.find("?").or_else(-1)
    if q >= 0:
        var param = String(spec[byte = q + 1 :])
        var spec_cut = String(spec[byte=0:q])
        spec = spec_cut^
        if param != "versionId=null":
            if param.startswith("versionId="):
                raise S3Error.not_implemented(String("object versions"))
            raise S3Error.invalid_argument(String("Unsupported copy source parameter."))
    var decoded = percent_decode(spec)
    if decoded.startswith("/"):
        var decoded_cut = String(decoded[byte=1:])
        decoded = decoded_cut^
    var slash = decoded.find("/").or_else(-1)
    if slash <= 0 or slash + 1 >= decoded.byte_length():
        raise S3Error.invalid_argument(
            String("Copy Source must mention the source bucket and key: sourcebucket/sourcekey")
        )
    if String(decoded[byte=0:slash]) != bucket:
        raise S3Error(String("NoSuchBucket"), String("The specified bucket does not exist"))
    return String(decoded[byte = slash + 1 :])


def copy_object[S: RefinedStore](
    store: S, config: S3ServerConfig, key: String, headers: List[Header], source_header: String
) raises S3Error -> HttpResponse:
    """CopyObject (module header: COPY)."""
    var refused = List[String]()
    refused.append(String("x-amz-copy-source-if-modified-since"))
    refused.append(String("x-amz-copy-source-if-none-match"))
    refused.append(String("x-amz-copy-source-if-unmodified-since"))
    for name in refused:
        if header_value(headers, name):
            raise S3Error.not_implemented(name + ": the store keeps no times and copies one version")
    for name in [String("if-match"), String("if-none-match")]:
        if header_value(headers, name):
            raise S3Error.not_implemented(String("If-Match and If-None-Match on a copy's destination"))
    var directive = header_value(headers, String("x-amz-metadata-directive"))
    if directive and directive.value() != "COPY":
        raise S3Error.not_implemented(String("a REPLACE metadata directive: the store keeps no metadata"))
    var source = copy_source(source_header, config.bucket)
    if source == key:
        raise S3Error(
            String("InvalidRequest"),
            String(
                "This copy request is illegal because it is trying to copy an object to itself without changing"
                " the object's metadata, storage class, website redirect location or encryption attributes."
            ),
        )
    var source_path = key_path(source)
    var dest = key_path(key)
    var etag = String("")
    var im = header_value(headers, String("x-amz-copy-source-if-match"))
    if im:
        etag = String(im.value().strip())
    var meta: ObjectMeta
    try:
        meta = store.copy_object(source_path, etag, dest)
    except e:
        raise store_refusal(String(e), False)
    return xml_answer(copy_document(meta.etag))
