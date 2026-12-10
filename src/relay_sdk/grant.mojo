# =============================================================================
# src/relay_sdk/grant.mojo
#   `Grant`: a ticket the issuer minted, with what a client needs to dial the
#   relay with it (docs/design/environment_relay.md, sections 4.2 and 5.1).
# =============================================================================
#
# The issuer's token exchange answers (RFC 8693 section 2.2.1):
#
#   {"access_token": "<the ticket>",
#    "issued_token_type": "urn:komira:params:oauth:token-type:relay-ticket",
#    "token_type": "N_A", "expires_in": 60}
#
# The reply does not carry the ticket's `jti`, so `read_grant_reply` decodes
# the ticket's payload without verifying it (the relay verifies; the SDK only
# reads) for `jti` and `exp`. A 200 reply that is not a JSON object, whose
# `issued_token_type` is not the relay-ticket type, or whose `access_token` is
# not a three-part compact JWS of at most 4096 bytes whose payload is a JSON
# object with a `jti` of the ticket-id grammar and an integer `exp`, raises
# `relay: ticket_malformed`. Members the SDK does not read are ignored, in
# the reply and in the payload. Any other status raises `relay: <error>`
# with the OAuth `error` the issuer answered (`invalid_target`,
# `invalid_request`, `invalid_grant`, `invalid_client`, ...), or
# `relay: bad_reply` when the body names no known OAuth error code.
#
# A `Grant` is not Writable: printing it must not put the ticket in a log.
# The ticket leaves only through `subprotocols()`, the two entries a client
# offers in `Sec-WebSocket-Protocol`. No error text carries the ticket.
#
# ENCAPSULATION: values in and out. No pointer crosses this file's API.
# =============================================================================

from encoding import base64_url_decode_nopad
from json import JSON_NUMBER, JSON_OBJECT, JSON_STRING, JsonValue, parse_json_bytes, refuse_duplicate_keys
from oauth import oauth_error_code
from relay import RELAY_SUBPROTOCOL, TICKET_MAX_BYTES

from .ids import TicketId


# The `requested_token_type` of a grant and the `issued_token_type` of its
# reply.
comptime RELAY_TICKET_TOKEN_TYPE: String = "urn:komira:params:oauth:token-type:relay-ticket"
# How deep a grant reply or a ticket payload may nest.
comptime _MAX_DEPTH: Int = 8
# The largest grant reply the SDK reads, in bytes.
comptime GRANT_REPLY_MAX_BYTES: Int = 16 * 1024


struct Grant(Movable):
    """A ticket and how to dial the relay with it (see the file header)."""

    var _ticket: String
    var _url: String
    var _ticket_id: TicketId
    var _expires_at: Int64

    def __init__(out self, *, var ticket: String, var url: String, var ticket_id: TicketId, expires_at: Int64):
        self._ticket = ticket^
        self._url = url^
        self._ticket_id = ticket_id^
        self._expires_at = expires_at

    def url(self) -> String:
        """The URL a client dials: the relay's URL with the `wss` scheme (`ws`
        for a loopback relay) and the path `/v1/connect`."""
        return self._url.copy()

    def ticket_id(self) -> TicketId:
        """The ticket's `jti`: the handle `bridge` takes."""
        return self._ticket_id.copy()

    def expires_at(self) -> Int64:
        """The ticket's `exp`, in seconds since the epoch: dial before it."""
        return self._expires_at

    def subprotocols(self) -> List[String]:
        """What a client offers in `Sec-WebSocket-Protocol`, in order:
        `komira-relay.v1` and `ticket.<JWS>`."""
        var out = List[String]()
        out.append(String(RELAY_SUBPROTOCOL))
        out.append(String("ticket.") + self._ticket)
        return out^


def _malformed() raises:
    raise Error("relay: ticket_malformed")


def _object(bytes: List[UInt8]) raises -> JsonValue:
    """`bytes` as a JSON object with no member twice, or `ticket_malformed`."""
    var v: JsonValue
    try:
        v = parse_json_bytes(bytes, _MAX_DEPTH)
        refuse_duplicate_keys(v)
    except:
        raise Error("relay: ticket_malformed")
    if v.kind != JSON_OBJECT:
        _malformed()
    return v^


def _member(obj: JsonValue, name: String) -> Int:
    for i in range(len(obj.obj_keys)):
        if obj.obj_keys[i] == name:
            return i
    return -1


def _string(obj: JsonValue, name: String) raises -> String:
    var at = _member(obj, name)
    if at < 0 or obj.children[at].kind != JSON_STRING:
        _malformed()
    return obj.children[at].text.copy()


def _payload(ticket: String) raises -> List[UInt8]:
    """The decoded payload of a three-part compact JWS of at most 4096 bytes,
    each part non-empty."""
    var b = ticket.as_bytes()
    if len(b) == 0 or len(b) > TICKET_MAX_BYTES:
        _malformed()
    var dots = List[Int]()
    for i in range(len(b)):
        if b[i] == UInt8(ord(".")):
            dots.append(i)
    if len(dots) != 2 or dots[0] == 0 or dots[1] == dots[0] + 1 or dots[1] == len(b) - 1:
        _malformed()
    try:
        return base64_url_decode_nopad(String(ticket[byte = dots[0] + 1 : dots[1]]))
    except:
        raise Error("relay: ticket_malformed")


def read_grant_reply(status: Int, body: String, url: String) raises -> Grant:
    """The issuer's answer to a grant read into a `Grant` that dials `url`
    (see the file header)."""
    if status != 200:
        var code = oauth_error_code(body)
        if code == "" or code == "not a known code":
            raise Error("relay: bad_reply")
        raise Error(String("relay: ") + code)
    if body.byte_length() > GRANT_REPLY_MAX_BYTES:
        _malformed()
    var raw = List[UInt8]()
    raw.extend(body.as_bytes())
    var reply = _object(raw)
    if _string(reply, "issued_token_type") != RELAY_TICKET_TOKEN_TYPE:
        _malformed()
    var ticket = _string(reply, "access_token")
    var claims = _object(_payload(ticket))
    var jti = _string(claims, "jti")
    var at = _member(claims, "exp")
    if at < 0 or claims.children[at].kind != JSON_NUMBER:
        _malformed()
    var exp: Int64
    var ticket_id: TicketId
    try:
        exp = claims.children[at].as_int64()
        ticket_id = TicketId(jti)
    except:
        raise Error("relay: ticket_malformed")
    return Grant(ticket=ticket^, url=url.copy(), ticket_id=ticket_id^, expires_at=exp)
