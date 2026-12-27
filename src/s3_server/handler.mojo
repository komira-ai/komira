# =============================================================================
# handler.mojo -- one S3 request: signature, target, operation, answer
# =============================================================================
#
# `S3Handler` is an http_server `StreamedRequestDispatcher`: it is called with
# a request's head as soon as the head is parsed and pulls the body itself,
# so no body is held whole and none is read before its signature checks.
# In order:
#
#   1. the signature (auth.mojo), over the request as it was sent;
#   2. the query (each name one this server reads, else 501 NotImplemented
#      naming it) and the target (request.mojo): the root is ListBuckets
#      (501), another bucket NoSuchBucket;
#   3. the operation, from the method, the target and the query:
#        bucket  GET ?list-type=2       ListObjectsV2 (listing.mojo)
#                POST ?delete           DeleteObjects (uploads.mojo)
#        object  GET, HEAD              GetObject, HeadObject
#                PUT                    PutObject; with x-amz-copy-source
#                                       CopyObject
#                DELETE                 DeleteObject
#                POST ?uploads          CreateMultipartUpload
#                PUT ?partNumber&uploadId  UploadPart
#                POST ?uploadId         CompleteMultipartUpload
#                DELETE ?uploadId       AbortMultipartUpload
#      every other operation of S3 is 501 NotImplemented, named (the bucket
#      verbs, ListObjects version 1, ListParts, ListMultipartUploads,
#      UploadPartCopy, object versions, ACLs, tags); a method S3 has no
#      operation for is 405 MethodNotAllowed;
#   4. the answer, with `x-amz-request-id` on every one: the request's
#      number in this handler, 16 upper-case hex digits.
#
# A refusal is S3's error document (s3_error.mojo); a HEAD's refusal has no
# body (http_server's streamed round sends whatever body it is given, so the
# handler leaves it empty). Before a refusal of a request whose body was not read, up to
# `_DRAIN_BYTES` of the body are read and dropped, so the client reads the
# answer rather than a reset of the connection. The handler owns the store
# handle and the clock; it raises only when an answer cannot be written
# (http_server answers that 500).
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from aws_core import AwsClock, Header
from http_core.codec.types import HTTP_METHOD_DELETE, HTTP_METHOD_GET, HTTP_METHOD_HEAD, HTTP_METHOD_POST, HTTP_METHOD_PUT
from http_core.codec.types import HttpRequest, HttpResponse
from http_server.dispatch_streamed import StreamedRequestDispatcher
from http_server.request_body import RequestBodyReader
from objectstore.refined_store import RefinedStore

from .auth import S3Signed, authenticate, header_value
from .body import drain
from .config import S3ServerConfig
from .listing import ListRequest, list_document, list_walk
from .objects import copy_object, delete_object, get_object, put_object, xml_answer
from .request import TARGET_BUCKET, TARGET_ROOT, S3Query, S3Target, resolve_target
from .s3_error import S3Error, error_document
from .uploads import abort_upload, complete_upload, create_upload, delete_objects, upload_part

comptime _DRAIN_BYTES = 1 << 20
"""The most body bytes read and dropped before a refusal (module header)."""


def _known_query_name(name: String) -> Bool:
    """True for a query parameter this server reads (handler header, step
    2), including the presigned URL's and an SDK's `x-id`."""
    return (
        name == "continuation-token"
        or name == "delete"
        or name == "delimiter"
        or name == "encoding-type"
        or name == "fetch-owner"
        or name == "list-type"
        or name == "max-keys"
        or name == "partNumber"
        or name == "prefix"
        or name == "start-after"
        or name == "uploadId"
        or name == "uploads"
        or name == "x-id"
        or name == "X-Amz-Algorithm"
        or name == "X-Amz-Credential"
        or name == "X-Amz-Date"
        or name == "X-Amz-Expires"
        or name == "X-Amz-Security-Token"
        or name == "X-Amz-Signature"
        or name == "X-Amz-SignedHeaders"
    )


def request_id_text(n: Int) -> String:
    """`n` as 16 upper-case hex digits."""
    comptime digits = "0123456789ABCDEF"
    var out = String("")
    for i in range(16):
        var shift = (15 - i) * 4
        var d = (n >> shift) & 15
        out += digits[byte=d : d + 1]
    return out^


def error_answer(err: S3Error, resource: String, request_id: String) raises -> HttpResponse:
    """S3's answer for the refusal `err` (s3_error.mojo)."""
    var r = HttpResponse(status=Int32(err.status))
    var doc = error_document(err, resource, request_id)
    r.headers[String("content-type")] = String("application/xml")
    if err.content_range.byte_length() > 0:
        r.headers[String("content-range")] = err.content_range
    r.body.extend(Span(doc.as_bytes()))
    r.headers[String("content-length")] = String(len(r.body))
    return r^


struct S3Handler[S: RefinedStore, K: AwsClock & Movable & Deinitable](StreamedRequestDispatcher):
    """S3's REST API over the store `S`, whose verbs it calls through its own
    handle, signed for the keys of its configuration and checked against
    the clock `K` (module header)."""

    var config: S3ServerConfig
    var store: Self.S
    var clock: Self.K
    var requests: Int

    def __init__(out self, var config: S3ServerConfig, var store: Self.S, var clock: Self.K):
        self.config = config^
        self.store = store^
        self.clock = clock^
        self.requests = 0

    def dispatch_streamed[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], var req: HttpRequest, mut body: RequestBodyReader) raises -> HttpResponse:
        self.requests += 1
        var request_id = request_id_text(self.requests)
        var resp: HttpResponse
        try:
            resp = self._answer(req, body)
        except e:
            drain(body, _DRAIN_BYTES)
            resp = error_answer(e, req.path, request_id)
            if req.method.code == HTTP_METHOD_HEAD:
                # http_server sends the body it is given, even to a HEAD.
                resp.body = List[UInt8]()
                resp.headers[String("content-length")] = String("0")
        resp.headers[String("x-amz-request-id")] = request_id
        return resp^

    def _answer(mut self, req: HttpRequest, mut body: RequestBodyReader) raises S3Error -> HttpResponse:
        var headers = List[Header]()
        for kv in req.headers.items():
            headers.append(Header(kv.key.lower(), kv.value))
        var target_text = req.path
        if req.query_string.byte_length() > 0:
            target_text += "?" + req.query_string
        var signed = authenticate(req.method.name(), target_text, headers, self.config, self.clock.now_unix_seconds())
        var query = S3Query(req.query_string)
        for name in query.names:
            if not _known_query_name(name):
                raise S3Error.not_implemented(String("the query parameter ") + name)
        var host = header_value(headers, String("host"))
        var target = resolve_target(req.path, host.value() if host else String(""), self.config.virtual_host_domains)
        if target.kind == TARGET_ROOT:
            raise S3Error.not_implemented(String("ListBuckets"))
        if target.bucket != self.config.bucket:
            raise S3Error(String("NoSuchBucket"), String("The specified bucket does not exist"))
        var m = req.method.code
        if (
            m != HTTP_METHOD_GET
            and m != HTTP_METHOD_HEAD
            and m != HTTP_METHOD_PUT
            and m != HTTP_METHOD_POST
            and m != HTTP_METHOD_DELETE
        ):
            raise S3Error(String("MethodNotAllowed"), String("The specified method is not allowed against this resource."))
        if target.kind == TARGET_BUCKET:
            return self._bucket(m, query, headers, signed, body)
        return self._object(m, target, query, headers, signed, body)

    def _bucket(
        mut self, m: UInt8, query: S3Query, headers: List[Header], signed: S3Signed, mut body: RequestBodyReader
    ) raises S3Error -> HttpResponse:
        if m == HTTP_METHOD_POST and query.has(String("delete")):
            return delete_objects(self.store, self.config, headers, signed, body)
        if m == HTTP_METHOD_GET and query.has(String("uploads")):
            raise S3Error.not_implemented(String("ListMultipartUploads"))
        if m == HTTP_METHOD_GET:
            if query.value_or(String("list-type"), String("")) != "2":
                raise S3Error.not_implemented(String("ListObjects (version 1): send list-type=2"))
            var req = ListRequest(query)
            var page = list_walk(self.store, req)
            try:
                return xml_answer(list_document(self.config.bucket, req, page))
            except:
                raise S3Error.internal()
        raise S3Error.not_implemented(String("this bucket operation"))

    def _object(
        mut self,
        m: UInt8,
        target: S3Target,
        query: S3Query,
        headers: List[Header],
        signed: S3Signed,
        mut body: RequestBodyReader,
    ) raises S3Error -> HttpResponse:
        var upload = query.has(String("uploadId"))
        if query.has(String("delete")) or query.has(String("list-type")):
            raise S3Error.not_implemented(String("this object operation"))
        if m == HTTP_METHOD_GET or m == HTTP_METHOD_HEAD:
            if upload:
                raise S3Error.not_implemented(String("ListParts"))
            return get_object(self.store, self.config, target.key, headers, m == HTTP_METHOD_HEAD)
        if m == HTTP_METHOD_PUT:
            var source = header_value(headers, String("x-amz-copy-source"))
            if source:
                if upload or query.has(String("partNumber")):
                    raise S3Error.not_implemented(String("UploadPartCopy"))
                return copy_object(self.store, self.config, target.key, headers, source.value())
            if upload or query.has(String("partNumber")):
                return upload_part(self.store, self.config, target.key, query, headers, signed, body)
            return put_object(self.store, self.config, target.key, headers, signed, body)
        if m == HTTP_METHOD_POST:
            if query.has(String("uploads")):
                return create_upload(self.store, self.config, target.key)
            if upload:
                return complete_upload(self.store, self.config, target.key, query, headers, signed, body)
            raise S3Error.not_implemented(String("POST to an object other than a multipart upload's"))
        if upload:
            return abort_upload(self.store, target.key, query)
        return delete_object(self.store, target.key, headers)
