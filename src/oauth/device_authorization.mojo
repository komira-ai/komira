# =============================================================================
# oauth/device_authorization.mojo: the device authorization endpoint's
#   answer of the device authorization grant (RFC 8628 section 3.2).
# =============================================================================
#
# ANSWER. `DeviceAuthorizationResponse.render()` writes, in this order,
#
#   {"device_code":..,"user_code":..,"verification_uri":..
#    [,"verification_uri_complete":..],"expires_in":N,"interval":N}
#
# `verification_uri_complete` is left out when it is "". `interval` is always
# written.
#
# `parse_device_authorization_response` reads one for a device and raises a
# fixed `OAuthError: ...` text that holds no byte of the body. It refuses:
#   * a body longer than `OAUTH_RESPONSE_MAX_BYTES`, not a JSON object, or
#     naming a member twice at any depth;
#   * a `device_code`, `user_code` or `verification_uri` that is missing,
#     not a string or empty;
#   * a `verification_uri_complete` that is present and not a non-empty
#     string;
#   * a `user_code`, `verification_uri` or `verification_uri_complete` that
#     holds a byte other than printable ASCII (0x21 to 0x7E), since a device
#     shows these to a person;
#   * an `expires_in` that is missing or not an integer from 1 to
#     `OAUTH_MAX_TOKEN_LIFETIME_S`;
#   * an `interval` that is present and not an integer from 1 to
#     `OAUTH_MAX_TOKEN_LIFETIME_S`.
# An absent `interval` reads as `OAUTH_DEVICE_DEFAULT_INTERVAL_S` (5 s, RFC
# 8628 section 3.2), and an absent `verification_uri_complete` as "".
# Members it does not know are ignored. The `verification_uri` is not
# required to be an https URL: it is shown to a person, never fetched.
#
# ENCAPSULATION: `String` and `Int64` in and out. No pointer crosses this
# file's API.
# =============================================================================

from json import (
    JSON_NUMBER,
    JsonValue,
    parse_int64_text,
    write_i64_dec,
    write_json_string,
)

from oauth._text import (
    _lit,
    _member,
    _optional_string,
    _parse_object,
    _refuse,
    _required_string,
)
from oauth.token_wire import (
    OAUTH_MAX_TOKEN_LIFETIME_S,
    OAUTH_RESPONSE_MAX_BYTES,
)


# The polling interval a device uses when the answer names none, in seconds
# (RFC 8628 section 3.2).
comptime OAUTH_DEVICE_DEFAULT_INTERVAL_S: Int64 = 5


struct DeviceAuthorizationResponse(Copyable, Movable):
    """A device authorization endpoint's answer (see the file header):
    the device code the device polls with, the user code a person enters at
    `verification_uri`, the URI that carries the user code
    (`verification_uri_complete`, "" when none), the lifetime of both codes
    in seconds, and the polling interval in seconds."""

    var device_code: String
    var user_code: String
    var verification_uri: String
    var verification_uri_complete: String
    var expires_in: Int64
    var interval: Int64

    def __init__(
        out self,
        *,
        device_code: String,
        user_code: String,
        verification_uri: String,
        verification_uri_complete: String,
        expires_in: Int64,
        interval: Int64 = OAUTH_DEVICE_DEFAULT_INTERVAL_S,
    ):
        self.device_code = device_code.copy()
        self.user_code = user_code.copy()
        self.verification_uri = verification_uri.copy()
        self.verification_uri_complete = verification_uri_complete.copy()
        self.expires_in = expires_in
        self.interval = interval

    def render(self) -> String:
        """The answer's JSON (see the file header)."""
        var buf = List[UInt8]()
        _lit(buf, '{"device_code":')
        write_json_string(buf, self.device_code)
        _lit(buf, ',"user_code":')
        write_json_string(buf, self.user_code)
        _lit(buf, ',"verification_uri":')
        write_json_string(buf, self.verification_uri)
        if self.verification_uri_complete.byte_length() > 0:
            _lit(buf, ',"verification_uri_complete":')
            write_json_string(buf, self.verification_uri_complete)
        _lit(buf, ',"expires_in":')
        write_i64_dec(buf, self.expires_in)
        _lit(buf, ',"interval":')
        write_i64_dec(buf, self.interval)
        buf.append(0x7D)  # '}'
        return String(unsafe_from_utf8=Span(buf))


def _refuse_unprintable(name: String, value: String) raises:
    var b = value.as_bytes()
    for i in range(len(b)):
        if b[i] < 0x21 or b[i] > 0x7E:
            _refuse(
                String("member ")
                + name
                + " holds a byte that is not printable ASCII"
            )


def _seconds(obj: JsonValue, at: Int, name: String) raises -> Int64:
    """The member at `at` as an integer from 1 to
    `OAUTH_MAX_TOKEN_LIFETIME_S`, or a refusal naming `name`."""
    var refusal = (
        String("member ")
        + name
        + " is not an integer from 1 to "
        + String(OAUTH_MAX_TOKEN_LIFETIME_S)
    )
    # parse_int64_text refuses a fraction, an exponent and a value past
    # Int64; a JSON number is the only kind whose text it may read.
    if obj.children[at].kind != JSON_NUMBER:
        _refuse(refusal)
    var v: Int64
    try:
        v = parse_int64_text(obj.children[at].text)
    except:
        raise Error(String("OAuthError: ") + refusal)
    if v < 1 or v > OAUTH_MAX_TOKEN_LIFETIME_S:
        _refuse(refusal)
    return v


def parse_device_authorization_response(
    body: String,
) raises -> DeviceAuthorizationResponse:
    """Read a device authorization endpoint's 200 answer (see the file
    header). Raises `OAuthError: ...`."""
    var obj = _parse_object(
        body, OAUTH_RESPONSE_MAX_BYTES, "the device authorization response"
    )
    var device_code = _required_string(obj, "device_code")
    var user_code = _required_string(obj, "user_code")
    _refuse_unprintable("user_code", user_code)
    var uri = _required_string(obj, "verification_uri")
    _refuse_unprintable("verification_uri", uri)
    var complete = String("")
    var c = _optional_string(obj, "verification_uri_complete")
    if c:
        _refuse_unprintable("verification_uri_complete", c.value())
        complete = c.value()
    var at = _member(obj, "expires_in")
    if at < 0:
        _refuse("member expires_in is missing")
    var expires_in = _seconds(obj, at, "expires_in")
    var interval = OAUTH_DEVICE_DEFAULT_INTERVAL_S
    var iat = _member(obj, "interval")
    if iat >= 0:
        interval = _seconds(obj, iat, "interval")
    return DeviceAuthorizationResponse(
        device_code=device_code,
        user_code=user_code,
        verification_uri=uri,
        verification_uri_complete=complete,
        expires_in=expires_in,
        interval=interval,
    )
