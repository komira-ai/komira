# =============================================================================
# src/websocket/src/websocket/handshake.mojo
#   The RFC 6455 section 4 opening handshake, server side: the upgrade
#   request's checks, the accept key, and the readers of a request head's
#   headers they use.
# =============================================================================
#
# RFC 6455 section 4.2.2 has the server answer with
#   Sec-WebSocket-Accept = base64( SHA1( Sec-WebSocket-Key + GUID ) )
# where GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11". SHA-1 here is the
# handshake's fixed digest, not a security primitive; it and base64 come from
# `crypto` and `encoding`.
#
# `check_upgrade` takes a request whose `Upgrade` has the token `websocket`,
# whose `Connection` has the token `upgrade` (both among others, in any case),
# whose first `Sec-WebSocket-Version` is `13` and whose first
# `Sec-WebSocket-Key` is 16 bytes in base64, and refuses the first that is
# not, in that order. It reads no request line: the method and the path are
# the router's.
#
# A request head is the bytes up to the blank line, as a String: the request
# line, then one header field per CRLF-ended line.
#
# Bytes cross the public surface as String; no pointer type appears in it.
# =============================================================================

from crypto import sha1
from encoding import base64_decode, base64_encode


# =============================================================================
# The RFC 6455 section 4.2.2 accept key.
# =============================================================================
comptime _WS_GUID: String = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


def compute_accept_key(sec_websocket_key: String) -> String:
    """Sec-WebSocket-Accept = base64(SHA1(Sec-WebSocket-Key + GUID))."""
    var combined = sec_websocket_key + _WS_GUID
    var digest = sha1(combined.as_bytes())
    # Copy the 20-byte digest into a List so it reaches the encoder as a Span.
    var digest_list = List[UInt8]()
    digest_list.reserve(20)
    for i in range(20):
        digest_list.append(digest[i])
    return base64_encode(Span[UInt8](digest_list))


# =============================================================================
# Reading a request head's headers.
# =============================================================================
def _substr(s: String, start: Int, end: Int) -> String:
    """Byte-range substring [start, end) of an ASCII String."""
    var sb = s.as_bytes()
    var out = String("")
    for i in range(start, end):
        out += chr(Int(sb[i]))
    return out^


def _is_space(c: UInt8) -> Bool:
    """Space, tab, CR or LF."""
    return c == 32 or c == 9 or c == 13 or c == 10


def _trim(s: String) -> String:
    """Strip leading and trailing ASCII whitespace (space, tab, CR, LF)."""
    var sb = s.as_bytes()
    var lo = 0
    var hi = len(sb)
    while lo < hi and _is_space(sb[lo]):
        lo += 1
    while hi > lo and _is_space(sb[hi - 1]):
        hi -= 1
    return _substr(s, lo, hi)


def _to_lower(s: String) -> String:
    """ASCII lower case."""
    var sb = s.as_bytes()
    var out = String("")
    for i in range(len(sb)):
        var c = sb[i]
        if c >= 65 and c <= 90:  # 'A'..'Z'
            out += chr(Int(c) + 32)
        else:
            out += chr(Int(c))
    return out^


def _field_values(head: String, name_lower: String) -> List[String]:
    """The values of every header field of `head` named `name_lower` (in any
    case), each trimmed, in order."""
    var out = List[String]()
    for ref line in head.split("\r\n"):
        var line_s = String(line)
        var colon = line_s.find(":").or_else(-1)
        if colon < 0:
            continue
        if _to_lower(_trim(_substr(line_s, 0, colon))) == name_lower:
            out.append(_trim(_substr(line_s, colon + 1, line_s.byte_length())))
    return out^


def header_value(head: String, name_lower: String) -> String:
    """The values of every header field of `head` named `name_lower` (given in
    lower case, matched in any case), each trimmed, in order, joined by `, `
    (RFC 9110 section 5.3); "" when there is none."""
    var out = String("")
    var values = _field_values(head, name_lower)
    for i in range(len(values)):
        if i > 0:
            out += ", "
        out += values[i]
    return out^


def header_elements(value: String) -> List[String]:
    """The elements of a comma-separated header value, each trimmed; empty
    elements are left out."""
    var out = List[String]()
    for ref part in value.split(","):
        var e = _trim(String(part))
        if e.byte_length() > 0:
            out.append(e^)
    return out^


def is_websocket_key(key: String) -> Bool:
    """Whether `key` is a `Sec-WebSocket-Key`: 16 bytes in base64."""
    try:
        return len(base64_decode(key)) == 16
    except:
        return False


def _has_token(head: String, name_lower: String, token: String) -> Bool:
    """Whether a field of `head` named `name_lower` has `token` (lower case)
    among its comma-separated elements, in any case."""
    for ref e in header_elements(header_value(head, name_lower)):
        if _to_lower(e) == token:
            return True
    return False


def _first_value(head: String, name_lower: String) -> String:
    """The value of the first field of `head` named `name_lower`; "" when
    there is none."""
    var values = _field_values(head, name_lower)
    if len(values) == 0:
        return String("")
    return values[0].copy()


# =============================================================================
# The upgrade check.
# =============================================================================
@fieldwise_init
struct WsUpgradeRefusal(Equatable, ImplicitlyCopyable, Writable):
    """Why a request is no WebSocket upgrade: one of the values below. It
    writes its name (`NO_UPGRADE`, `BAD_KEY`, ...)."""

    var _value: Int

    comptime NO_UPGRADE = WsUpgradeRefusal(0)
    """`Upgrade` is missing or has no `websocket` token."""
    comptime NO_CONNECTION_UPGRADE = WsUpgradeRefusal(1)
    """`Connection` is missing or has no `upgrade` token."""
    comptime BAD_VERSION = WsUpgradeRefusal(2)
    """`Sec-WebSocket-Version` is missing or not `13`."""
    comptime BAD_KEY = WsUpgradeRefusal(3)
    """`Sec-WebSocket-Key` is missing or not 16 bytes in base64."""

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def __ne__(self, other: Self) -> Bool:
        return self._value != other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 0:
            writer.write("NO_UPGRADE")
        elif self._value == 1:
            writer.write("NO_CONNECTION_UPGRADE")
        elif self._value == 2:
            writer.write("BAD_VERSION")
        else:
            writer.write("BAD_KEY")


@fieldwise_init
struct WsUpgrade(Movable, Deinitable):
    """The result of `check_upgrade`: `accept_key` is the
    `Sec-WebSocket-Accept` value to answer with when `refusal` is empty;
    otherwise `refusal` names the first check that failed and `accept_key` is
    empty."""

    var accept_key: String
    var refusal: Optional[WsUpgradeRefusal]


def _refuse(refusal: WsUpgradeRefusal) -> WsUpgrade:
    return WsUpgrade(String(""), Optional(refusal))


def check_upgrade(head: String) -> WsUpgrade:
    """Check that the request head `head` is a WebSocket opening handshake,
    and give the accept key to answer with."""
    if not _has_token(head, "upgrade", "websocket"):
        return _refuse(WsUpgradeRefusal.NO_UPGRADE)
    if not _has_token(head, "connection", "upgrade"):
        return _refuse(WsUpgradeRefusal.NO_CONNECTION_UPGRADE)
    if _first_value(head, "sec-websocket-version") != "13":
        return _refuse(WsUpgradeRefusal.BAD_VERSION)
    var key = _first_value(head, "sec-websocket-key")
    if not is_websocket_key(key):
        return _refuse(WsUpgradeRefusal.BAD_KEY)
    return WsUpgrade(compute_accept_key(key), Optional[WsUpgradeRefusal]())
