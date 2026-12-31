# =============================================================================
# objectstore_s3/delete.mojo -- DeleteObject under If-Match, and
# DeleteObjects: many keys in one request, each key's failure its own
# =============================================================================
#
# A DELETE UNDER IF-MATCH (`_delete_if_match`) deletes the object only if
# its ETag is the one named, in the one step S3 makes of it: 412 for another
# ETag (PRECONDITION, the object left as it was), 404 for no object
# (NOT_FOUND; a plain delete counts an absent object as deleted, this one
# does not). An empty ETag cannot be sent as a condition, and no object has
# it: a HEAD answers NOT_FOUND for no object, and PRECONDITION otherwise, as
# objectstore's in-memory store answers it. A conditional request is not
# resent after a failure that may have been applied (aws_core).
#
# A BATCH DELETE (`_delete_objects`) is DeleteObjects in quiet mode, at most
# 1000 keys a request (S3's limit), so the answer names only the keys S3
# did not delete. Each such key is one `S3DeleteFailure`: its key, S3's
# code and S3's message, in the order S3 lists them. A key S3 did not have
# is deleted, as a plain delete counts it. A failure of a request as a whole
# (a refused signature, a 5xx after the retries) raises, and the requests
# after it are not sent: the keys of earlier requests are deleted, those of
# the failed one and after it may or may not be. An answer that names a key
# the request did not ask for is refused (MALFORMED). No key, no request.
# The body carries its CRC-32 (`x-amz-checksum-crc32`), which S3 requires of
# a DeleteObjects.
# =============================================================================

from aws_core import AwsClock, AwsCredsSource
from aws_s3.aws_s3 import (
    S3Delete,
    S3DeleteObjectRequest,
    S3DeleteObjectsRequest,
    S3ObjectIdentifier,
    build_delete_object_request,
    build_delete_objects_request,
    parse_delete_objects_response,
    resolve_delete_object_endpoint,
    resolve_delete_objects_endpoint,
)
from async_rt.runtime.runtime_trait import Runtime
from http_core.transport.io_stream import Connector
from objectstore.types import StoreError

from .errors import s3_malformed
from .store import S3Store
from .store_types import _failed


comptime S3_DELETE_OBJECTS_MAX_KEYS = 1000
"""The most keys one DeleteObjects request names: S3's limit."""


@fieldwise_init
struct S3DeleteFailure(Copyable, Movable, Writable):
    """A key a batch delete did not delete: the key, S3's code for why
    (`AccessDenied`, `InternalError`, ...) and S3's message."""

    var key: String
    var code: String
    var message: String

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.key, ": ", self.code, " (", self.message, ")")


def _delete_if_match[
    RT: Runtime, C: Connector, T: AwsCredsSource, K: AwsClock & Movable & Deinitable
](
    mut store: S3Store[RT, C, T, K], bucket: String, key: String, etag: String
) raises:
    """Delete `key` only if its ETag is `etag` (module header). Raises
    NOT_FOUND for no object and PRECONDITION for another ETag."""
    var op = String("DeleteObject")
    if etag.byte_length() == 0:
        _ = store.head(bucket, key)
        raise StoreError.precondition(
            op + " s3://" + bucket + "/" + key + ": no object has the empty ETag"
        ).to_error()
    var input = S3DeleteObjectRequest(bucket, key)
    input.set_if_match(etag)
    var res = store._send(
        bucket,
        build_delete_object_request(input),
        resolve_delete_object_endpoint(store._rules, store._endpoint_config, input),
    )
    if _failed(res):
        raise store._fail(op, bucket, key, res)


def _delete_objects[
    RT: Runtime, C: Connector, T: AwsCredsSource, K: AwsClock & Movable & Deinitable
](
    mut store: S3Store[RT, C, T, K], bucket: String, keys: List[String]
) raises -> List[S3DeleteFailure]:
    """Delete every key of `keys` (module header): the keys S3 did not
    delete, each with S3's code and message; none when all were."""
    var failures = List[S3DeleteFailure]()
    var first = 0
    while first < len(keys):
        var end = min(first + S3_DELETE_OBJECTS_MAX_KEYS, len(keys))
        _delete_batch(store, bucket, keys, first, end, failures)
        first = end
    return failures^


def _delete_batch[
    RT: Runtime, C: Connector, T: AwsCredsSource, K: AwsClock & Movable & Deinitable
](
    mut store: S3Store[RT, C, T, K],
    bucket: String,
    keys: List[String],
    first: Int,
    end: Int,
    mut failures: List[S3DeleteFailure],
) raises:
    """One DeleteObjects of `keys[first:end]`, its failed keys appended to
    `failures`."""
    var op = String("DeleteObjects")
    var objects = List[S3ObjectIdentifier]()
    for i in range(first, end):
        objects.append(S3ObjectIdentifier(keys[i].copy()))
    var doc = S3Delete(objects^)
    doc.set_quiet(True)
    var input = S3DeleteObjectsRequest(bucket, doc^)
    var res = store._send(
        bucket,
        build_delete_objects_request(input),
        resolve_delete_objects_endpoint(store._rules, store._endpoint_config, input),
    )
    var where = keys[first].copy()
    if _failed(res):
        raise store._fail(op, bucket, where, res)
    var out = parse_delete_objects_response(res^.into_response())
    if not out.errors:
        return
    ref errors = out.errors.value()
    for i in range(len(errors)):
        var key = errors[i].key.value().copy() if errors[i].key else String("")
        var asked = False
        for j in range(first, end):
            if keys[j] == key:
                asked = True
                break
        if not asked:
            raise s3_malformed(op, bucket, where, "an answer naming a key not asked for: '" + key + "'")
        failures.append(
            S3DeleteFailure(
                key^,
                errors[i].code.value().copy() if errors[i].code else String(""),
                errors[i].message.value().copy() if errors[i].message else String(""),
            )
        )
