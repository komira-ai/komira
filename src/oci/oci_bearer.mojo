# =============================================================================
# oci_bearer.mojo — the registry's bearer sign-in: the `WWW-Authenticate:
#   Bearer` challenge a 401 carries, the query of the token request, and the
#   token in the realm's answer.
# =============================================================================
#
# A registry that wants a token answers 401 with
# `WWW-Authenticate: Bearer realm="https://…",service="…",scope="…"`. The
# client asks the realm for a token (a GET with `service` and `scope` in the
# query) and sends the request again with `Authorization: Bearer <token>`.
# Where the realm may be and who may be sent credentials there is the
# puller's rule (`oci_pull.mojo`); this file only reads and writes the text.
#
# Owned String fields only. No pointer, no wildcard origin.
# =============================================================================

from json import JsonValue, parse_json_bytes


comptime MAX_TOKEN_ANSWER_BYTES: Int = 64 << 10
"""The largest token answer a pull reads."""


struct BearerChallenge(Copyable, Movable, Deinitable):
    """The parameters of a `Bearer` challenge: the realm to ask for a token,
    and the `service` and `scope` to ask it with, when the challenge names
    them."""

    var realm: String
    var service: Optional[String]
    var scope: Optional[String]

    def __init__(
        out self,
        var realm: String,
        var service: Optional[String],
        var scope: Optional[String],
    ):
        self.realm = realm^
        self.service = service^
        self.scope = scope^


def _is_space(b: UInt8) -> Bool:
    return b == 32 or b == 9


def _trim(text: String) -> String:
    var bytes = text.as_bytes()
    var start = 0
    var end = len(bytes)
    while start < end and _is_space(bytes[start]):
        start += 1
    while end > start and _is_space(bytes[end - 1]):
        end -= 1
    return String(text[byte=start:end])


def _skip_separators(text: String, at: Int) -> Int:
    """The first index at or after `at` that is neither a space nor a comma."""
    var bytes = text.as_bytes()
    var i = at
    while i < len(bytes) and (_is_space(bytes[i]) or bytes[i] == 44):
        i += 1
    return i


def parse_bearer_challenge(header: String) raises -> BearerChallenge:
    """Read a `WWW-Authenticate` value. The scheme and the parameter names are
    matched in any case; a value is `"quoted, with commas"` or runs to the
    next comma. Raises when the scheme is not Bearer or no realm is named."""
    var text = _trim(header)
    var space = text.find(String(" ")).or_else(-1)
    var scheme = text.copy()
    var rest = String("")
    if space >= 0:
        scheme = String(text[byte=:space])
        rest = String(text[byte = space + 1 :])
    if scheme.lower() != "bearer":
        raise Error(
            String("oci pull: the registry asks for '")
            + scheme
            + String("' authentication; only Bearer tokens are supported")
        )
    var realm = Optional[String]()
    var service = Optional[String]()
    var scope = Optional[String]()
    var at = _skip_separators(rest, 0)
    while at < rest.byte_length():
        var eq = rest.find(String("="), at).or_else(-1)
        if eq < 0:
            break
        var key = _trim(String(rest[byte=at:eq])).lower()
        var value: String
        var next: Int
        if eq + 1 < rest.byte_length() and rest.as_bytes()[eq + 1] == 34:
            var close = rest.find(String("\""), eq + 2).or_else(-1)
            if close < 0:
                close = rest.byte_length()
            value = String(rest[byte = eq + 2 : close])
            next = close + 1
        else:
            var comma = rest.find(String(","), eq + 1).or_else(-1)
            if comma < 0:
                comma = rest.byte_length()
            value = _trim(String(rest[byte = eq + 1 : comma]))
            next = comma
        if key == "realm":
            realm = value^
        elif key == "service":
            service = value^
        elif key == "scope":
            scope = value^
        at = _skip_separators(rest, next)
    if not realm:
        raise Error(String("oci pull: the registry's Bearer challenge names no realm"))
    return BearerChallenge(realm.take(), service^, scope^)


def query_escape(value: String) -> String:
    """`value` as a URL query component: every byte but the unreserved ones
    (`A-Z a-z 0-9 - _ . ~`) and `:` `/` percent-encoded, in upper-case hex."""
    var digits = String("0123456789ABCDEF")
    var hex = digits.as_bytes()
    var out = String("")
    var bytes = value.as_bytes()
    for i in range(len(bytes)):
        var b = Int(bytes[i])
        var keep = (
            (b >= 65 and b <= 90)
            or (b >= 97 and b <= 122)
            or (b >= 48 and b <= 57)
            or b == 45
            or b == 95
            or b == 46
            or b == 126
            or b == 58
            or b == 47
        )
        if keep:
            out += chr(b)
        else:
            out += String("%") + chr(Int(hex[b >> 4])) + chr(Int(hex[b & 15]))
    return out^


def token_from_answer(body: List[UInt8]) raises -> String:
    """The token of a realm's answer: its `token`, or else its
    `access_token`. Raises when the answer is above
    `MAX_TOKEN_ANSWER_BYTES`, is not a JSON object, or holds no non-empty
    token."""
    if len(body) > MAX_TOKEN_ANSWER_BYTES:
        raise Error(
            String("oci pull: the token answer is above the limit of ")
            + String(MAX_TOKEN_ANSWER_BYTES)
            + String(" bytes")
        )
    var doc = JsonValue.null()
    try:
        doc = parse_json_bytes(body)
    except e:
        raise Error(String("oci pull: the token answer is not JSON: ") + String(e))
    if not doc.is_object():
        raise Error(String("oci pull: the token answer is not a JSON object"))
    var keys = List[String]()
    keys.append(String("token"))
    keys.append(String("access_token"))
    for i in range(len(keys)):
        if doc.has(keys[i]):
            var v = doc.get(keys[i])
            if v.is_string() and v.as_string().byte_length() > 0:
                return v.as_string()
    raise Error(String("oci pull: the token answer holds no token"))
