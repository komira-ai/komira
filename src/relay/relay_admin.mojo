# =============================================================================
# src/relay/relay_admin.mojo
#   The admin calls an app makes with its service token: publish, send, close
#   and list (docs/design/environment_relay.md, section 5).
# =============================================================================
#
#   POST /v1/publish  {"share": S, "ref": R, "cursor": C?}  -> {"delivered": n}
#   POST /v1/send     {"conn": K, "ref": R, "cursor": C?}   -> {"delivered": 0|1}
#   POST /v1/close    exactly one of {"conn": K}, {"bridge": B}, {"sub": U},
#                     {"share": S}                          -> {"closed": n}
#   GET  /v1/conns?share=&sub=&limit=&page_token=
#                     -> {"conns": [row...], "next_page_token": "..."}
#
# Each request carries `Authorization: Bearer <service token>`: the app's own
# access token from the environment's issuer (header `typ` `at+jwt`, `aud`
# this relay's audience, `sub` equal to `client_id`, which is the app's
# name). It is checked with `jose`'s `verify_jwt` against the same issuer key
# set as the tickets; a ticket is refused as a bearer token by its `typ`.
#
# An app sees only what it owns (relay_core's app-scoped calls). Every error
# is `{"code":"<reason>","message":"<fixed text>"}`, and nothing in a reply
# echoes the request or a token. The checks run in this order: the route
# (404 `no_route`), the token (401 `token_missing`, `token_invalid`,
# `token_expired`; 403 `not_an_app`), the body size (413 `body_too_large`
# over 16 KiB), the body (400 `bad_body`), each field's grammar (400
# `bad_share`, `bad_conn`, `bad_bridge`, `bad_ref`, `bad_cursor`,
# `bad_limit`, `bad_close_target`), then the share's owner (403
# `share_forbidden`).
#
# No bridge exists yet, so `close` by `bridge` checks the id and closes none.
# The table of section 5 names no code for `list`'s query: a `sub` filter
# that breaks the subject grammar is 400 `bad_body`, and a `page_token` that
# is not a connection name is 400 `bad_cursor`. A `limit` over 500 is read as
# 500; one under 1 or not a number is 400 `bad_limit`.
# =============================================================================

from http_auth.middleware import bearer_token_from_header
from http_core.codec import HttpMethod, HttpRequest, HttpResponse
from jose import ClaimPolicy, JwsVerifier, verify_jwt
from json import (
    JSON_OBJECT,
    JSON_STRING,
    JsonValue,
    parse_json_bytes,
    refuse_duplicate_keys,
    write_i64_dec,
    write_json_string,
)
from websocket import encode_close_code

from .relay_core import (
    CLOSE_BY_CONN,
    CLOSE_BY_SHARE,
    CLOSE_BY_SUB,
    ConnPage,
    RelayRegistry,
    conn_id_of_name,
)
from .relay_signal import is_signal_cursor, is_signal_ref, signal_frame
from .relay_ticket import is_app_name, is_share_id, is_subject, share_app


comptime ADMIN_MAX_BODY_BYTES: Int = 16 * 1024
comptime LIST_DEFAULT_LIMIT: Int = 100
comptime LIST_MAX_LIMIT: Int = 500
# The close code a socket gets when its app closes it.
comptime CLOSE_CODE_APP_CLOSED: UInt16 = 4002

comptime _BODY_MAX_DEPTH: Int = 4


# =============================================================================
# Section 1: replies.
# =============================================================================
def _reply(status: Int, var body: List[UInt8]) -> HttpResponse:
    var r = HttpResponse(status=Int32(status))
    r.headers[String("content-type")] = String("application/json")
    r.headers[String("cache-control")] = String("no-store")
    r.headers[String("content-length")] = String(len(body))
    r.body = body^
    return r^


def _message(status: Int) -> String:
    """The fixed message of an error reply, one per status."""
    if status == 401:
        return String("the service token was not accepted")
    if status == 403:
        return String("the token does not permit this request")
    if status == 404:
        return String("no such route")
    if status == 413:
        return String("the request body is over 16 KiB")
    return String("the request is malformed")


def admin_error(status: Int, code: String) -> HttpResponse:
    """`{"code":code,"message":<fixed text>}` with `status`; a 401 also
    carries the bare `WWW-Authenticate: Bearer` challenge."""
    var body = List[UInt8]()
    body.extend(String('{"code":').as_bytes())
    write_json_string(body, code)
    body.extend(String(',"message":').as_bytes())
    write_json_string(body, _message(status))
    body.append(UInt8(ord("}")))
    var r = _reply(status, body^)
    if status == 401:
        r.headers[String("www-authenticate")] = String("Bearer")
    return r^


def _count_reply(name: String, n: Int) -> HttpResponse:
    var body = List[UInt8]()
    body.extend(String('{"').as_bytes())
    body.extend(name.as_bytes())
    body.extend(String('":').as_bytes())
    write_i64_dec(body, Int64(n))
    body.append(UInt8(ord("}")))
    return _reply(200, body^)


def _page_reply(page: ConnPage) -> HttpResponse:
    var body = List[UInt8]()
    body.extend(String('{"conns":[').as_bytes())
    for i in range(len(page.rows)):
        ref row = page.rows[i]
        if i > 0:
            body.append(UInt8(ord(",")))
        body.extend(String('{"conn":').as_bytes())
        write_json_string(body, row.conn)
        body.extend(String(',"sub":').as_bytes())
        write_json_string(body, row.sub)
        body.extend(String(',"ticket":').as_bytes())
        write_json_string(body, row.ticket)
        body.extend(String(',"shares":[').as_bytes())
        for j in range(len(row.shares)):
            if j > 0:
                body.append(UInt8(ord(",")))
            write_json_string(body, row.shares[j])
        body.extend(String('],"opened_at":').as_bytes())
        write_i64_dec(body, row.opened_at)
        body.append(UInt8(ord("}")))
    body.extend(String('],"next_page_token":').as_bytes())
    var next = String("")
    if page.more:
        next = page.rows[len(page.rows) - 1].conn.copy()
    write_json_string(body, next)
    body.append(UInt8(ord("}")))
    return _reply(200, body^)


# =============================================================================
# Section 2: the service token.
# =============================================================================
@fieldwise_init
struct AdminCaller(Movable):
    """The outcome of the token check: `app` the caller's name when `status`
    is 0, else the error reply's status and code."""

    var status: Int
    var code: String
    var app: String


def authenticate_app(
    req: HttpRequest,
    verifier: JwsVerifier,
    token_policy: ClaimPolicy,
    now: Int64,
) -> AdminCaller:
    """Check the request's service token at `now` (see the file header)."""
    var header = req.headers.get("authorization")
    if not header:
        return AdminCaller(401, String("token_missing"), String(""))
    var token = bearer_token_from_header(header.value())
    if not token:
        return AdminCaller(401, String("token_missing"), String(""))
    var sub: String
    var client_id = Optional[String]()
    try:
        var jwt = verify_jwt(token.value(), verifier, token_policy.with_now(now))
        sub = jwt.subject.copy()
        if jwt.claims.has("client_id"):
            var c = jwt.claims.get("client_id")
            if c.kind == JSON_STRING:
                client_id = Optional[String](c.text.copy())
    except e:
        if String(e).find("has expired").or_else(-1) >= 0:
            return AdminCaller(401, String("token_expired"), String(""))
        return AdminCaller(401, String("token_invalid"), String(""))
    if not client_id or client_id.value() != sub or not is_app_name(sub):
        return AdminCaller(403, String("not_an_app"), String(""))
    return AdminCaller(0, String(""), sub^)


# =============================================================================
# Section 3: request bodies and the query string.
# =============================================================================
@fieldwise_init
struct _Body(Movable):
    """A request body read as a JSON object of string members: `ok` False
    when it is not one, has a duplicate member or names a member outside
    `allowed`. `present[i]` says whether `allowed[i]` was given, and
    `values[i]` holds it; a member that is not a string reads as given with
    `strings[i]` False."""

    var ok: Bool
    var present: List[Bool]
    var strings: List[Bool]
    var values: List[String]


def _read_body(body: List[UInt8], allowed: List[String]) -> _Body:
    var present = List[Bool]()
    var strings = List[Bool]()
    var values = List[String]()
    for _ in range(len(allowed)):
        present.append(False)
        strings.append(False)
        values.append(String(""))
    var obj: JsonValue
    try:
        obj = parse_json_bytes(body, _BODY_MAX_DEPTH)
        refuse_duplicate_keys(obj)
    except:
        return _Body(False, present^, strings^, values^)
    if obj.kind != JSON_OBJECT:
        return _Body(False, present^, strings^, values^)
    for m in range(len(obj.obj_keys)):
        var at = -1
        for i in range(len(allowed)):
            if obj.obj_keys[m] == allowed[i]:
                at = i
        if at < 0:
            return _Body(False, present^, strings^, values^)
        present[at] = True
        if obj.children[m].kind == JSON_STRING:
            strings[at] = True
            values[at] = obj.children[m].text.copy()
    return _Body(True, present^, strings^, values^)


def _hex_digit(c: UInt8) -> Int:
    if c >= UInt8(0x30) and c <= UInt8(0x39):
        return Int(c) - 0x30
    if c >= UInt8(0x61) and c <= UInt8(0x66):
        return Int(c) - 0x61 + 10
    if c >= UInt8(0x41) and c <= UInt8(0x46):
        return Int(c) - 0x41 + 10
    return -1


def _query_param(query: String, key: String) -> Optional[String]:
    """The first `key=value` of `query`, percent-decoded;
    None when the key is absent. A broken escape, or one that decodes to a
    byte outside ASCII, reads as a value no grammar accepts (a lone `%`)."""
    for ref part in query.split("&"):
        var pair = String(part)
        var eq = pair.find("=").or_else(-1)
        var name = pair if eq < 0 else String(pair[byte=0:eq])
        if name != key:
            continue
        var raw = String("") if eq < 0 else String(
            pair[byte = eq + 1 : pair.byte_length()]
        )
        var b = raw.as_bytes()
        var out = String("")
        var i = 0
        while i < len(b):
            var c = b[i]
            if c == UInt8(0x25):
                if i + 2 >= len(b):
                    return Optional[String](String("%"))
                var hi = _hex_digit(b[i + 1])
                var lo = _hex_digit(b[i + 2])
                if hi < 0 or lo < 0 or hi >= 8:
                    return Optional[String](String("%"))
                out += chr(hi * 16 + lo)
                i += 3
                continue
            out += chr(Int(c))
            i += 1
        return Optional[String](out^)
    return Optional[String]()


def _limit_of(raw: Optional[String]) -> Int:
    """The list `limit`: 100 when absent, clamped to 500, -1 when it is not
    a positive decimal integer."""
    if not raw:
        return LIST_DEFAULT_LIMIT
    var b = raw.value().as_bytes()
    if len(b) == 0 or len(b) > 9:
        return -1
    var v = 0
    for i in range(len(b)):
        if b[i] < UInt8(0x30) or b[i] > UInt8(0x39):
            return -1
        v = v * 10 + Int(b[i]) - 0x30
    if v == 0:
        return -1
    return min(v, LIST_MAX_LIMIT)


def _is_bridge_id(s: String) -> Bool:
    """`b_` and 16 lowercase hex digits."""
    var b = s.as_bytes()
    if len(b) != 18 or b[0] != UInt8(0x62) or b[1] != UInt8(0x5F):
        return False
    for i in range(2, 18):
        var c = b[i]
        if not (
            (c >= UInt8(0x30) and c <= UInt8(0x39))
            or (c >= UInt8(0x61) and c <= UInt8(0x66))
        ):
            return False
    return True


# =============================================================================
# Section 4: the calls.
# =============================================================================
def _signal_fields(
    body: _Body, ref_at: Int, cursor_at: Int
) -> Optional[String]:
    """The error code of a bad `ref` or `cursor`, or None when both hold."""
    if not body.present[ref_at]:
        return Optional[String](String("bad_body"))
    if not body.strings[ref_at] or not is_signal_ref(body.values[ref_at]):
        return Optional[String](String("bad_ref"))
    if body.present[cursor_at] and (
        not body.strings[cursor_at]
        or not is_signal_cursor(body.values[cursor_at])
    ):
        return Optional[String](String("bad_cursor"))
    return Optional[String]()


def _cursor(body: _Body, at: Int) -> Optional[String]:
    if body.present[at]:
        return Optional[String](body.values[at].copy())
    return Optional[String]()


def _publish(mut reg: RelayRegistry, app: String, req: HttpRequest) -> HttpResponse:
    var body = _read_body(req.body, ["share", "ref", "cursor"])
    if not body.ok or not body.present[0]:
        return admin_error(400, "bad_body")
    if not body.strings[0] or not is_share_id(body.values[0]):
        return admin_error(400, "bad_share")
    var bad = _signal_fields(body, 1, 2)
    if bad:
        return admin_error(400, bad.value())
    ref share = body.values[0]
    if share_app(share) != app:
        return admin_error(403, "share_forbidden")
    var frame = signal_frame(
        Optional[String](share.copy()), body.values[1], _cursor(body, 2)
    )
    return _count_reply("delivered", reg.publish(app, share, frame))


def _send(mut reg: RelayRegistry, app: String, req: HttpRequest) -> HttpResponse:
    var body = _read_body(req.body, ["conn", "ref", "cursor"])
    if not body.ok or not body.present[0]:
        return admin_error(400, "bad_body")
    var conn_id = conn_id_of_name(body.values[0]) if body.strings[0] else -1
    if conn_id < 0:
        return admin_error(400, "bad_conn")
    var bad = _signal_fields(body, 1, 2)
    if bad:
        return admin_error(400, bad.value())
    var frame = signal_frame(Optional[String](), body.values[1], _cursor(body, 2))
    return _count_reply("delivered", reg.send_signal(app, conn_id, frame))


def _close(mut reg: RelayRegistry, app: String, req: HttpRequest) -> HttpResponse:
    var body = _read_body(req.body, ["conn", "bridge", "sub", "share"])
    if not body.ok:
        return admin_error(400, "bad_body")
    var named = 0
    var at = 0
    for i in range(4):
        if body.present[i]:
            named += 1
            at = i
    if named != 1:
        return admin_error(400, "bad_close_target")
    if not body.strings[at]:
        return admin_error(400, "bad_body")
    ref value = body.values[at]
    var frame = encode_close_code(CLOSE_CODE_APP_CLOSED)
    if at == 0:
        if conn_id_of_name(value) < 0:
            return admin_error(400, "bad_conn")
        return _count_reply("closed", reg.close_where(app, CLOSE_BY_CONN, value, frame))
    if at == 1:
        if not _is_bridge_id(value):
            return admin_error(400, "bad_bridge")
        return _count_reply("closed", 0)
    if at == 2:
        return _count_reply("closed", reg.close_where(app, CLOSE_BY_SUB, value, frame))
    if not is_share_id(value):
        return admin_error(400, "bad_share")
    if share_app(value) != app:
        return admin_error(403, "share_forbidden")
    return _count_reply("closed", reg.close_where(app, CLOSE_BY_SHARE, value, frame))


def _list(reg: RelayRegistry, app: String, req: HttpRequest) -> HttpResponse:
    var share = _query_param(req.query_string, "share")
    var sub = _query_param(req.query_string, "sub")
    var token = _query_param(req.query_string, "page_token")
    var limit = _limit_of(_query_param(req.query_string, "limit"))
    if share and not is_share_id(share.value()):
        return admin_error(400, "bad_share")
    if sub and not is_subject(sub.value()):
        return admin_error(400, "bad_body")
    if limit < 0:
        return admin_error(400, "bad_limit")
    var after = 0
    if token and token.value().byte_length() > 0:
        after = conn_id_of_name(token.value())
        if after < 0:
            return admin_error(400, "bad_cursor")
    if share and share_app(share.value()) != app:
        return admin_error(403, "share_forbidden")
    return _page_reply(reg.rows(app, share, sub, after, limit))


def handle_admin(
    mut reg: RelayRegistry,
    req: HttpRequest,
    verifier: JwsVerifier,
    token_policy: ClaimPolicy,
    now: Int64,
) -> HttpResponse:
    """Answer one admin request at `now` (see the file header)."""
    var route = -1
    if req.method == HttpMethod.post():
        if req.path == "/v1/publish":
            route = 0
        elif req.path == "/v1/send":
            route = 1
        elif req.path == "/v1/close":
            route = 2
    elif req.method == HttpMethod.get() and req.path == "/v1/conns":
        route = 3
    if route < 0:
        return admin_error(404, "no_route")
    var caller = authenticate_app(req, verifier, token_policy, now)
    if caller.status != 0:
        return admin_error(caller.status, caller.code)
    if len(req.body) > ADMIN_MAX_BODY_BYTES:
        return admin_error(413, "body_too_large")
    if route == 0:
        return _publish(reg, caller.app, req)
    if route == 1:
        return _send(reg, caller.app, req)
    if route == 2:
        return _close(reg, caller.app, req)
    return _list(reg, caller.app, req)
