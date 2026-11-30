# =============================================================================
# webpush/vapid.mojo: the application server's identity to a push service
#   (VAPID, RFC 8292)
# =============================================================================
#
# Every message an application server sends to a push service carries
#
#   Authorization: vapid t=<JWT>, k=<public key>
#
# (RFC 8292 section 3), where `k` is the base64url (no padding) of the
# server's uncompressed P-256 public key, the same key a browser was given as
# `applicationServerKey` when it subscribed, and `t` is a JWT signed with the
# private half under ES256:
#
#   header  {"typ":"JWT","alg":"ES256"}
#   claims  {"aud":"<origin of the endpoint>","exp":<unix seconds>,"sub":"<contact>"}
#
# `aud` is the origin of the push resource (scheme, host and a non-default
# port), so a token minted for one push service is refused by another. `exp`
# is at most 24 hours ahead (section 2); a provider asks for
# `VAPID_TOKEN_LIFETIME_SECONDS` (12 hours) from its clock, which leaves the
# push service's clock half a day of skew. `sub` is a `mailto:` or `https:`
# contact for the push service's operator; Apple's push service refuses a
# token without one, so it is required here.
#
# The signature is ECDSA P-256 with RFC 6979 deterministic nonces
# (`crypto.ecdsa_p256_sign_deterministic`): the same key, audience, expiry
# and subject always give the same token, which is how a test pins it byte
# for byte. The private scalar is wiped when the `VapidKey` is destroyed and
# is never printed: the type is not `Writable`.
# =============================================================================

from clock import now_unix_ms
from crypto import zeroize_inline_array, zeroize_list
from crypto.ecdsa_p256 import ecdsa_p256_sign_deterministic
from encoding import base64_url_decode_nopad, base64_url_encode_nopad
from http_client.url import Url
from json import write_i64_dec, write_json_string

from .message import _scalar_in_range, p256_public_key


comptime VAPID_TOKEN_LIFETIME_SECONDS: Int = 43200
"""How far ahead of the clock a provider sets `exp`: 12 hours, half of the
24 hours RFC 8292 section 2 allows."""

comptime _JWT_HEADER: StaticString = '{"typ":"JWT","alg":"ES256"}'


trait VapidClock(Movable, Deinitable):
    """The wall clock a provider reads `exp` from, in whole seconds since the
    Unix epoch (UTC). A reading of 0 or less means the clock could not be
    read, and the provider then sends nothing."""

    def now_unix_seconds(mut self) -> Int:
        ...


@fieldwise_init
struct SystemVapidClock(VapidClock, ImplicitlyCopyable):
    """The process wall clock (clock's `now_unix_ms`, `CLOCK_REALTIME`),
    truncated to whole seconds. It reports 0 when the host clock cannot be
    read. It reads no environment and holds no state."""

    def now_unix_seconds(mut self) -> Int:
        return Int(now_unix_ms() // 1000)


def _strip_padding(text: String) -> String:
    """`text` without its trailing `=`: a key is accepted with or without
    base64 padding."""
    var b = text.as_bytes()
    var end = len(b)
    while end > 0 and b[end - 1] == UInt8(ord("=")):
        end -= 1
    return String(text[byte=0:end])


def check_vapid_subject(subject: String) raises:
    """Refuses a `sub` claim that is not a `mailto:` or `https:` contact
    (RFC 8292 section 2.1) made of visible ASCII (no space, no control
    byte).

    Raises:
        "webpush: the VAPID subject must start with mailto: or https://"
        "webpush: the VAPID subject holds a byte outside visible ASCII"
    """
    if not (subject.startswith("mailto:") or subject.startswith("https://")):
        raise Error(
            "webpush: the VAPID subject must start with mailto: or https://"
        )
    var b = subject.as_bytes()
    for i in range(len(b)):
        if b[i] < UInt8(0x21) or b[i] > UInt8(0x7E):
            raise Error(
                "webpush: the VAPID subject holds a byte outside visible ASCII"
            )


def vapid_audience(endpoint: Url) -> String:
    """The `aud` of a token for `endpoint`: its origin, the scheme, `://`,
    the host in lower case and `:<port>` when the port is given and is not
    the scheme's default. `https://Push.Example.net:443/x` has the audience
    `https://push.example.net`."""
    var host = endpoint.host_copy().lower()
    var out = endpoint.scheme.copy() + "://" + host
    if endpoint.port != UInt16(0) and endpoint.port != endpoint.default_port():
        out += ":" + String(Int(endpoint.port))
    return out^


struct VapidKey(Movable, Deinitable):
    """An application server's P-256 key pair: the private scalar signs each
    token, and the public point is the `k` of every `Authorization` header
    and the `applicationServerKey` a browser subscribes with. The scalar is
    wiped when the value is destroyed."""

    var _private: Array[UInt8, 32]
    var _public: Array[UInt8, 65]

    def __init__(out self, var private_key: Array[UInt8, 32]) raises:
        """The key pair of the big-endian scalar `private_key`.

        Raises:
            "webpush: the VAPID private key is not in [1, n-1]"
        """
        if not _scalar_in_range(Span[UInt8](private_key)):
            zeroize_inline_array(private_key)
            raise Error("webpush: the VAPID private key is not in [1, n-1]")
        # For a scalar in [1, n-1] the derivation fails only when AWS-LC
        # cannot allocate (message.mojo, `_uncompressed_point`).
        self._public = p256_public_key(Span[UInt8](private_key))
        self._private = private_key^

    def __deinit__(deinit self):
        zeroize_inline_array(self._private)

    @staticmethod
    def from_base64url(text: String) raises -> VapidKey:
        """The key pair of a private scalar written as base64url, with or
        without padding: the form web push libraries print a VAPID private
        key in.

        Raises:
            "webpush: the VAPID private key is not base64url"
            "webpush: the VAPID private key must be 32 bytes, got <n>"
            "webpush: the VAPID private key is not in [1, n-1]"
        """
        var decoded = List[UInt8]()
        try:
            decoded = base64_url_decode_nopad(_strip_padding(text))
        except:
            raise Error("webpush: the VAPID private key is not base64url")
        var n = len(decoded)
        if n != 32:
            zeroize_list(decoded)
            raise Error(
                "webpush: the VAPID private key must be 32 bytes, got "
                + String(n)
            )
        var scalar = Array[UInt8, 32](fill=UInt8(0))
        for i in range(32):
            scalar[i] = decoded[i]
        zeroize_list(decoded)
        return VapidKey(scalar^)

    def public_key(self) -> Array[UInt8, 65]:
        """The uncompressed public point, `0x04 || x || y`."""
        var out = Array[UInt8, 65](fill=UInt8(0))
        for i in range(65):
            out[i] = self._public[i]
        return out^

    def public_key_base64url(self) -> String:
        """The public point as base64url without padding: `k`, and the
        `applicationServerKey` to give a browser's `pushManager.subscribe`."""
        return base64_url_encode_nopad(Span[UInt8](self._public))

    def jwt(self, audience: String, expires_at: Int, subject: String) raises -> String:
        """The compact ES256 JWT with the claims `aud` = `audience`, `exp` =
        `expires_at` and `sub` = `subject`, in that order, under the header
        `{"typ":"JWT","alg":"ES256"}`.

        Raises as `check_vapid_subject` does for `subject`, and raises
        "webpush: the VAPID expiry must be after the epoch" for an
        `expires_at` of 0 or less.
        """
        check_vapid_subject(subject)
        if expires_at <= 0:
            raise Error("webpush: the VAPID expiry must be after the epoch")
        var claims = List[UInt8]()
        claims.extend(Span(String('{"aud":').as_bytes()))
        write_json_string(claims, audience)
        claims.extend(Span(String(',"exp":').as_bytes()))
        write_i64_dec(claims, Int64(expires_at))
        claims.extend(Span(String(',"sub":').as_bytes()))
        write_json_string(claims, subject)
        claims.append(UInt8(0x7D))  # '}'
        var signing_input = (
            base64_url_encode_nopad(_JWT_HEADER.as_bytes())
            + "."
            + base64_url_encode_nopad(Span[UInt8](claims))
        )
        var sig = ecdsa_p256_sign_deterministic(
            Span[UInt8](self._private), signing_input.as_bytes()
        )
        return signing_input + "." + base64_url_encode_nopad(Span[UInt8](sig))

    def authorization(
        self, audience: String, expires_at: Int, subject: String
    ) raises -> String:
        """The `Authorization` header value of RFC 8292 section 3:
        `vapid t=<jwt(audience, expires_at, subject)>, k=<public key>`.
        Raises as `jwt` does."""
        return (
            String("vapid t=")
            + self.jwt(audience, expires_at, subject)
            + ", k="
            + self.public_key_base64url()
        )
