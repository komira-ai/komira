# =============================================================================
# app_registry_http/request.mojo -- the shape of a request: its call, the
#   name in its path, its query parameters, its content type and its size.
# =============================================================================
#
# The routes under `/v1/apps` (docs/design/app_integration_framework.md,
# "Calls"):
#
#   POST   /v1/apps                    Register      GET  /v1/apps   List
#   PUT    /v1/apps/{name}             Update        GET  /v1/apps/{name}   Get
#   DELETE /v1/apps/{name}             Retire
#   GET    /v1/apps/{name}/versions    History
#   POST   /v1/apps/{name}/health      Report health
#
# Paths match exactly: no trailing `/`, case as written. A path that is none
# of these is route_not_found; a path that is one with a method it does not
# take (HEAD and OPTIONS included) is 405 with `Allow`. Any segment fills
# `{name}` here; its grammar is checked after the token (step 3 of the
# design's validation order), where a name that breaks it is app_not_found.
#
# Query parameters are for GET calls only. Each appears at most once; a
# repeated, empty or unknown parameter, or any parameter on a POST, PUT or
# DELETE, is invalid_param. Values are taken as sent: no value a call takes
# needs percent-decoding (digits, `true`/`false`, a base64url cursor), so an
# encoded one is refused by the value's own check.
# =============================================================================

from http_core.codec.types import HttpMethod, HttpRequest

from app_record.text import is_joined_name

from app_registry_http.wire_error import (
    APP_NOT_FOUND,
    BODY_TOO_LARGE,
    INVALID_PARAM,
    ROUTE_NOT_FOUND,
    UNSUPPORTED_MEDIA_TYPE,
    WireError,
)

# The calls.
comptime CALL_REGISTER: Int = 1
comptime CALL_LIST: Int = 2
comptime CALL_UPDATE: Int = 3
comptime CALL_GET: Int = 4
comptime CALL_RETIRE: Int = 5
comptime CALL_HISTORY: Int = 6
comptime CALL_REPORT_HEALTH: Int = 7

comptime APPS_PATH: StaticString = "/v1/apps"

# The body limits, in bytes: Register and Update, and every other call.
comptime RECORD_BODY_MAX_BYTES: Int = 262144
comptime OTHER_BODY_MAX_BYTES: Int = 65536

# The name grammar's lengths.
comptime NAME_MIN_LENGTH: Int = 2
comptime NAME_MAX_LENGTH: Int = 40


@fieldwise_init
struct Call(Copyable, Movable):
    """A matched route: the call and the `{name}` segment (empty for the
    calls on `/v1/apps`)."""

    var call: Int
    var name: String


def _segments(path: String) -> List[String]:
    var out = List[String]()
    var b = path.as_bytes()
    var start = 0
    for i in range(len(b)):
        if b[i] == UInt8(ord("/")):
            out.append(String(path[byte=start:i]))
            start = i + 1
    out.append(String(path[byte=start : len(b)]))
    return out^


def match_call(method: HttpMethod, path: String) raises WireError -> Call:
    """The call `method` and `path` name, or route_not_found, or 405 with the
    methods the path takes."""
    var parts = _segments(path)
    # "/v1/apps..." splits as ["", "v1", "apps", ...].
    if len(parts) < 3 or parts[0] != "" or parts[1] != "v1" or parts[2] != "apps":
        raise WireError(ROUTE_NOT_FOUND, String("no such path"))
    if len(parts) == 3:
        if method == HttpMethod.get():
            return Call(call=CALL_LIST, name=String(""))
        if method == HttpMethod.post():
            return Call(call=CALL_REGISTER, name=String(""))
        raise WireError.not_allowed(String("GET, POST"))
    var name = parts[3].copy()
    if name.byte_length() == 0 or len(parts) > 5:
        raise WireError(ROUTE_NOT_FOUND, String("no such path"))
    if len(parts) == 4:
        if method == HttpMethod.get():
            return Call(call=CALL_GET, name=name^)
        if method == HttpMethod.put():
            return Call(call=CALL_UPDATE, name=name^)
        if method == HttpMethod.delete():
            return Call(call=CALL_RETIRE, name=name^)
        raise WireError.not_allowed(String("DELETE, GET, PUT"))
    if parts[4] == "versions":
        if method == HttpMethod.get():
            return Call(call=CALL_HISTORY, name=name^)
        raise WireError.not_allowed(String("GET"))
    if parts[4] == "health":
        if method == HttpMethod.post():
            return Call(call=CALL_REPORT_HEALTH, name=name^)
        raise WireError.not_allowed(String("POST"))
    raise WireError(ROUTE_NOT_FOUND, String("no such path"))


def is_app_name(name: String) -> Bool:
    """True when `name` is an app name: `^[a-z][a-z0-9]*(-[a-z0-9]+)*$`, 2
    to 40 characters."""
    var n = name.byte_length()
    return n >= NAME_MIN_LENGTH and n <= NAME_MAX_LENGTH and is_joined_name(name, ord("-"))


def check_name(name: String) raises WireError:
    """Refuse a `{name}` that breaks the name grammar as app_not_found: no
    record can have it."""
    if not is_app_name(name):
        raise WireError(APP_NOT_FOUND, String("no app has this name"))


@fieldwise_init
struct QueryParam(Copyable, Movable):
    var name: String
    var value: String


def parse_query(query: String, allowed: List[String]) raises WireError -> List[QueryParam]:
    """The parameters of `query` (without its `?`), each a name in `allowed`
    with a value, each at most once; anything else is invalid_param naming
    the parameter at fault. A call that takes no parameter passes an empty
    `allowed`."""
    var out = List[QueryParam]()
    if query.byte_length() == 0:
        return out^
    var b = query.as_bytes()
    var start = 0
    for i in range(len(b) + 1):
        if i < len(b) and b[i] != UInt8(ord("&")):
            continue
        var part = String(query[byte=start:i])
        start = i + 1
        var eq = part.find("=").or_else(-1)
        var name = part.copy() if eq < 0 else String(part[byte=0:eq])
        var value = String("") if eq < 0 else String(part[byte = eq + 1 : part.byte_length()])
        if name.byte_length() == 0:
            raise WireError(INVALID_PARAM, String("a query parameter has no name"))
        var known = False
        for j in range(len(allowed)):
            if allowed[j] == name:
                known = True
        if not known:
            raise WireError(INVALID_PARAM, String("this call takes no such query parameter"), param=name^)
        for j in range(len(out)):
            if out[j].name == name:
                raise WireError(INVALID_PARAM, String("the query parameter is repeated"), param=name^)
        if value.byte_length() == 0:
            raise WireError(INVALID_PARAM, String("the query parameter is empty"), param=name^)
        out.append(QueryParam(name=name^, value=value^))
    return out^


def query_value(params: List[QueryParam], name: StaticString) -> Optional[String]:
    """The value of `name`, or None when the query does not carry it."""
    for i in range(len(params)):
        if params[i].name == name:
            return Optional[String](params[i].value.copy())
    return Optional[String]()


def _lower_ascii(s: String) -> String:
    var b = s.as_bytes()
    var out = List[UInt8]()
    for i in range(len(b)):
        var c = b[i]
        if c >= UInt8(ord("A")) and c <= UInt8(ord("Z")):
            c += 32
        out.append(c)
    return String(unsafe_from_utf8=Span(out))


def _trim_ows(s: String) -> String:
    var b = s.as_bytes()
    var start = 0
    var end = len(b)
    while start < end and (b[start] == 0x20 or b[start] == 0x09):
        start += 1
    while end > start and (b[end - 1] == 0x20 or b[end - 1] == 0x09):
        end -= 1
    return String(s[byte=start:end])


def is_json_content_type(value: String) -> Bool:
    """True for `application/json`, with an optional `; charset=utf-8`, any
    case, with optional spaces or tabs around the parts."""
    var v = _lower_ascii(value)
    var semi = v.find(";").or_else(-1)
    if semi < 0:
        return _trim_ows(v) == "application/json"
    if _trim_ows(String(v[byte=0:semi])) != "application/json":
        return False
    return _trim_ows(String(v[byte = semi + 1 : v.byte_length()])) == "charset=utf-8"


def check_body_shape(req: HttpRequest, max_bytes: Int) raises WireError:
    """Refuse a body whose content type is not JSON (415), then one over
    `max_bytes` (413). An empty body passes: the call decides what an empty
    body means."""
    if len(req.body) == 0:
        return
    var content_type = req.headers.get(String("content-type"))
    if not content_type or not is_json_content_type(content_type.value()):
        raise WireError(UNSUPPORTED_MEDIA_TYPE, String("the body must be application/json"))
    if len(req.body) > max_bytes:
        raise WireError(BODY_TOO_LARGE, String("the body is over this call's limit of ") + String(max_bytes) + " bytes")
