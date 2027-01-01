# =============================================================================
# app_registry_http/wire_error.mojo -- `WireError`, a refusal on the
#   registry's wire, and the JSON replies.
# =============================================================================
#
# Every reply with a status of 400 or above has a JSON body of one member,
# `error`, an object (docs/design/app_integration_framework.md, "Errors"):
#
#   {"error": {"code", "message"[, "field"][, "param"][, "current_version"]}}
#
# `field` is the RFC 6901 JSON Pointer of the request member at fault, `param`
# the query parameter at fault, and `current_version` comes with
# `version_conflict` only. A 401 carries `WWW-Authenticate`, a 405 `Allow` and
# a 503 `Retry-After`. The message never holds a token, a submitted value or a
# secret: every message here is fixed text, or a store's or the login
# service's own text that holds none.
#
# A store's `RegistryError` maps to its status by its code alone.
# =============================================================================

from app_record import RecordError
from app_registry import RegistryError
from http_core.codec.types import HttpResponse
from json import write_i64_dec, write_json_string

# The codes the wire adds to the store's (app_registry/errors.mojo) and the
# record's (app_record/src/app_record/errors.mojo).
comptime APP_NOT_FOUND: StaticString = "app_not_found"
comptime APP_RETIRED: StaticString = "app_retired"
comptime BODY_TOO_LARGE: StaticString = "body_too_large"
comptime ENVIRONMENT_MISMATCH: StaticString = "environment_mismatch"
comptime INTERNAL: StaticString = "internal"
comptime INVALID_CURSOR: StaticString = "invalid_cursor"
comptime INVALID_JSON: StaticString = "invalid_json"
comptime INVALID_PARAM: StaticString = "invalid_param"
comptime INVALID_REQUEST: StaticString = "invalid_request"
comptime INVALID_TOKEN: StaticString = "invalid_token"
comptime INVALID_VALUE: StaticString = "invalid_value"
comptime METHOD_NOT_ALLOWED: StaticString = "method_not_allowed"
comptime MISSING_FIELD: StaticString = "missing_field"
comptime MISSING_TOKEN: StaticString = "missing_token"
comptime NAME_MISMATCH: StaticString = "name_mismatch"
comptime ORGANIZATION_MISMATCH: StaticString = "organization_mismatch"
comptime PERMISSION_DENIED: StaticString = "permission_denied"
comptime ROUTE_NOT_FOUND: StaticString = "route_not_found"
comptime UNAVAILABLE: StaticString = "unavailable"
comptime UNKNOWN_FIELD: StaticString = "unknown_field"
comptime UNSUPPORTED_MEDIA_TYPE: StaticString = "unsupported_media_type"
comptime WRONG_APP: StaticString = "wrong_app"

# The `WWW-Authenticate` values of a 401 (RFC 6750 section 3.1): bare for
# missing_token, with the error for invalid_token, never with a reason.
comptime CHALLENGE_BEARER: StaticString = "Bearer"
comptime CHALLENGE_INVALID_TOKEN: StaticString = 'Bearer error="invalid_token"'

# The `Retry-After` of a 503 the registry writes itself, and its bounds.
comptime RETRY_AFTER_S: Int = 5
comptime RETRY_AFTER_MIN_S: Int = 1
comptime RETRY_AFTER_MAX_S: Int = 300


def status_of(code: String) -> Int:
    """The HTTP status of an error code; 400 for every code not named here
    (each of those is a 400 in the design's table)."""
    if code == MISSING_TOKEN or code == INVALID_TOKEN:
        return 401
    if code == PERMISSION_DENIED or code == WRONG_APP:
        return 403
    if code == ROUTE_NOT_FOUND or code == APP_NOT_FOUND or code == "version_not_found":
        return 404
    if code == METHOD_NOT_ALLOWED:
        return 405
    if code == "version_conflict" or code == "name_taken" or code == "name_retired" or code == "app_retired":
        return 409
    if code == BODY_TOO_LARGE:
        return 413
    if code == UNSUPPORTED_MEDIA_TYPE:
        return 415
    if code == INTERNAL:
        return 500
    if code == UNAVAILABLE:
        return 503
    return 400


struct WireError(Copyable, Movable, Writable):
    """A refusal on the wire: the code, a message for a person, the pointer
    or query parameter at fault (empty when none), the current version with
    version_conflict, the methods a 405 allows, and the `Retry-After` of a
    503. It writes `<status> <code>: <message>`."""

    var code: String
    var message: String
    var field: String
    var param: String
    var current_version: Optional[Int64]
    var allow: String
    var retry_after_s: Int

    def __init__(
        out self,
        code: StaticString,
        var message: String,
        *,
        var field: String = String(""),
        var param: String = String(""),
    ):
        self.code = String(code)
        self.message = message^
        self.field = field^
        self.param = param^
        self.current_version = Optional[Int64]()
        self.allow = String("")
        self.retry_after_s = RETRY_AFTER_S

    @staticmethod
    def from_store(e: RegistryError) -> WireError:
        """A store's refusal, with its code, pointer, parameter and current
        version as the store gave them."""
        var out = WireError(INVALID_VALUE, e.message.copy(), field=e.field.copy(), param=e.param.copy())
        out.code = e.code.copy()
        out.current_version = e.current_version
        return out^

    @staticmethod
    def from_record(e: RecordError, prefix: StaticString) -> WireError:
        """The record's refusal, its pointer under `prefix` (`/record` in an
        Update body, empty in a Register body)."""
        var out = WireError(INVALID_VALUE, e.message.copy(), field=String(prefix) + e.field)
        out.code = e.code.copy()
        return out^

    @staticmethod
    def not_allowed(var allow: String) -> WireError:
        """A 405 whose `Allow` lists `allow`."""
        var out = WireError(METHOD_NOT_ALLOWED, String("the path does not take this method"))
        out.allow = allow^
        return out^

    @staticmethod
    def unavailable(var message: String, retry_after_s: Int) -> WireError:
        """A 503 that asks the caller to come back after `retry_after_s`,
        held to 1 to 300 seconds."""
        var out = WireError(UNAVAILABLE, message^)
        out.retry_after_s = min(max(retry_after_s, RETRY_AFTER_MIN_S), RETRY_AFTER_MAX_S)
        return out^

    def status(self) -> Int:
        return status_of(self.code)

    def response(self) -> HttpResponse:
        """The reply: the status, the JSON error body and the headers its
        status carries."""
        var b = List[UInt8]()
        _ascii(b, '{"error":{"code":')
        write_json_string(b, self.code)
        _ascii(b, ',"message":')
        write_json_string(b, self.message)
        if self.field.byte_length() > 0:
            _ascii(b, ',"field":')
            write_json_string(b, self.field)
        if self.param.byte_length() > 0:
            _ascii(b, ',"param":')
            write_json_string(b, self.param)
        if self.current_version:
            _ascii(b, ',"current_version":')
            write_i64_dec(b, self.current_version.value())
        _ascii(b, "}}")
        var status = self.status()
        var r = json_bytes_response(status, b^)
        if self.code == MISSING_TOKEN:
            r.headers[String("www-authenticate")] = String(CHALLENGE_BEARER)
        elif self.code == INVALID_TOKEN:
            r.headers[String("www-authenticate")] = String(CHALLENGE_INVALID_TOKEN)
        elif status == 405:
            r.headers[String("allow")] = self.allow.copy()
        elif status == 503:
            r.headers[String("retry-after")] = String(self.retry_after_s)
        return r^

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.status(), " ", self.code, ": ", self.message)


def _ascii(mut buf: List[UInt8], s: StaticString):
    buf.extend(Span(s.as_bytes()))


def json_bytes_response(status: Int, var body: List[UInt8]) -> HttpResponse:
    """`status` with `body`, compact JSON, never cached."""
    var r = HttpResponse(status=Int32(status))
    r.headers[String("content-type")] = String("application/json")
    r.headers[String("cache-control")] = String("no-store")
    r.headers[String("content-length")] = String(len(body))
    r.body = body^
    return r^


def no_content() -> HttpResponse:
    """A 204 with no body."""
    var r = HttpResponse(status=Int32(204))
    r.headers[String("cache-control")] = String("no-store")
    return r^
