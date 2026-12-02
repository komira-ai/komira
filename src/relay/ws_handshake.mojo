# =============================================================================
# src/relay/ws_handshake.mojo
#   The RFC 6455 section 4 opening handshake, server side: the accept key, the
#   share id, role and token read from the upgrade request, and the 101 and
#   error responses.
# =============================================================================
#
# RFC 6455 section 4.2.2 has the server answer with
#   Sec-WebSocket-Accept = base64( SHA1( Sec-WebSocket-Key + GUID ) )
# where GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11". SHA-1 here is the
# handshake's fixed digest, not a security primitive; it and base64 come from
# `crypto` and `encoding`.
#
# The upgrade request head is the only request the relay parses. It reads the
# routing metadata (share id, role, token) and the key; after the 101 the relay
# routes opaque frame bodies and never parses a payload.
#
# Bytes cross the public surface as String and List[UInt8]; no pointer type
# appears in it.
# =============================================================================

from crypto import sha1
from encoding import base64_encode


# =============================================================================
# Section 1: the RFC 6455 section 4.2.2 accept key.
# =============================================================================
comptime _WS_GUID: String = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


def compute_accept_key(sec_websocket_key: String) -> String:
    """Sec-WebSocket-Accept = base64(SHA1(Sec-WebSocket-Key + GUID))."""
    var combined = sec_websocket_key + _WS_GUID
    var digest = sha1(combined.as_bytes())
    # Copy the 20-byte digest into a List so it reaches the encoder as a Span.
    var digest_list = List[UInt8]()
    digest_list.reserve(20)
    var i = 0
    while i < 20:
        digest_list.append(digest[i])
        i += 1
    return base64_encode(Span[UInt8](digest_list))


# =============================================================================
# Section 2: parse the HTTP upgrade request: the request target (whose query
# carries the share id, role and token) and the Sec-WebSocket-Key header.
#
# The request has this shape:
#     GET /relay?share=<share-id>&role=<host|joiner>&token=<token> HTTP/1.1
#     Upgrade: websocket
#     Connection: Upgrade
#     Sec-WebSocket-Key: <base64 of 16 bytes>
#     Sec-WebSocket-Version: 13
#
# The path, `Connection` and `Origin` are not checked; the version is read into
# `version_ok` and nothing refuses on it; the token is read and not checked.
# =============================================================================
comptime ROLE_HOST: UInt8 = 0
comptime ROLE_JOINER: UInt8 = 1


@fieldwise_init
struct HandshakeRequest(Movable, Deinitable):
    """The routing metadata read from the upgrade request. `valid` is False when
    the request is not a well-formed WebSocket upgrade (no request line, not a
    GET, no key, `Upgrade` not `websocket`, or no share id); the relay then
    answers 400 and closes. A `role` other than `host` reads as ROLE_JOINER."""

    var valid: Bool
    var share_id: String
    var role: UInt8
    var token: String
    var sec_key: String
    var version_ok: Bool


# -----------------------------------------------------------------------------
# Byte-level string helpers over String.as_bytes() (the request head is ASCII):
# substring, find, trim and lower case.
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


def _trim(s: String) -> String:
    """Strip leading and trailing ASCII whitespace (space, tab, CR, LF)."""
    var sb = s.as_bytes()
    var n = len(sb)
    var lo = 0
    while lo < n and (
        sb[lo] == UInt8(32)
        or sb[lo] == UInt8(9)
        or sb[lo] == UInt8(13)
        or sb[lo] == UInt8(10)
    ):
        lo += 1
    var hi = n
    while hi > lo and (
        sb[hi - 1] == UInt8(32)
        or sb[hi - 1] == UInt8(9)
        or sb[hi - 1] == UInt8(13)
        or sb[hi - 1] == UInt8(10)
    ):
        hi -= 1
    return _substr(s, lo, hi)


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


def _header_value(req: String, name_lower: String) -> String:
    """Case-insensitive lookup of an HTTP header's value; "" when absent."""
    var lines = req.split("\r\n")
    for ref line in lines:
        var line_s = String(line)
        var colon = _index_of(line_s, String(":"))
        if colon < 0:
            continue
        var hname = _to_lower(_trim(_substr(line_s, 0, colon)))
        if hname == name_lower:
            return _trim(_substr(line_s, colon + 1, len(line_s.as_bytes())))
    return String("")


def _query_param(target: String, key: String) -> String:
    """The value of `key` in the `?a=b&c=d` query of a request target; "" when
    absent. No percent-decoding is done."""
    var qpos = _index_of(target, String("?"))
    if qpos < 0:
        return String("")
    var query = _substr(target, qpos + 1, len(target.as_bytes()))
    var pairs = query.split("&")
    for ref pair in pairs:
        var pair_s = String(pair)
        var eq = _index_of(pair_s, String("="))
        if eq < 0:
            continue
        if _substr(pair_s, 0, eq) == key:
            return _substr(pair_s, eq + 1, len(pair_s.as_bytes()))
    return String("")


def parse_handshake(req: String) -> HandshakeRequest:
    """Parse the upgrade request head (the bytes up to and including the blank
    line): the share id, role and token from the request target's query, the
    Sec-WebSocket-Key and the version. Reads no body bytes."""
    # The request line: METHOD SP TARGET SP VERSION.
    var first_nl = _index_of(req, String("\r\n"))
    if first_nl < 0:
        return HandshakeRequest(
            False, String(""), ROLE_JOINER, String(""), String(""), False
        )
    var request_line = _substr(req, 0, first_nl)
    var parts = request_line.split(" ")
    if len(parts) < 3:
        return HandshakeRequest(
            False, String(""), ROLE_JOINER, String(""), String(""), False
        )
    var method = String(parts[0])
    var target = String(parts[1])
    if method != "GET":
        return HandshakeRequest(
            False, String(""), ROLE_JOINER, String(""), target, False
        )

    var sec_key = _header_value(req, String("sec-websocket-key"))
    var upgrade = _header_value(req, String("upgrade")).lower()
    var version = _header_value(req, String("sec-websocket-version"))
    var version_ok = version == "13"

    var share_id = _query_param(target, String("share"))
    var role_s = _query_param(target, String("role"))
    var token = _query_param(target, String("token"))
    var role = ROLE_HOST if role_s == "host" else ROLE_JOINER

    var valid = (
        sec_key.byte_length() > 0
        and upgrade == "websocket"
        and share_id.byte_length() > 0
    )
    return HandshakeRequest(
        valid, share_id, role, token, sec_key, version_ok
    )


def build_accept_response(accept_key: String) -> List[UInt8]:
    """The RFC 6455 section 4.2.2 101 Switching Protocols response."""
    var s = String("HTTP/1.1 101 Switching Protocols\r\n")
    s += String("Upgrade: websocket\r\n")
    s += String("Connection: Upgrade\r\n")
    s += String("Sec-WebSocket-Accept: ") + accept_key + String("\r\n")
    s += String("\r\n")
    var bytes = s.as_bytes()
    var out = List[UInt8]()
    out.reserve(len(bytes))
    var i = 0
    while i < len(bytes):
        out.append(bytes[i])
        i += 1
    return out^


def build_reject_response(status_line: String, reason: String) -> List[UInt8]:
    """A small HTTP error response with `reason` as a text/plain body and
    `Connection: close`, for a refused upgrade."""
    var body = reason
    var s = String("HTTP/1.1 ") + status_line + String("\r\n")
    s += String("Content-Type: text/plain\r\n")
    s += String("Content-Length: ") + String(len(body.as_bytes())) + String(
        "\r\n"
    )
    s += String("Connection: close\r\n")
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
