# `webpush`

## Responsibility

Web Push message encryption: what an application server does to a push
message before it hands the body to a push service, and what the browser (the
user agent) does to read it.

- The `aes128gcm` HTTP content coding (RFC 8188): the header (salt, record
  size, key id), the content-encryption key and nonce derived from the input
  keying material, one-record encryption, and decryption of a body of one or
  more records.
- Web Push encryption (RFC 8291) on P-256 ECDH: a fresh salt and a fresh
  sender key per message, the input keying material bound to the
  subscription's public key and authentication secret, and the user agent's
  side that decrypts.
- Sending a wake (RFC 8030) as the Web Push transport of `push_provider`'s
  seam: `WebPushProvider` posts each wake, exactly `{id, kind}` encrypted for
  the subscription, to the subscription's endpoint, signed with the
  application server's VAPID key (RFC 8292, ES256), and maps the push
  service's answer to the seam's outcome.

The cryptography is `crypto`'s (`p256_ecdh`, HKDF-SHA-256, AES-128-GCM,
ECDSA P-256); secret intermediates are wiped once used.

## API

Everything is exported from `webpush`:

- `webpush_encrypt(ua_public, auth_secret, plaintext)`: the request body for
  one subscription, with the salt and sender key drawn from the system
  CSPRNG. `webpush_encrypt_with(randomness, ...)` takes them from a
  `WebPushRandomness` conformer instead (`SystemWebPushRandomness` is the
  system one); a conformer must never return the same value twice.
- `webpush_decrypt(ua_private, ua_public, auth_secret, body)`: the user
  agent's side.
- `p256_public_key(private_key)`: the uncompressed point
  (`0x04 || x || y`, `PUBLIC_KEY_SIZE` bytes) of a P-256 private key.
- `webpush_ikm(...)`: RFC 8291 section 3.3's input keying material.
- `aes128gcm_keys`, `aes128gcm_encrypt`, `aes128gcm_parse_header`
  (`Aes128GcmHeader`), `aes128gcm_decrypt`: the RFC 8188 content coding on its
  own (`Aes128GcmKeys` wipes its key and nonce when destroyed).
- `AUTH_SECRET_SIZE` (16), `PUBLIC_KEY_SIZE` (65), `RECORD_SIZE` (4096, the
  record size every message is written with) and `MAX_PLAINTEXT_SIZE` (3993:
  what fits in the 4096-byte body a push service must accept).

Sending:

- `WebPushProvider[C, K](http, key, subject, clock, endpoints)`: the
  provider of `webpush` credentials. It is not a `PushDeliveryProvider`
  itself: `on_reactor` gives the one that is (below). One wake is a
  POST to the endpoint with `TTL: 3600`, `Urgency: high`,
  `Content-Encoding: aes128gcm` and `Authorization: vapid t=<JWT>, k=<key>`,
  whose body is `webpush_encrypt` of `wake_data(id, kind)`. The answer is
  `webpush_outcome(status)`: 200 to 299 ACCEPTED, 404 and 410 DEAD, any
  other status TRANSIENT; a send with no answer is TRANSIENT. A credential
  that can never be sent to is DEAD and nothing is sent. `send_one` raises,
  sending nothing, when the wake is longer than a push message holds, when
  the clock reads 0 or less (no token can be signed), and when the
  connector and the endpoints' scheme disagree (`HttpError[URL_INVALID]`).
  The deadline of a send is the request timeout of `http`.
- `send_one[RT](credential, id, kind, reactor)`: the send runs on the
  caller's `reactor`, of the runtime `RT` the program picked; the provider
  starts no runtime of its own. A synchronous program passes the reactor of
  the `BlockingRuntime` it built. `on_reactor[RT](reactor)` binds the
  provider to that reactor as a `WebPushOnReactor`, the
  `PushDeliveryProvider` a `ProviderRegistry` takes; the borrow of the
  reactor lasts as long as it does.
- `VapidKey`: the application server's P-256 key pair
  (`VapidKey.from_base64url`, or the scalar as an `Array[UInt8, 32]`); a key
  that is not base64url, not 32 bytes or not in [1, n-1] raises.
  `public_key_base64url()` is the `applicationServerKey` a browser subscribes
  with; `jwt(aud, exp, sub)` and `authorization(aud, exp, sub)` are the
  token and the header. `VAPID_TOKEN_LIFETIME_SECONDS` (12 hours) is how far
  ahead of the clock a provider sets `exp`.
- `vapid_audience(url)`: the endpoint's origin, the token's `aud`.
  `check_vapid_subject(sub)`: a `mailto:` or `https://` contact in visible
  ASCII (no space, no control byte).
- `VapidClock` (`now_unix_seconds`) and `SystemVapidClock`, the process wall
  clock.
- `WebPushEndpoints.https()`: https of visible ASCII, no user information
  and no fragment, a public DNS host (two or more labels, not an IP literal,
  not `localhost` or a name under `localhost`, `local` or `internal`) on
  port 443. `loopback_plaintext()`: plain http to 127.0.0.1 with a port, for
  a fake push service in a test.
- `WebPushSubscription.from_credential(credential, endpoints)`: a credential
  read and checked (its endpoint, and its p256dh and auth keys as base64url
  with or without padding), raising the reason it cannot be sent to.

Every refusal raises an `Error` whose text starts with `webpush:` or
`aes128gcm:`; none quotes an endpoint or a key.

## Examples

Every example below runs as a test when the package is built.

Encrypt a message for one subscription and decrypt it as the browser would.
The subscriber's key pair and authentication secret come from the browser's
`PushSubscription`; here they are RFC 8291's example values. Two encryptions
of the same message differ (new salt, new sender key) and both decrypt:

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo
from crypto import hex_lower, p256_ecdh
from encoding import base64_url_decode_nopad
from webpush import AUTH_SECRET_SIZE, MAX_PLAINTEXT_SIZE, PUBLIC_KEY_SIZE, RECORD_SIZE, WebPushRandomness, aes128gcm_decrypt, aes128gcm_encrypt, aes128gcm_keys, aes128gcm_parse_header, p256_public_key, webpush_decrypt, webpush_encrypt, webpush_encrypt_with, webpush_ikm

def text_of(bytes: List[UInt8]) raises -> String:
    return String(StringSlice(from_utf8=Span[UInt8](bytes)))

var ua_private = base64_url_decode_nopad("q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94")
var ua_public = p256_public_key(Span[UInt8](ua_private))
var auth = base64_url_decode_nopad("BTBZMqHH6r4Tts7J_aSIgg")
assert_equal(len(auth), AUTH_SECRET_SIZE)

var message = List[UInt8](String("build 42 finished").as_bytes())
var body = webpush_encrypt(Span[UInt8](ua_public), Span[UInt8](auth), Span[UInt8](message))

# The header names the record size and carries the sender's public key.
var header = aes128gcm_parse_header(Span[UInt8](body))
assert_equal(header.rs, RECORD_SIZE)
assert_equal(len(header.keyid), PUBLIC_KEY_SIZE)
# One record: the message, a one-byte delimiter, a 16-byte tag.
assert_equal(len(body), header.records_offset + len(message) + 1 + 16)

var again = webpush_encrypt(Span[UInt8](ua_public), Span[UInt8](auth), Span[UInt8](message))
assert_false(hex_lower(Span[UInt8](body)) == hex_lower(Span[UInt8](again)))

var first = webpush_decrypt(Span[UInt8](ua_private), Span[UInt8](ua_public), Span[UInt8](auth), Span[UInt8](body))
assert_equal(text_of(first), "build 42 finished")
var second = webpush_decrypt(Span[UInt8](ua_private), Span[UInt8](ua_public), Span[UInt8](auth), Span[UInt8](again))
assert_equal(text_of(second), "build 42 finished")
```

The largest message fills the 4096-byte body a push service must accept
(RFC 8030 section 7.2); one byte more is refused before anything is
encrypted:

<!-- mojo-hidden
from std.testing import assert_equal, assert_true
from crypto import hex_lower, p256_ecdh
from encoding import base64_url_decode_nopad
from webpush import AUTH_SECRET_SIZE, MAX_PLAINTEXT_SIZE, PUBLIC_KEY_SIZE, RECORD_SIZE, WebPushRandomness, aes128gcm_decrypt, aes128gcm_encrypt, aes128gcm_keys, aes128gcm_parse_header, p256_public_key, webpush_decrypt, webpush_encrypt, webpush_encrypt_with, webpush_ikm
-->
```mojo
var ua_private = base64_url_decode_nopad("q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94")
var ua_public = p256_public_key(Span[UInt8](ua_private))
var auth = base64_url_decode_nopad("BTBZMqHH6r4Tts7J_aSIgg")

var largest = List[UInt8](length=MAX_PLAINTEXT_SIZE, fill=UInt8(0x61))
var body = webpush_encrypt(Span[UInt8](ua_public), Span[UInt8](auth), Span[UInt8](largest))
assert_equal(len(body), 4096)

var too_long = List[UInt8](length=MAX_PLAINTEXT_SIZE + 1, fill=UInt8(0x61))
var refused = String()
try:
    _ = webpush_encrypt(Span[UInt8](ua_public), Span[UInt8](auth), Span[UInt8](too_long))
except e:
    refused = String(e)
assert_true(refused.startswith("webpush: plaintext is "))
```

With a fixed salt and sender key (a `WebPushRandomness` that replays them;
only a test may do this), the body is RFC 8291 section 5's example byte for
byte, and the intermediate values are those of its appendix A:

<!-- mojo-hidden
from std.testing import assert_equal
from crypto import hex_lower, p256_ecdh
from encoding import base64_url_decode_nopad
from webpush import AUTH_SECRET_SIZE, MAX_PLAINTEXT_SIZE, PUBLIC_KEY_SIZE, RECORD_SIZE, WebPushRandomness, aes128gcm_decrypt, aes128gcm_encrypt, aes128gcm_keys, aes128gcm_parse_header, p256_public_key, webpush_decrypt, webpush_encrypt, webpush_encrypt_with, webpush_ikm


def text_of(bytes: List[UInt8]) raises -> String:
    return String(StringSlice(from_utf8=Span[UInt8](bytes)))


-->
```mojo module
struct ReplayRandomness(WebPushRandomness):
    var _salt: List[UInt8]
    var _key: List[UInt8]

    def __init__(out self, salt: String, key: String) raises:
        self._salt = base64_url_decode_nopad(salt)
        self._key = base64_url_decode_nopad(key)

    def salt(mut self) raises -> Array[UInt8, 16]:
        var out = Array[UInt8, 16](fill=UInt8(0))
        for i in range(16):
            out[i] = self._salt[i]
        return out^

    def sender_private_key(mut self) raises -> Array[UInt8, 32]:
        var out = Array[UInt8, 32](fill=UInt8(0))
        for i in range(32):
            out[i] = self._key[i]
        return out^


def hex_of_b64(s: String) raises -> String:
    var bytes = base64_url_decode_nopad(s)
    return hex_lower(Span[UInt8](bytes))


def main() raises:
    var as_private = base64_url_decode_nopad("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw")
    var ua_public = base64_url_decode_nopad(
        "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"
    )
    var auth = base64_url_decode_nopad("BTBZMqHH6r4Tts7J_aSIgg")
    var salt = base64_url_decode_nopad("DGv6ra1nlYgDCS1FRnbzlw")

    var as_public = p256_public_key(Span[UInt8](as_private))
    var ecdh = p256_ecdh(Span[UInt8](as_private), Span[UInt8](ua_public))
    var ikm = webpush_ikm(Span[UInt8](ecdh), Span[UInt8](auth), Span[UInt8](ua_public), Span[UInt8](as_public))
    assert_equal(hex_lower(Span[UInt8](ikm)), hex_of_b64("S4lYMb_L0FxCeq0WhDx813KgSYqU26kOyzWUdsXYyrg"))
    var keys = aes128gcm_keys(Span[UInt8](ikm), Span[UInt8](salt))
    assert_equal(hex_lower(Span[UInt8](keys.cek)), hex_of_b64("oIhVW04MRdy2XN9CiKLxTg"))
    assert_equal(hex_lower(Span[UInt8](keys.nonce)), hex_of_b64("4h_95klXJ5E_qnoN"))

    var randomness = ReplayRandomness("DGv6ra1nlYgDCS1FRnbzlw", "yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw")
    var plaintext = base64_url_decode_nopad("V2hlbiBJIGdyb3cgdXAsIEkgd2FudCB0byBiZSBhIHdhdGVybWVsb24")
    var body = webpush_encrypt_with(randomness, Span[UInt8](ua_public), Span[UInt8](auth), Span[UInt8](plaintext))
    assert_equal(
        hex_lower(Span[UInt8](body)),
        hex_of_b64(
            "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27ml"
            + "mlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPT"
            + "pK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN"
        ),
    )

    # The user agent reads it with its own private key.
    var ua_private = base64_url_decode_nopad("q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94")
    var opened = webpush_decrypt(Span[UInt8](ua_private), Span[UInt8](ua_public), Span[UInt8](auth), Span[UInt8](body))
    assert_equal(text_of(opened), "When I grow up, I want to be a watermelon")
```

The `aes128gcm` content coding on its own, on RFC 8188's examples: section
3.1 encrypts byte for byte with an empty key id, and section 3.2's body of two
25-byte records (key id `a1`) decrypts to the same text:

<!-- mojo-hidden
from std.testing import assert_equal
from crypto import hex_lower, p256_ecdh
from encoding import base64_url_decode_nopad
from webpush import AUTH_SECRET_SIZE, MAX_PLAINTEXT_SIZE, PUBLIC_KEY_SIZE, RECORD_SIZE, WebPushRandomness, aes128gcm_decrypt, aes128gcm_encrypt, aes128gcm_keys, aes128gcm_parse_header, p256_public_key, webpush_decrypt, webpush_encrypt, webpush_encrypt_with, webpush_ikm

def text_of(bytes: List[UInt8]) raises -> String:
    return String(StringSlice(from_utf8=Span[UInt8](bytes)))

def hex_of_b64(s: String) raises -> String:
    var bytes = base64_url_decode_nopad(s)
    return hex_lower(Span[UInt8](bytes))
-->
```mojo
var ikm = base64_url_decode_nopad("yqdlZ-tYemfogSmv7Ws5PQ")
var salt = base64_url_decode_nopad("I1BsxtFttlv3u_Oo94xnmw")
var walrus = List[UInt8](String("I am the walrus").as_bytes())
var no_keyid = List[UInt8]()
var body = aes128gcm_encrypt(Span[UInt8](ikm), Span[UInt8](salt), Span[UInt8](no_keyid), 4096, Span[UInt8](walrus))
assert_equal(
    hex_lower(Span[UInt8](body)),
    hex_of_b64("I1BsxtFttlv3u_Oo94xnmwAAEAAA-NAVub2qFgBEuQKRapoZu-IxkIva3MEB1PD-ly8Thjg"),
)
assert_equal(text_of(aes128gcm_decrypt(Span[UInt8](ikm), Span[UInt8](body))), "I am the walrus")

var two_records = base64_url_decode_nopad(
    "uNCkWiNYzKTnBN9ji3-qWAAAABkCYTHOG8chz_gnvgOqdGYovxyjuqRyJFjEDyoF1Fvkj6hQPdPHI51OEUKEpgz3SsLWIqS_uA"
)
var header = aes128gcm_parse_header(Span[UInt8](two_records))
assert_equal(header.rs, 25)
assert_equal(text_of(header.keyid), "a1")
var ikm2 = base64_url_decode_nopad("BO3ZVPxUlnLORbVGMpbT1Q")
assert_equal(text_of(aes128gcm_decrypt(Span[UInt8](ikm2), Span[UInt8](two_records))), "I am the walrus")
```

The VAPID header a provider sends: a token for the endpoint's origin, signed
with the application server's key, and that key as `k`. The same inputs sign
the same token (RFC 6979). The outcome map, and the checks a subscription
passes before anything is sent:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from encoding import base64_url_encode_nopad
from http_client.url import Url
from push_provider import DeviceCredential, DeviceTransport
from webpush import VapidKey, WebPushEndpoints, WebPushSubscription, p256_public_key, vapid_audience, webpush_outcome

var key = VapidKey.from_base64url("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw")
var endpoint = String("https://push.example.net/wpush/v2/gAAAAABk")
var aud = vapid_audience(Url.parse(endpoint))
assert_equal(aud, "https://push.example.net")
var header = key.authorization(aud, 1790043200, "mailto:push-ops@example.com")
assert_true(header.startswith("vapid t=eyJ0eXAiOiJKV1QiLCJhbGciOiJFUzI1NiJ9."))
assert_true(header.endswith(", k=" + key.public_key_base64url()))
assert_equal(header, key.authorization(aud, 1790043200, "mailto:push-ops@example.com"))

assert_equal(webpush_outcome(201).name(), "accepted")
assert_equal(webpush_outcome(410).name(), "dead")
assert_equal(webpush_outcome(404).name(), "dead")
assert_equal(webpush_outcome(429).name(), "transient")

var ua_private = List[UInt8](length=32, fill=UInt8(7))
var ua_public = p256_public_key(Span[UInt8](ua_private))
var good = DeviceCredential(
    DeviceTransport.webpush(), endpoint.copy(), base64_url_encode_nopad(Span[UInt8](ua_public)), String("BTBZMqHH6r4Tts7J_aSIgg")
)
var sub = WebPushSubscription.from_credential(good, WebPushEndpoints.https())
assert_equal(sub.endpoint, endpoint)

var internal = DeviceCredential(
    DeviceTransport.webpush(), String("https://192.0.2.10/latest"), base64_url_encode_nopad(Span[UInt8](ua_public)), String("BTBZMqHH6r4Tts7J_aSIgg")
)
var refused = String()
try:
    _ = WebPushSubscription.from_credential(internal, WebPushEndpoints.https())
except e:
    refused = String(e)
assert_equal(refused, "webpush: the endpoint's host is not a DNS name")
```

A provider sends on the reactor of the runtime its program built. A
subscription that can never be sent to is DEAD, with nothing sent:

```mojo module
from std.testing import assert_equal
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from http_client.client import HttpClient
from http_core.transport.kernel_tcp import KernelTcpConnector
from push_provider import DeviceCredential, DeviceTransport
from webpush import SystemVapidClock, VapidKey, WebPushProvider


def main() raises:
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    var provider = WebPushProvider[KernelTcpConnector, SystemVapidClock](
        HttpClient[KernelTcpConnector].with_defaults(KernelTcpConnector.new()),
        VapidKey.from_base64url("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw"),
        String("mailto:push-ops@example.com"),
        SystemVapidClock(),
    )
    var local = DeviceCredential(
        DeviceTransport.webpush(), String("https://localhost/push"), String("BCVx"), String("BTBZMqHH6r4Tts7J_aSIgg")
    )
    var outcome = provider.send_one[BlockingRuntime[NoopSink]](
        local, String("evt-0001"), String("job.failed"), rt.reactor()
    )
    assert_equal(outcome.name(), "dead")
```

`on_reactor` binds the provider to the reactor its sends run on, as a
`WebPushOnReactor`, the `PushDeliveryProvider` a `ProviderRegistry` takes.
A credential that no provider of the registry serves is DEAD, and nothing is
sent:

```mojo module
from std.testing import assert_false, assert_true
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from http_client.client import HttpClient
from http_core.transport.kernel_tcp import KernelTcpConnector
from push_provider import DeviceCredential, DeviceTransport, ProviderRegistry
from webpush import SystemVapidClock, VapidKey, WebPushProvider


def main() raises:
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    var provider = WebPushProvider[KernelTcpConnector, SystemVapidClock](
        HttpClient[KernelTcpConnector].with_defaults(KernelTcpConnector.new()),
        VapidKey.from_base64url("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw"),
        String("mailto:push-ops@example.com"),
        SystemVapidClock(),
    )
    assert_true(provider.serves(DeviceTransport.webpush()))
    var registry = ProviderRegistry(
        provider^.on_reactor[BlockingRuntime[NoopSink]](rt.reactor())
    )
    var outcome = registry.send_via(
        DeviceCredential.fcm(String("f00d")), String("evt-0001"), String("job.failed")
    )
    assert_true(outcome.is_dead())
    assert_false(outcome.is_accepted())
```
