# =============================================================================
# uploads.mojo -- multipart uploads, and DeleteObjects
# =============================================================================
#
# MULTIPART. CreateMultipartUpload (`POST ?uploads`) opens an upload in the
# store and answers its id. UploadPart (`PUT ?partNumber=N&uploadId=U`)
# streams its body into the store as PutObject does, N from 1 to 10000 (else
# 400 InvalidArgument), and answers the part's ETag. CompleteMultipartUpload
# (`POST ?uploadId=U`) reads its part list (xml_bodies.mojo), takes If-Match
# and If-None-Match as PutObject does, and answers the object's ETag.
# AbortMultipartUpload (`DELETE ?uploadId=U`) answers 204. An upload the
# store does not know is 404 NoSuchUpload; a part the list names that the
# upload has not got, or with another ETag, is 400 InvalidPart, from the
# store. The store, not this server, holds the parts.
#
# DELETEOBJECTS (`POST ?delete`). S3 requires the body's checksum, so a
# request without an x-amz-checksum-* header is 400 InvalidRequest. Each key
# is deleted in the order asked (a key that is not there is deleted, as S3
# says); a key the store cannot hold, or a delete the store refuses, is
# that key's Error in the answer, and the others go on.
# =============================================================================

from aws_core import Header, SigV4ChunkChain
from http_core.codec.types import HttpResponse
from http_server.request_body import RequestBodyReader
from objectstore.refined_store import MULTIPART_MAX_PARTS, RefinedStore, UploadId
from objectstore.path import Path
from objectstore.types import ObjectMeta

from .auth import S3Signed
from .body import ALGO_NONE, RequestBody, body_check, read_whole
from .config import S3ServerConfig
from .objects import body_refusal, empty_answer, write_precondition, xml_answer
from .request import S3Query, key_path
from .s3_error import S3Error, store_refusal
from .xml_bodies import (
    DeleteOutcome,
    complete_document,
    delete_result_document,
    initiate_document,
    parse_complete,
    parse_delete,
)


def create_upload[S: RefinedStore](store: S, config: S3ServerConfig, key: String) raises S3Error -> HttpResponse:
    """CreateMultipartUpload (module header)."""
    var path = key_path(key)
    var upload: UploadId
    try:
        upload = store.create_upload(path)
    except e:
        raise store_refusal(String(e), False)
    try:
        return xml_answer(initiate_document(config.bucket, key, upload.text))
    except:
        raise S3Error.internal()


def part_number(query: S3Query) raises S3Error -> Int:
    """The partNumber of an UploadPart, 1 to 10000."""
    var text = query.value_or(String("partNumber"), String(""))
    var b = text.as_bytes()
    var n = 0
    if len(b) == 0 or len(b) > 5:
        n = -1
    for i in range(len(b)):
        if n < 0:
            break
        if b[i] < UInt8(ord("0")) or b[i] > UInt8(ord("9")):
            n = -1
            break
        n = n * 10 + Int(b[i]) - ord("0")
    if n < 1 or n > MULTIPART_MAX_PARTS:
        raise S3Error.invalid_argument(String("Part number must be an integer between 1 and 10000, inclusive"))
    return n


def upload_part[S: RefinedStore](
    store: S,
    config: S3ServerConfig,
    key: String,
    query: S3Query,
    headers: List[Header],
    signed: S3Signed,
    mut reader: RequestBodyReader,
) raises S3Error -> HttpResponse:
    """UploadPart (module header)."""
    var path = key_path(key)
    var number = part_number(query)
    var upload = UploadId(query.value_or(String("uploadId"), String("")))
    var check = body_check(headers, signed.payload, True)
    var body = RequestBody(
        reader, check^, config.piece_bytes, Optional[SigV4ChunkChain](signed.verified.chunk_chain())
    )
    var etag: String
    try:
        etag = store.upload_part(path, upload, number, config.piece_bytes, body)
    except e:
        raise body_refusal(body, String(e), True)
    var r = empty_answer(200)
    r.headers[String("etag")] = etag
    return r^


def complete_upload[S: RefinedStore](
    store: S,
    config: S3ServerConfig,
    key: String,
    query: S3Query,
    headers: List[Header],
    signed: S3Signed,
    mut reader: RequestBodyReader,
) raises S3Error -> HttpResponse:
    """CompleteMultipartUpload (module header)."""
    var path = key_path(key)
    var precond = write_precondition(headers)
    var upload = UploadId(query.value_or(String("uploadId"), String("")))
    var check = body_check(headers, signed.payload, False)
    var body = RequestBody(reader, check^, config.piece_bytes, Optional[SigV4ChunkChain]())
    var parts = parse_complete(read_whole(body, config.max_xml_bytes))
    var meta: ObjectMeta
    try:
        meta = store.complete_upload(path, upload, parts, precond)
    except e:
        raise store_refusal(String(e), True)
    try:
        return xml_answer(complete_document(config.bucket, key, meta.etag))
    except:
        raise S3Error.internal()


def abort_upload[S: RefinedStore](store: S, key: String, query: S3Query) raises S3Error -> HttpResponse:
    """AbortMultipartUpload (module header)."""
    var path = key_path(key)
    try:
        store.abort_upload(path, UploadId(query.value_or(String("uploadId"), String(""))))
    except e:
        raise store_refusal(String(e), True)
    return empty_answer(204)


def delete_objects[S: RefinedStore](
    store: S,
    config: S3ServerConfig,
    headers: List[Header],
    signed: S3Signed,
    mut reader: RequestBodyReader,
) raises S3Error -> HttpResponse:
    """DeleteObjects (module header)."""
    var check = body_check(headers, signed.payload, False)
    if check.checksum_algo == ALGO_NONE:
        raise S3Error(
            String("InvalidRequest"),
            String("Missing required header for this request: Content-MD5 or x-amz-checksum-*"),
        )
    var body = RequestBody(reader, check^, config.piece_bytes, Optional[SigV4ChunkChain]())
    var request = parse_delete(read_whole(body, config.max_xml_bytes))
    var outcomes = List[DeleteOutcome]()
    for key in request.keys:
        var path: Path
        try:
            path = key_path(key)
        except e:
            outcomes.append(DeleteOutcome(key, e.code, e.message))
            continue
        try:
            store.delete(path)
            outcomes.append(DeleteOutcome(key, String(""), String("")))
        except e:
            var refusal = store_refusal(String(e), False)
            outcomes.append(DeleteOutcome(key, refusal.code, refusal.message))
    try:
        return xml_answer(delete_result_document(outcomes, request.quiet))
    except:
        raise S3Error.internal()
