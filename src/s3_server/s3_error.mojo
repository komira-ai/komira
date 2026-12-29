# =============================================================================
# s3_error.mojo -- S3's error answers: the code, its status, the document
# =============================================================================
#
# Every refusal the server answers is an `S3Error`: an S3 error code and the
# message that goes with it. The HTTP status is the code's, from one table
# (`s3_error_status`), the one S3 documents ("Error responses", "List of
# error codes"). The answer's body is S3's error document:
#
#   <?xml version="1.0" encoding="UTF-8"?>
#   <Error><Code>..</Code><Message>..</Message><Resource>..</Resource>
#   <RequestId>..</RequestId></Error>
#
# on one line after the prolog, the Resource being the request's path as it
# was sent. A refusal of the store's (`store_refusal`) is read from the
# `StoreError[<KIND>]` token objectstore's refined verbs raise, or from the
# plain text of its older verbs (`is_not_found`, `is_precondition`); each
# kind has S3's code for it, and an error the server cannot name is 500
# InternalError, whose message says nothing of the cause.
# =============================================================================

from objectstore.cas_manifest import is_not_found, is_precondition
from objectstore.types import (
    STORE_ERR_ALREADY_EXISTS,
    STORE_ERR_BAD_DIGEST,
    STORE_ERR_CONFLICT,
    STORE_ERR_INVALID_KEY,
    STORE_ERR_INVALID_PART,
    STORE_ERR_NOT_FOUND,
    STORE_ERR_PERMISSION_DENIED,
    STORE_ERR_PRECONDITION,
    STORE_ERR_THROTTLED,
    STORE_ERR_TOO_LARGE,
    StoreError,
)
from xml import XmlWriter

comptime XML_PROLOG = '<?xml version="1.0" encoding="UTF-8"?>\n'
"""The first line of every XML answer."""

comptime MSG_NO_SUCH_KEY = "The specified key does not exist."
comptime MSG_NO_SUCH_UPLOAD = (
    "The specified multipart upload does not exist. The upload ID might be invalid, or the multipart upload might"
    " have been aborted or completed."
)
comptime MSG_PRECONDITION = "At least one of the pre-conditions you specified did not hold"
comptime MSG_CONFLICT = (
    "A conflicting conditional operation is currently in progress against this resource. Please try again."
)
comptime MSG_INTERNAL = "We encountered an internal error. Please try again."
comptime MSG_INVALID_PART = (
    "One or more of the specified parts could not be found. The part might not have been uploaded, or the"
    " specified entity tag might not have matched the part's entity tag."
)


def s3_error_status(code: String) -> Int:
    """The HTTP status S3 answers `code` with; 500 for a code it does not
    list here."""
    if (
        code == "AccessDenied"
        or code == "SignatureDoesNotMatch"
        or code == "InvalidAccessKeyId"
        or code == "RequestTimeTooSkewed"
    ):
        return 403
    if code == "NoSuchKey" or code == "NoSuchBucket" or code == "NoSuchUpload":
        return 404
    if code == "MethodNotAllowed":
        return 405
    if code == "ConditionalRequestConflict":
        return 409
    if code == "MissingContentLength":
        return 411
    if code == "PreconditionFailed":
        return 412
    if code == "InvalidRange":
        return 416
    if code == "NotImplemented":
        return 501
    if code == "SlowDown":
        return 503
    if (
        code == "AuthorizationHeaderMalformed"
        or code == "AuthorizationQueryParametersError"
        or code == "BadDigest"
        or code == "EntityTooLarge"
        or code == "IncompleteBody"
        or code == "InvalidArgument"
        or code == "InvalidDigest"
        or code == "InvalidPart"
        or code == "InvalidPartOrder"
        or code == "InvalidRequest"
        or code == "InvalidURI"
        or code == "KeyTooLongError"
        or code == "MalformedXML"
        or code == "XAmzContentSHA256Mismatch"
    ):
        return 400
    return 500


struct S3Error(Copyable, Movable, Writable):
    """One refusal: S3's error `code`, its `message`, and the status the
    code has (`s3_error_status`). `content_range` is the Content-Range header
    of a 416 (`bytes */<size>`), empty otherwise."""

    var status: Int
    var code: String
    var message: String
    var content_range: String

    def __init__(out self, var code: String, var message: String):
        self.status = s3_error_status(code)
        self.code = code^
        self.message = message^
        self.content_range = String("")

    @staticmethod
    def not_implemented(what: String) -> S3Error:
        """501 NotImplemented, naming what this server does not do."""
        return S3Error(String("NotImplemented"), String("This server does not implement ") + what + ".")

    @staticmethod
    def invalid_argument(message: String) -> S3Error:
        return S3Error(String("InvalidArgument"), message)

    @staticmethod
    def internal() -> S3Error:
        return S3Error(String("InternalError"), String(MSG_INTERNAL))

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.code, ": ", self.message)


def error_document(err: S3Error, resource: String, request_id: String) raises -> String:
    """S3's error document for `err` (module header)."""
    var w = XmlWriter()
    w.start_element("Error")
    w.start_element("Code")
    w.text(err.code)
    w.end_element()
    w.start_element("Message")
    w.text(err.message)
    w.end_element()
    w.start_element("Resource")
    w.text(resource)
    w.end_element()
    w.start_element("RequestId")
    w.text(request_id)
    w.end_element()
    w.end_element()
    return String(XML_PROLOG) + w.finish()


def store_refusal(text: String, upload: Bool) -> S3Error:
    """The S3 error of a store verb's raise `text` (module header). With
    `upload`, a verb of a multipart upload: its NOT_FOUND is NoSuchUpload."""
    var kind = StoreError.kind_of(text)
    if kind == 0:
        if is_not_found(text):
            kind = STORE_ERR_NOT_FOUND
        elif is_precondition(text):
            kind = STORE_ERR_PRECONDITION
    if kind == STORE_ERR_NOT_FOUND:
        if upload:
            return S3Error(String("NoSuchUpload"), String(MSG_NO_SUCH_UPLOAD))
        return S3Error(String("NoSuchKey"), String(MSG_NO_SUCH_KEY))
    if kind == STORE_ERR_PRECONDITION or kind == STORE_ERR_ALREADY_EXISTS:
        return S3Error(String("PreconditionFailed"), String(MSG_PRECONDITION))
    if kind == STORE_ERR_CONFLICT:
        return S3Error(String("ConditionalRequestConflict"), String(MSG_CONFLICT))
    if kind == STORE_ERR_BAD_DIGEST:
        return S3Error(
            String("BadDigest"), String("The Content-MD5 or checksum value that you specified did not match what the server received.")
        )
    if kind == STORE_ERR_INVALID_PART:
        return S3Error(String("InvalidPart"), String(MSG_INVALID_PART))
    if kind == STORE_ERR_INVALID_KEY:
        return S3Error(String("KeyTooLongError"), String("Your key is too long for this server's store."))
    if kind == STORE_ERR_TOO_LARGE:
        return S3Error(String("EntityTooLarge"), String("Your proposed upload exceeds the maximum allowed size."))
    if kind == STORE_ERR_PERMISSION_DENIED:
        return S3Error(String("AccessDenied"), String("Access Denied"))
    if kind == STORE_ERR_THROTTLED:
        return S3Error(String("SlowDown"), String("Please reduce your request rate."))
    return S3Error.internal()
