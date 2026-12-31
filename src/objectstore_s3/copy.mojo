# =============================================================================
# objectstore_s3/copy.mojo -- CopyObject and UploadPartCopy: a copy S3
# makes of an object of the same bucket, no byte of it through the store
# =============================================================================
#
# Both are a PUT with no body naming the source in `x-amz-copy-source`
# (aws_core's `s3_copy_source`: `<bucket>/<key>`, the key percent-encoded),
# and the source's ETag in `x-amz-copy-source-if-match`, which S3 tests
# against the object it copies in the same step: a source with another ETag
# is answered 412 (PRECONDITION) and nothing is written.
#
# A COPY OF ANY SIZE (`copy_object`). A HEAD of the source comes first: it
# raises NOT_FOUND for no source and PRECONDITION for another ETag than the
# caller named, and gives the size and the ETag the copy is pinned to. A
# source of at most `S3Config.copy_part_bytes` (5 GiB, S3's limit for one
# copy request) is one CopyObject. A larger one is a multipart upload of the
# destination, each part an UploadPartCopy of the next `copy_part_bytes` of
# the source pinned to the same ETag, so every part is of one version; any
# failure aborts the upload, and the error that caused it is raised. A source
# replaced between the HEAD and a copy request is answered PRECONDITION,
# whether or not the caller named an ETag: nothing is written, and the copy
# may be sent again. The destination is replaced, as a plain PutObject
# replaces it.
#
# THE USER METADATA goes with the copy: CopyObject copies the source's (S3's
# default directive, COPY), and a multipart copy creates its upload with the
# user metadata the HEAD of the source answered.
#
# One copy request moves what S3 moves: the store's request deadline
# (`HttpClientConfig`) bounds each, so a copy of many gigabytes in one
# request needs a deadline that allows for it. S3 may answer a copy 200 and
# then put an `<Error>` in the body; that is a failure too, and is retried as
# a 500 is (store.mojo).
#
# These are functions of a store (`S3Store`), as the conditional store calls
# them (conditional_store.mojo); they send through its retry loop.
# =============================================================================

from aws_core import AwsClock, AwsCredsSource, s3_copy_source
from aws_s3.aws_s3 import (
    S3CopyObjectRequest,
    S3UploadPartCopyRequest,
    build_copy_object_request,
    build_upload_part_copy_request,
    parse_copy_object_response,
    parse_upload_part_copy_response,
    resolve_copy_object_endpoint,
    resolve_upload_part_copy_endpoint,
)
from async_rt.runtime.runtime_trait import Runtime
from http_core.transport.io_stream import Connector
from objectstore.types import ObjectMeta, StoreError

from .errors import s3_malformed
from .store import S3Store
from .store_types import S3UploadedPart, S3_MAX_PART_NUMBER, _failed


def _copy_object[
    RT: Runtime, C: Connector, T: AwsCredsSource, K: AwsClock & Movable & Deinitable
](
    mut store: S3Store[RT, C, T, K],
    bucket: String,
    source: String,
    source_etag: String,
    dest: String,
) raises -> ObjectMeta:
    """The object `source` of `bucket` copied to `dest` (module header),
    only if its ETag is `source_etag` when that is set: the copy's size and
    ETag. Raises NOT_FOUND naming the source for no source, PRECONDITION for
    another ETag (nothing is written), and TOO_LARGE for a source of more
    than 10000 parts of `copy_part_bytes`."""
    var meta = store.head(bucket, source)
    if source_etag.byte_length() > 0 and meta.etag != source_etag:
        raise StoreError.precondition(
            String("CopyObject s3://") + bucket + "/" + source + ": the source's ETag is "
            + meta.etag + ", not " + source_etag + "; nothing was written"
        ).to_error()
    var part_bytes = Int64(store.config().copy_part_bytes)
    if meta.size <= part_bytes:
        var etag = _copy_whole(store, bucket, source, meta.etag, dest)
        return ObjectMeta(dest, meta.size, etag.copy(), Int64(-1), etag^)
    var count = (meta.size + part_bytes - 1) // part_bytes
    if count > Int64(S3_MAX_PART_NUMBER):
        raise StoreError.too_large(
            String("CopyObject s3://") + bucket + "/" + source + ": a source of "
            + String(meta.size) + " bytes is more than " + String(S3_MAX_PART_NUMBER)
            + " parts of " + String(part_bytes) + " bytes"
        ).to_error()
    var upload = store.create_multipart_upload(bucket, dest, meta.user_metadata)
    try:
        var parts = List[S3UploadedPart]()
        var first = Int64(0)
        while first < meta.size:
            var last = min(first + part_bytes, meta.size) - 1
            var number = len(parts) + 1
            var etag = _copy_part(store, bucket, dest, upload, number, source, meta.etag, first, last)
            parts.append(S3UploadedPart(number, etag^))
            first = last + 1
        var done = store.complete_multipart_upload(bucket, dest, upload, parts)
        return ObjectMeta(dest, meta.size, done.etag.copy(), Int64(-1), done.etag.copy())
    except e:
        try:
            store.abort_multipart_upload(bucket, dest, upload)
        except:
            # The error that caused the abort is the one raised.
            pass
        raise e^


def _copy_whole[
    RT: Runtime, C: Connector, T: AwsCredsSource, K: AwsClock & Movable & Deinitable
](
    mut store: S3Store[RT, C, T, K],
    bucket: String,
    source: String,
    source_etag: String,
    dest: String,
) raises -> String:
    """One CopyObject of `source`, pinned to `source_etag`, to `dest`: the
    copy's ETag."""
    var op = String("CopyObject")
    var input = S3CopyObjectRequest(bucket, s3_copy_source(bucket, source), dest)
    if source_etag.byte_length() > 0:
        input.set_copy_source_if_match(source_etag)
    var res = store._send(
        bucket,
        build_copy_object_request(input),
        resolve_copy_object_endpoint(store._rules, store._endpoint_config, input),
    )
    if _failed(res):
        raise store._fail(op, bucket, source, res)
    var out = parse_copy_object_response(res^.into_response())
    if not out.copy_object_result or not out.copy_object_result.value().e_tag:
        raise s3_malformed(op, bucket, dest, "a success without a CopyObjectResult ETag")
    return out.copy_object_result.value().e_tag.value().copy()


def _copy_part[
    RT: Runtime, C: Connector, T: AwsCredsSource, K: AwsClock & Movable & Deinitable
](
    mut store: S3Store[RT, C, T, K],
    bucket: String,
    dest: String,
    upload: String,
    number: Int,
    source: String,
    source_etag: String,
    first: Int64,
    last: Int64,
) raises -> String:
    """UploadPartCopy of the bytes `first..last` (inclusive; all of the
    source for a `last` below 0) of `source`, only if its ETag is
    `source_etag` when that is set, as part `number` of the upload `upload`
    of `dest`: the part's ETag."""
    var op = String("UploadPartCopy")
    var input = S3UploadPartCopyRequest(bucket, s3_copy_source(bucket, source), dest, Int32(number), upload)
    if source_etag.byte_length() > 0:
        input.set_copy_source_if_match(source_etag)
    if last >= 0:
        input.set_copy_source_range(String("bytes=") + String(first) + "-" + String(last))
    var res = store._send(
        bucket,
        build_upload_part_copy_request(input),
        resolve_upload_part_copy_endpoint(store._rules, store._endpoint_config, input),
    )
    if _failed(res):
        raise store._fail(op, bucket, source, res)
    var out = parse_upload_part_copy_response(res^.into_response())
    if not out.copy_part_result or not out.copy_part_result.value().e_tag:
        raise s3_malformed(op, bucket, dest, "a success without a CopyPartResult ETag")
    return out.copy_part_result.value().e_tag.value().copy()
