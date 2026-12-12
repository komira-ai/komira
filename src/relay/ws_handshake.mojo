# =============================================================================
# src/relay/ws_handshake.mojo
#   The relay's opening handshake, server side: the connect request's checks
#   with its ticket read from the subprotocols, and the 101 and error
#   responses. The accept key and the header readers are websocket's.
# =============================================================================
#
# The upgrade request head is the only request the relay parses on this
# listener. It reads the key and the ticket; the ticket's checks are
# relay_ticket's. After the 101 the relay never parses a payload.
#
# Bytes cross the public surface as String and List[UInt8]; no pointer type
# appears in it.
# =============================================================================

from websocket import header_elements, header_value, is_websocket_key


# =============================================================================
# The connect request (docs/design/environment_relay.md,
# section 4.3, rows 1 to 3). The request has this shape:
#     GET /v1/connect HTTP/1.1
#     Upgrade: websocket
#     Connection: Upgrade
#     Sec-WebSocket-Key: <base64 of 16 bytes>
#     Sec-WebSocket-Version: 13
#     Sec-WebSocket-Protocol: komira-relay.v1, ticket.<JWS>
#
# The ticket rides in the subprotocol list because a browser cannot set
# `Authorization` on a WebSocket and a query string is logged; the query
# string is ignored. `Origin` is not checked.
# =============================================================================
comptime RELAY_SUBPROTOCOL: String = "komira-relay.v1"
comptime _TICKET_PREFIX: String = "ticket."
comptime CONNECT_PATH: String = "/v1/connect"


@fieldwise_init
struct ConnectRequest(Movable, Deinitable):
    """What the connect request carries. `code` is `ok`, or the refusal of
    the first check that failed: `bad_upgrade` (not a GET of
    `/v1/connect`, no `Upgrade: websocket`, no `upgrade` in `Connection`, or
    a `Sec-WebSocket-Key` that is not base64 of 16 bytes), `bad_version` (a
    `Sec-WebSocket-Version` other than 13) or `ticket_missing` (the
    subprotocols do not offer `komira-relay.v1` and exactly one
    `ticket.<JWS>` of 1 to `max_ticket_bytes` bytes). `ticket` is the JWS
    when `code` is `ok`, else empty."""

    var code: String
    var sec_key: String
    var ticket: String


# -----------------------------------------------------------------------------
# Byte-level string helpers over String.as_bytes() (the request head is ASCII):
# substring, find and lower case.
# -----------------------------------------------------------------------------
def _substr(s: String, start: Int, end: Int) -> String:
    """Byte-range substring [start, end) of an ASCII String."""
    var sb = s.as_bytes()
    var out = String("")
    var i = start if start > 0 else 0
    var e = end if end <= len(sb) else len(sb)
    while i < e:
        out += chr(Int(sb[i]))
        i += 1
    return out^


def _index_of(s: String, needle: String) -> Int:
    """First index of `needle` in `s` (byte search), or -1."""
    var sb = s.as_bytes()
    var nb = needle.as_bytes()
    if len(nb) == 0 or len(nb) > len(sb):
        return -1
    var i = 0
    while i + len(nb) <= len(sb):
        var matched = True
        var j = 0
        while j < len(nb):
            if sb[i + j] != nb[j]:
                matched = False
                break
            j += 1
        if matched:
            return i
        i += 1
    return -1


def _to_lower(s: String) -> String:
    """ASCII lower case."""
    var sb = s.as_bytes()
    var out = String("")
    var i = 0
    while i < len(sb):
        var c = sb[i]
        if c >= UInt8(65) and c <= UInt8(90):  # 'A'..'Z'
            out += chr(Int(c) + 32)
        else:
            out += chr(Int(c))
        i += 1
    return out^


def _refuse(code: String) -> ConnectRequest:
    return ConnectRequest(code.copy(), String(""), String(""))


def parse_connect(req: String, max_ticket_bytes: Int) -> ConnectRequest:
    """Check the connect request head (the bytes up to and including the
    blank line) as section 4.3 rows 1 to 3 say, in that order, and read the
    key and the ticket. Reads no body bytes."""
    var first_nl = _index_of(req, String("\r\n"))
    if first_nl < 0:
        return _refuse("bad_upgrade")
    var parts = _substr(req, 0, first_nl).split(" ")
    if len(parts) != 3 or String(parts[0]) != "GET":
        return _refuse("bad_upgrade")
    var target = String(parts[1])
    var qpos = _index_of(target, String("?"))
    var path = target if qpos < 0 else _substr(target, 0, qpos)
    if path != CONNECT_PATH:
        return _refuse("bad_upgrade")
    if _to_lower(header_value(req, String("upgrade"))) != "websocket":
        return _refuse("bad_upgrade")
    var has_upgrade = False
    for ref e in header_elements(header_value(req, String("connection"))):
        if _to_lower(e) == "upgrade":
            has_upgrade = True
    if not has_upgrade:
        return _refuse("bad_upgrade")
    var sec_key = header_value(req, String("sec-websocket-key"))
    if not is_websocket_key(sec_key):
        return _refuse("bad_upgrade")
    if header_value(req, String("sec-websocket-version")) != "13":
        return _refuse("bad_version")

    var offers_relay = False
    var tickets = 0
    var ticket = String("")
    var prefix = len(_TICKET_PREFIX.as_bytes())
    for ref e in header_elements(
        header_value(req, String("sec-websocket-protocol"))
    ):
        if e == RELAY_SUBPROTOCOL:
            offers_relay = True
        elif _substr(e, 0, prefix) == _TICKET_PREFIX:
            tickets += 1
            ticket = _substr(e, prefix, e.byte_length())
    var n = ticket.byte_length()
    if not offers_relay or tickets != 1 or n == 0 or n > max_ticket_bytes:
        return _refuse("ticket_missing")
    return ConnectRequest(String("ok"), sec_key^, ticket^)


def build_accept_response(accept_key: String) -> List[UInt8]:
    """The RFC 6455 section 4.2.2 101 Switching Protocols response."""
    var s = String("HTTP/1.1 101 Switching Protocols\r\n")
    s += String("Upgrade: websocket\r\n")
    s += String("Connection: Upgrade\r\n")
    s += String("Sec-WebSocket-Accept: ") + accept_key + String("\r\n")
    s += String("Sec-WebSocket-Protocol: ") + RELAY_SUBPROTOCOL + "\r\n"
    s += String("\r\n")
    var bytes = s.as_bytes()
    var out = List[UInt8]()
    out.reserve(len(bytes))
    var i = 0
    while i < len(bytes):
        out.append(bytes[i])
        i += 1
    return out^


def build_reject_response(
    status_line: String, reason: String, extra_header: String = ""
) -> List[UInt8]:
    """A small HTTP error response with `reason` as a text/plain body and
    `Connection: close`, for a refused upgrade. `extra_header`, when not
    empty, is one more header line without its CRLF (`Retry-After: 5`)."""
    var body = reason
    var s = String("HTTP/1.1 ") + status_line + String("\r\n")
    s += String("Content-Type: text/plain\r\n")
    s += String("Content-Length: ") + String(len(body.as_bytes())) + String(
        "\r\n"
    )
    s += String("Connection: close\r\n")
    if extra_header.byte_length() > 0:
        s += extra_header + "\r\n"
    s += String("\r\n")
    s += body
    var bytes = s.as_bytes()
    var out = List[UInt8]()
    out.reserve(len(bytes))
    var i = 0
    while i < len(bytes):
        out.append(bytes[i])
        i += 1
    return out^
