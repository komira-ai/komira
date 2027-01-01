# =============================================================================
# objectstore_s3/errors.mojo -- S3 answers as objectstore errors
# =============================================================================
#
# Every failed store verb raises an Error whose message is
#
#   StoreError[<KIND>] <Operation> s3://<bucket>/<key> status=<http>
#       [s3_code=<code>] [s3_message=<message>]
#
# on one line, the shape every objectstore conformer raises, so the
# readers built on that package match it: the leading `StoreError[<KIND>]`
# token (`store_error_kind_from_message`), `status=404` for an absent object
# and `412` / `precondition` for a lost conditional write
# (objectstore.cas_manifest's `_is_not_found` / `is_precondition`).
# Only S3's error code and message ride out, never the response body.
#
# THE KINDS (`classify_http_status`):
#
#   304                                        PRECONDITION
#   404                                        NOT_FOUND
#   401, 403                                   PERMISSION_DENIED
#   412                                        PRECONDITION
#   409 ConditionalRequestConflict             PRECONDITION
#   429, 503, or a throttling code (SlowDown)  THROTTLED
#   400 BadDigest, XAmzContentChecksumMismatch BAD_DIGEST
#   400 InvalidPart, InvalidPartOrder          INVALID_PART
#   other 5xx                                  TRANSPORT
#   other 4xx (and 416)                        MALFORMED
#
# A BAD_DIGEST is a body that is not what the checksum it was sent with
# (`x-amz-checksum-sha256`) says: S3 stored nothing. An INVALID_PART is a
# completion that names a part the upload does not hold, or holds with
# another ETag or checksum.
#
# THE 409 IS A LOST CONDITIONAL WRITE. S3 answers a conditional PutObject
# that races another conditional write on the same key with
# `409 ConditionalRequestConflict` ("A conflicting conditional operation is
# currently in progress against this resource. Please try again."). Nothing
# was written; the caller must read again and retry, which is what a 412
# asks of it too. A 409 classified as MALFORMED would end a compare-and-swap
# loop that retries only a lost precondition: the append would fail instead
# of retrying.
# tests/test_s3_conditional_store.mojo drives objectstore's
# CasManifestStore into exactly that answer. Its message carries the word
# `precondition` because that is what the CAS substrate's retry reads.
#
# A STREAMED WRITE (`put_stream`, stream.mojo) names its refusals with the
# kinds objectstore's StreamingStore gives them (`s3_write_error`): a 412 to
# a create (`If-None-Match`) is ALREADY_EXISTS, a 409
# ConditionalRequestConflict is CONFLICT (retryable: nothing was written),
# and every other answer is classified as above.
#
# A REQUEST THAT GOT NO ANSWER (`s3_send_error`, every verb, streamed or
# not) is named by how far it got, as the HTTP client recorded it by where
# it failed (`HttpClient.last_send_outcome`), never from an error's text:
#
#   the dial failed (name lookup, connect, TLS) or the URL   NOT_SENT
#   was refused
#   sent, and no byte of an answer before the request         STALLED
#   timeout (on any attempt of a retried request)
#   anything else (a reset, an answer cut short, a retried    TRANSPORT
#   request one of whose attempts was answered)
#
# A request for which no credential could be had is NOT_SENT too
# (`s3_credentials`): nothing was dialed. A body that fails after its
# answer's head arrived is TRANSPORT (`s3_transport_error`).
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from aws_core import AwsCredential, AwsCredsSource, aws_is_throttling_code
from http_client.error import HTTP_ERROR_CONNECT_FAILED, HTTP_ERROR_STALLED, HTTP_ERROR_URL_INVALID

from objectstore.types import (
    STORE_ERR_ALREADY_EXISTS,
    STORE_ERR_BAD_DIGEST,
    STORE_ERR_CONFLICT,
    STORE_ERR_INVALID_PART,
    STORE_ERR_MALFORMED,
    STORE_ERR_NOT_FOUND,
    STORE_ERR_NOT_SENT,
    STORE_ERR_PERMISSION_DENIED,
    STORE_ERR_PRECONDITION,
    STORE_ERR_STALLED,
    STORE_ERR_THROTTLED,
    STORE_ERR_TRANSPORT,
    StoreError,
    WritePrecondition,
)


comptime S3_CONDITIONAL_CONFLICT_CODE = "ConditionalRequestConflict"
"""S3's code for a conditional write that raced another one on its key."""


def _is_bad_digest(status: Int, code: String) -> Bool:
    """S3's refusal of a body that is not what its checksum says (MinIO
    names it `XAmzContentChecksumMismatch`)."""
    return status == 400 and (code == "BadDigest" or code == "XAmzContentChecksumMismatch")


def _is_invalid_part(status: Int, code: String) -> Bool:
    """S3's refusal of a completion's part list."""
    return status == 400 and (code == "InvalidPart" or code == "InvalidPartOrder")


def classify_http_status(status: Int, code: String, message: String) -> StoreError:
    """The `StoreError` of an S3 answer with HTTP `status` and S3 error
    `code` ("" when it names none). The table is the module header's."""
    if status == 304 or status == 412:
        return StoreError.precondition(message)
    if status == 409 and code == S3_CONDITIONAL_CONFLICT_CODE:
        return StoreError.precondition(message)
    if status == 404:
        return StoreError.not_found(message)
    if status == 401 or status == 403:
        return StoreError.permission_denied(message, status)
    if status == 429 or status == 503 or aws_is_throttling_code(code):
        return StoreError.throttled(message, status)
    if _is_bad_digest(status, code):
        return StoreError.bad_digest(message)
    if _is_invalid_part(status, code):
        return StoreError.invalid_part(message)
    if status >= 500 and status < 600:
        return StoreError(STORE_ERR_TRANSPORT, message, status)
    return StoreError(STORE_ERR_MALFORMED, message, status)


def store_error_kind_name(kind: UInt8) -> String:
    """The token a kind is written as inside `StoreError[...]`."""
    if kind == STORE_ERR_NOT_FOUND:
        return "NOT_FOUND"
    if kind == STORE_ERR_PERMISSION_DENIED:
        return "PERMISSION_DENIED"
    if kind == STORE_ERR_THROTTLED:
        return "THROTTLED"
    if kind == STORE_ERR_PRECONDITION:
        return "PRECONDITION"
    if kind == STORE_ERR_TRANSPORT:
        return "TRANSPORT"
    if kind == STORE_ERR_BAD_DIGEST:
        return "BAD_DIGEST"
    if kind == STORE_ERR_INVALID_PART:
        return "INVALID_PART"
    if kind == STORE_ERR_NOT_SENT:
        return "NOT_SENT"
    if kind == STORE_ERR_STALLED:
        return "STALLED"
    return "MALFORMED"


def _one_line(s: String) -> String:
    """`s` with CR and LF as spaces, so a message stays one line."""
    return s.replace("\r", " ").replace("\n", " ")


def s3_store_error(
    op: String,
    bucket: String,
    key: String,
    status: Int,
    code: String,
    message: String,
) -> Error:
    """The Error a store verb raises for an S3 answer (module header)."""
    var kind = classify_http_status(status, code, message).kind
    var msg = String("StoreError[") + store_error_kind_name(kind) + "] "
    msg += op + " s3://" + bucket + "/" + key
    msg += " status=" + String(status)
    if code.byte_length() > 0:
        msg += " s3_code=" + _one_line(code)
    if message.byte_length() > 0:
        msg += " s3_message=" + _one_line(message)
    if kind == STORE_ERR_PRECONDITION and status == 409:
        msg += " (precondition not met: a concurrent conditional write; read again and retry)"
    return Error(msg^)


def s3_write_error(
    op: String,
    bucket: String,
    key: String,
    status: Int,
    code: String,
    message: String,
    precond: WritePrecondition,
) -> Error:
    """The Error a streamed write raises for an S3 answer to the request
    that makes the object under `precond` (module header): the message of
    `s3_store_error`, its kind ALREADY_EXISTS for a refused create and
    CONFLICT for a 409 ConditionalRequestConflict."""
    var kind = classify_http_status(status, code, message).kind
    if status == 412 and precond.is_create():
        kind = STORE_ERR_ALREADY_EXISTS
    elif status == 409 and code == S3_CONDITIONAL_CONFLICT_CODE:
        kind = STORE_ERR_CONFLICT
    var msg = String("StoreError[") + StoreError.kind_name(kind) + "] "
    msg += op + " s3://" + bucket + "/" + key
    msg += " status=" + String(status)
    if code.byte_length() > 0:
        msg += " s3_code=" + _one_line(code)
    if message.byte_length() > 0:
        msg += " s3_message=" + _one_line(message)
    if kind == STORE_ERR_CONFLICT:
        msg += " (a concurrent conditional write: nothing was written; retry)"
    return Error(msg^)


def s3_send_kind(outcome: UInt8) -> UInt8:
    """The kind of a request that got no answer, from how far its client
    recorded it got (`AwsStreamingTransport.last_outcome`,
    `AwsConnectorTransport.request_outcome`; module header)."""
    if outcome == HTTP_ERROR_CONNECT_FAILED or outcome == HTTP_ERROR_URL_INVALID:
        return STORE_ERR_NOT_SENT
    if outcome == HTTP_ERROR_STALLED:
        return STORE_ERR_STALLED
    return STORE_ERR_TRANSPORT


def s3_send_error(outcome: UInt8, op: String, where: String, what: String) -> Error:
    """`StoreError[<KIND>] <op> <where>: <what>` for a request that got no
    answer, its kind `s3_send_kind(outcome)`: `what` is the HTTP client's
    error, `where` names the object or the request target."""
    var msg = String("StoreError[") + StoreError.kind_name(s3_send_kind(outcome)) + "] "
    return Error(msg + op + " " + where + ": " + _one_line(what))


def s3_credentials[
    T: AwsCredsSource, //, RT: Runtime
](mut creds: T, mut reactor: Reactor[RT.Sink], bucket: String) raises -> AwsCredential:
    """`creds`' credential for a request to `bucket`, a refresh's requests
    sent on `reactor`, the reactor of the caller's runtime `RT`; a source
    that has none raises NOT_SENT, naming why (nothing was dialed)."""
    try:
        return creds.credentials[RT](reactor)
    except e:
        raise Error(
            String("StoreError[NOT_SENT] no credential for s3://") + bucket + ": " + _one_line(String(e))
        )


def s3_transport_error(op: String, bucket: String, key: String, what: String) -> Error:
    """A TRANSPORT error for an answer whose body could not be read after
    its head arrived: `what` is the HTTP client's error."""
    return Error(
        String("StoreError[TRANSPORT] ")
        + op
        + " s3://"
        + bucket
        + "/"
        + key
        + ": "
        + _one_line(what)
    )


def s3_malformed(op: String, bucket: String, key: String, what: String) -> Error:
    """A MALFORMED error for an answer S3 should not have given (a 206
    without a Content-Range, a PutObject without an ETag)."""
    return Error(
        String("StoreError[MALFORMED] ")
        + op
        + " s3://"
        + bucket
        + "/"
        + key
        + ": "
        + _one_line(what)
    )


def store_error_kind_from_message(msg: String) -> UInt8:
    """The kind named by the FIRST `StoreError[<KIND>]` token in `msg`, or 0
    when it holds none or names a kind `s3_store_error` and `s3_send_error`
    never write (ALREADY_EXISTS, CONFLICT, TOO_LARGE, INVALID_KEY: read
    those with `StoreError.kind_of`). Only the first counts: the key follows the kind, and
    a key may itself hold `StoreError[...]`."""
    var at = msg.find("StoreError[").or_else(-1)
    if at < 0:
        return UInt8(0)
    var start = at + String("StoreError[").byte_length()
    var end = msg.find("]", start).or_else(-1)
    if end < 0:
        return UInt8(0)
    var name = String(StringSlice(unsafe_from_utf8=msg.as_bytes()[start:end]))
    if name == "NOT_FOUND":
        return STORE_ERR_NOT_FOUND
    if name == "PERMISSION_DENIED":
        return STORE_ERR_PERMISSION_DENIED
    if name == "THROTTLED":
        return STORE_ERR_THROTTLED
    if name == "PRECONDITION":
        return STORE_ERR_PRECONDITION
    if name == "TRANSPORT":
        return STORE_ERR_TRANSPORT
    if name == "MALFORMED":
        return STORE_ERR_MALFORMED
    if name == "BAD_DIGEST":
        return STORE_ERR_BAD_DIGEST
    if name == "INVALID_PART":
        return STORE_ERR_INVALID_PART
    if name == "NOT_SENT":
        return STORE_ERR_NOT_SENT
    if name == "STALLED":
        return STORE_ERR_STALLED
    return UInt8(0)
