# =============================================================================
# src/relay_sdk/wire.mojo
#   The bytes of the six calls: each request the SDK writes and each reply it
#   reads (docs/design/environment_relay.md, sections 4.2 and 5). Plain JSON
#   and form encoding, so a client in another language binds to the same
#   wire.
# =============================================================================
#
# Requests (members in this order, a member left out when the value is):
#
#   POST /v1/publish  {"share":S,"ref":R,"cursor":C}
#   POST /v1/send     {"conn":K,"ref":R,"cursor":C}
#   POST /v1/bridges  {"a":J,"b":J,"idle_timeout_s":N,"max_age_s":N}
#   POST /v1/close    {"conn":K} | {"bridge":B} | {"sub":U} | {"share":S}
#   GET  /v1/conns?share=S&sub=U&limit=N&page_token=T
#   POST <issuer token URL>, the form of section 4.2 (`grant_form`)
#
# A query value and a form value keep the RFC 3986 unreserved bytes and write
# every other byte as `%XX`.
#
# Replies. A status of 400 or above raises `relay: <code>` with the `code` of
# the relay's `{"code":..,"message":..}` body; a code outside
# `[a-z0-9_]{1,64}`, or a body that is not such an object, raises
# `relay: bad_reply`, so no text from the wire but a code reaches the error.
# A success is read only with its own status (200, and 201 for `bridge`);
# any other status, or a body without the members the call returns, raises
# `relay: bad_reply`. Members the SDK does not read are ignored, so a relay
# that adds a member stays readable.
#
# ENCAPSULATION: values in and out. No pointer crosses this file's API.
# =============================================================================

from json import (
    JSON_ARRAY,
    JSON_NUMBER,
    JSON_OBJECT,
    JSON_STRING,
    JsonValue,
    parse_json_bytes,
    refuse_duplicate_keys,
    write_i64_dec,
    write_json_string,
)
from oauth import FormParams, form_encode_value

from .grant import RELAY_TICKET_TOKEN_TYPE
from .ids import (
    BridgeId,
    BridgeOptions,
    CloseTarget,
    ConnFilter,
    ConnId,
    ShareId,
    Signal,
    TicketId,
    check_subject,
)


comptime GRANT_TYPE_TOKEN_EXCHANGE: String = "urn:ietf:params:oauth:grant-type:token-exchange"
comptime SUBJECT_TOKEN_TYPE_ACCESS_TOKEN: String = "urn:ietf:params:oauth:token-type:access_token"
comptime CLIENT_ASSERTION_TYPE_JWT_BEARER: String = "urn:ietf:params:oauth:client-assertion-type:jwt-bearer"
# The largest admin reply the SDK reads, in bytes: a page of 500 rows.
comptime ADMIN_REPLY_MAX_BYTES: Int = 4 * 1024 * 1024
comptime _CODE_MAX_BYTES: Int = 64
comptime _MAX_DEPTH: Int = 8


# =============================================================================
# Section 1: requests.
# =============================================================================
def _lit(mut buf: List[UInt8], s: String):
    buf.extend(s.as_bytes())


def _member_string(mut buf: List[UInt8], name: String, value: String, first: Bool):
    if not first:
        buf.append(UInt8(ord(",")))
    write_json_string(buf, name)
    buf.append(UInt8(ord(":")))
    write_json_string(buf, value)


def _member_int(mut buf: List[UInt8], name: String, value: Int):
    buf.append(UInt8(ord(",")))
    write_json_string(buf, name)
    buf.append(UInt8(ord(":")))
    write_i64_dec(buf, Int64(value))


def _text(var buf: List[UInt8]) -> String:
    # Every byte written is ASCII or a string the caller passed as UTF-8.
    return String(unsafe_from_utf8=Span(buf))


def _signal_body(name: String, value: String, signal: Signal) -> String:
    var buf = List[UInt8]()
    buf.append(UInt8(ord("{")))
    _member_string(buf, name, value, True)
    _member_string(buf, "ref", signal.ref_, False)
    if signal.cursor:
        _member_string(buf, "cursor", signal.cursor.value(), False)
    buf.append(UInt8(ord("}")))
    return _text(buf^)


def publish_body(share: ShareId, signal: Signal) -> String:
    """`{"share":S,"ref":R,"cursor":C}`, the cursor only when given."""
    return _signal_body("share", share.value(), signal)


def send_body(conn: ConnId, signal: Signal) -> String:
    """`{"conn":K,"ref":R,"cursor":C}`, the cursor only when given."""
    return _signal_body("conn", conn.value(), signal)


def bridge_body(a: TicketId, b: TicketId, options: BridgeOptions) -> String:
    """`{"a":J,"b":J,"idle_timeout_s":N,"max_age_s":N}`, each limit only
    when given."""
    var buf = List[UInt8]()
    buf.append(UInt8(ord("{")))
    _member_string(buf, "a", a.value(), True)
    _member_string(buf, "b", b.value(), False)
    if options.idle_timeout_s:
        _member_int(buf, "idle_timeout_s", options.idle_timeout_s.value())
    if options.max_age_s:
        _member_int(buf, "max_age_s", options.max_age_s.value())
    buf.append(UInt8(ord("}")))
    return _text(buf^)


def close_body(target: CloseTarget) -> String:
    """`{"<member>":V}` with the target's one member."""
    var buf = List[UInt8]()
    buf.append(UInt8(ord("{")))
    _member_string(buf, target.member(), target.value(), True)
    buf.append(UInt8(ord("}")))
    return _text(buf^)


def list_query(filter: ConnFilter, page_token: String, limit: Int) -> String:
    """`share=S&sub=U&limit=N&page_token=T`: a filter only when set, the
    page token only when not empty, each value percent-encoded."""
    var out = String("")
    if filter.share:
        out += String("share=") + form_encode_value(filter.share.value().value()) + "&"
    if filter.sub:
        out += String("sub=") + form_encode_value(filter.sub.value()) + "&"
    out += String("limit=") + String(limit)
    if page_token.byte_length() > 0:
        out += String("&page_token=") + form_encode_value(page_token)
    return out^


def grant_form(
    *,
    audience: String,
    shares: List[ShareId],
    max_age_s: Int,
    subject_token: Optional[String],
    client_assertion: String,
) -> String:
    """The token-exchange form of section 4.2: `relay_shares` holds the
    shares space-separated (empty for none), and the subject token and its
    type are sent only when there is one."""
    var joined = String("")
    for i in range(len(shares)):
        if i > 0:
            joined += " "
        joined += shares[i].value()
    var form = FormParams()
    form.add("grant_type", GRANT_TYPE_TOKEN_EXCHANGE)
    form.add("requested_token_type", RELAY_TICKET_TOKEN_TYPE)
    form.add("audience", audience)
    form.add("relay_shares", joined)
    form.add("relay_max_age", String(max_age_s))
    if subject_token:
        form.add("subject_token", subject_token.value())
        form.add("subject_token_type", SUBJECT_TOKEN_TYPE_ACCESS_TOKEN)
    form.add("client_assertion_type", CLIENT_ASSERTION_TYPE_JWT_BEARER)
    form.add("client_assertion", client_assertion)
    return form.encode()


# =============================================================================
# Section 2: replies.
# =============================================================================
def _bad_reply() raises:
    raise Error("relay: bad_reply")


def _is_code(s: String) -> Bool:
    var b = s.as_bytes()
    if len(b) == 0 or len(b) > _CODE_MAX_BYTES:
        return False
    for i in range(len(b)):
        var c = b[i]
        if not ((c >= UInt8(ord("a")) and c <= UInt8(ord("z"))) or (c >= UInt8(ord("0")) and c <= UInt8(ord("9"))) or c == UInt8(ord("_"))):
            return False
    return True


def _object(body: String) -> Optional[JsonValue]:
    """`body` as a JSON object with no member twice, or None."""
    if body.byte_length() > ADMIN_REPLY_MAX_BYTES:
        return Optional[JsonValue]()
    var raw = List[UInt8]()
    raw.extend(body.as_bytes())
    try:
        var v = parse_json_bytes(raw, _MAX_DEPTH)
        refuse_duplicate_keys(v)
        if v.kind == JSON_OBJECT:
            return Optional[JsonValue](v^)
    except:
        pass
    return Optional[JsonValue]()


def _member(obj: JsonValue, name: String) -> Int:
    for i in range(len(obj.obj_keys)):
        if obj.obj_keys[i] == name:
            return i
    return -1


def relay_error_code(body: String) -> String:
    """The `code` of an error reply, or `bad_reply` when the body is not a
    JSON object with a string `code` in `[a-z0-9_]{1,64}`."""
    var obj = _object(body)
    if obj:
        var at = _member(obj.value(), "code")
        if at >= 0 and obj.value().children[at].kind == JSON_STRING:
            var code = obj.value().children[at].text.copy()
            if _is_code(code):
                return code^
    return String("bad_reply")


def _success(status: Int, expected: Int, body: String) raises -> JsonValue:
    """The reply's object when `status` is `expected`; raises the error of
    the file header otherwise."""
    if status >= 400:
        raise Error(String("relay: ") + relay_error_code(body))
    if status != expected:
        _bad_reply()
    var obj = _object(body)
    if not obj:
        _bad_reply()
    return obj.value().copy()


def _string(obj: JsonValue, name: String) raises -> String:
    var at = _member(obj, name)
    if at < 0 or obj.children[at].kind != JSON_STRING:
        _bad_reply()
    return obj.children[at].text.copy()


def _count(obj: JsonValue, name: String) raises -> Int64:
    """The member as a non-negative integer."""
    var at = _member(obj, name)
    if at < 0 or obj.children[at].kind != JSON_NUMBER:
        _bad_reply()
    var n: Int64
    try:
        n = obj.children[at].as_int64()
    except:
        raise Error("relay: bad_reply")
    if n < 0:
        _bad_reply()
    return n


def read_count_reply(status: Int, body: String, name: String) raises -> Int:
    """`publish`, `send` and `close`: 200 `{"<name>": n}`, n at least 0."""
    var obj = _success(status, 200, body)
    return Int(_count(obj, name))


def read_bridge_reply(status: Int, body: String) raises -> BridgeId:
    """`bridge`: 201 `{"bridge": "b_<16 hex>"}`."""
    var obj = _success(status, 201, body)
    var id = _string(obj, "bridge")
    try:
        return BridgeId(id)
    except:
        raise Error("relay: bad_reply")


struct ConnRow(Copyable, Movable):
    """One connection `list` returns. `bridge` is set while it is bridged."""

    var conn: ConnId
    var sub: String
    var ticket: TicketId
    var shares: List[ShareId]
    var opened_at: Int64
    var bridge: Optional[BridgeId]

    def __init__(
        out self,
        *,
        var conn: ConnId,
        var sub: String,
        var ticket: TicketId,
        var shares: List[ShareId],
        opened_at: Int64,
        var bridge: Optional[BridgeId],
    ):
        self.conn = conn^
        self.sub = sub^
        self.ticket = ticket^
        self.shares = shares^
        self.opened_at = opened_at
        self.bridge = bridge^


struct ConnPage(Movable):
    """A page of `list`: rows in `conn` order, and the token of the next
    page, empty on the last."""

    var conns: List[ConnRow]
    var next_page_token: String

    def __init__(out self, var conns: List[ConnRow], var next_page_token: String):
        self.conns = conns^
        self.next_page_token = next_page_token^


def _row(obj: JsonValue) raises -> ConnRow:
    """A row of a page; raises on anything but the row of the file header
    (the caller turns any raise into `bad_reply`)."""
    if obj.kind != JSON_OBJECT:
        _bad_reply()
    var sub = _string(obj, "sub")
    check_subject(sub)
    var at = _member(obj, "shares")
    if at < 0 or obj.children[at].kind != JSON_ARRAY:
        _bad_reply()
    var shares = List[ShareId]()
    ref arr = obj.children[at]
    for i in range(len(arr.children)):
        if arr.children[i].kind != JSON_STRING:
            _bad_reply()
        shares.append(ShareId(arr.children[i].text))
    var bridge = Optional[BridgeId]()
    if _member(obj, "bridge") >= 0:
        bridge = Optional[BridgeId](BridgeId(_string(obj, "bridge")))
    var opened = _member(obj, "opened_at")
    if opened < 0 or obj.children[opened].kind != JSON_NUMBER:
        _bad_reply()
    return ConnRow(
        conn=ConnId(_string(obj, "conn")),
        sub=sub^,
        ticket=TicketId(_string(obj, "ticket")),
        shares=shares^,
        opened_at=obj.children[opened].as_int64(),
        bridge=bridge^,
    )


def read_page_reply(status: Int, body: String) raises -> ConnPage:
    """`list`: 200 `{"conns": [row...], "next_page_token": T}`, each row
    `{"conn","sub","ticket","shares","opened_at","bridge"?}` with every id
    in its grammar, and T empty or a connection id."""
    var obj = _success(status, 200, body)
    try:
        var at = _member(obj, "conns")
        if at < 0 or obj.children[at].kind != JSON_ARRAY:
            _bad_reply()
        var rows = List[ConnRow]()
        ref arr = obj.children[at]
        for i in range(len(arr.children)):
            rows.append(_row(arr.children[i]))
        var next = _string(obj, "next_page_token")
        if next.byte_length() > 0:
            _ = ConnId(next)
        return ConnPage(rows^, next^)
    except:
        raise Error("relay: bad_reply")
