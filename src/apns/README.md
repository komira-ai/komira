# `apns`

## Responsibility

The Apple Push Notification service (APNs) as a `push_provider` provider: it
delivers the wakes of the `apns` transport, one per device credential, over
APNs's HTTP/2 API with token-based authentication.

- A wake is an alert push: `apns-push-type: alert`, `apns-priority: 10`, the
  alert `New notification` with `mutable-content: 1`, and the wake data `id`
  and `kind`, nothing else. The alert's words are this package's own and are
  the same for every notification, so a lock screen shows only that
  something is there; an app with a Notification Service Extension can fetch
  the notification with its person's token and show it instead.
- Why not a background push (`apns-push-type: background`, priority 5,
  `content-available: 1`, the shape the FCM wake's APNs stanza has): iOS does
  not guarantee a background push is delivered, delivers no more than a few
  an hour, drops it for an app the person force-quit, and never runs a
  Notification Service Extension for it. A notification service needs every
  wake delivered, so this provider sends an alert push.
- The request is authenticated by a provider token: an ES256 JWT naming the
  key id (`kid`) and the team id (`iss`) with its issue time (`iat`), signed
  with the team's `.p8` auth key. The key is read when the provider is
  built, so a key that cannot sign raises there, before any send. A token is
  reused while it is under 50 minutes old: APNs refuses one older than an
  hour, and one replaced more often than every 20 minutes.
- APNs's answer is one `DeliveryOutcome`:

  | APNs answers | outcome |
  |---|---|
  | 2xx | ACCEPTED |
  | 410, any reason (`Unregistered`, `ExpiredToken`) | DEAD |
  | 400 `BadDeviceToken` | DEAD |
  | any other 400 reason, 403, 404, 405, 413, 429, 5xx, no answer | TRANSIENT |

  A credential whose token is empty or not hex is DEAD and is never sent.
  Every other 400 reason (`DeviceTokenNotForTopic`, `BadTopic`, ...) names
  the provider's configuration or request, so it keeps the device.
- `BadDeviceToken` is also APNs's answer to a token of the other
  environment: a provider pointed at production that is sent development
  tokens (or the reverse) finds every device DEAD. The endpoint is
  configuration, chosen once where the service is deployed.

Choosing the devices, deleting the dead ones and logging a failure are the
caller's, as `push_provider` says.

## API

Everything is exported from `apns`:

- `ApnsProvider[C: Connector, K: ApnsClock](http, key, topic, endpoint,
  clock)`: the provider. `serves(transport)` is true for `apns` only;
  `send_one[RT](credential, id, kind, reactor)` sends one wake on
  `reactor`, the reactor of the caller's runtime `RT`, and answers its
  outcome. The provider starts no runtime of its own: a synchronous
  program builds a `BlockingRuntime` and passes its reactor. `send_one`
  raises only for its configuration, the same for every
  credential: an endpoint whose scheme the connector does not speak
  (`HttpError[URL_INVALID]`), or a plaintext endpoint for any host but
  127.0.0.1 (otherwise only a failure of crypto's signing or of `json`,
  neither depending on the credential). The topic is the app's bundle id,
  refused when the provider is built unless it is a non-empty run of
  `[A-Za-z0-9.-]`.
- `ApnsOnReactor[C, K, RT, origin]`, built by
  `provider^.on_reactor[RT](reactor)`: the provider and a borrow of the
  reactor its sends run on, as a `PushDeliveryProvider` for a
  `ProviderRegistry`, whose `send_one(credential, id, kind)` takes no
  reactor.
- `ApnsSigningKey.from_p8(p8, key_id, team_id)`: the `.p8` file's bytes as a
  `SecretValue` (one PEM `PRIVATE KEY` block, a PKCS#8 P-256 key), the key
  id and the team id (each `APNS_ID_LEN`, ten, capital letters and digits;
  `check_apns_identifier` is that check). `key_id()`, `team_id()`, and
  `provider_token(issued_at)`, which signs one token.
- `ApnsEndpoint.production()` (api.push.apple.com:443),
  `.development()` (api.sandbox.push.apple.com:443) and
  `.loopback_plaintext(port)` (127.0.0.1, for a fake APNs in a test).
- `ApnsClock` (`now_unix_seconds`) and `SystemApnsClock`, the wall clock.
- `apns_outcome(status, body)` and `apns_reason(body)`: the answer table
  above; `APNS_BAD_DEVICE_TOKEN` is the dead 400 reason and
  `APNS_MAX_ERROR_BODY_BYTES` (4096) the longest body a reason is read
  from.
- `apns_wake_json(id, kind)`, `apns_device_path(token)`,
  `is_apns_device_token(token)` and `check_apns_topic(topic)`: what one wake
  sends.
- The constants of the push: `APNS_PUSH_TYPE`, `APNS_PRIORITY`,
  `APNS_ALERT_BODY`, `APNS_EXPIRATION_S` (3600: the wake expires an hour
  after it is sent), `APNS_TOKEN_REUSE_S` (3000), `APNS_DEVICE_PATH_PREFIX`,
  `APNS_PRODUCTION_HOST`, `APNS_DEVELOPMENT_HOST` and `APNS_PORT`.

Every refusal raises an `Error` whose text starts with `apns:`; none holds a
byte of the key file, the key, a device token or an identifier.

In production the connector is a TLS one that offers HTTP/2, which APNs
requires: `build_public_ca_tls_connector(endpoint.host, alpn_h2=True)` from
`http_client`, in an `HttpClient`, with `SystemApnsClock()`. The reactor is
the one of the runtime the program built.

## Examples

Every example below runs as a test when the package is built. None sends
anything.

The answer table, and the wake one notification sends:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from apns import apns_device_path, apns_outcome, apns_wake_json, is_apns_device_token


def body(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    out.extend(Span(text.as_bytes()))
    return out^


def main() raises:
    assert_equal(apns_outcome(200, List[UInt8]()).name(), "accepted")
    assert_equal(apns_outcome(410, body('{"reason":"Unregistered"}')).name(), "dead")
    assert_equal(apns_outcome(400, body('{"reason":"BadDeviceToken"}')).name(), "dead")
    assert_equal(apns_outcome(400, body('{"reason":"DeviceTokenNotForTopic"}')).name(), "transient")
    assert_equal(apns_outcome(429, body('{"reason":"TooManyRequests"}')).name(), "transient")

    assert_equal(
        apns_wake_json(String("evt-0001"), String("job.failed")),
        '{"id":"evt-0001","kind":"job.failed","aps":{"alert":{"body":"New notification"},"mutable-content":1}}',
    )
    assert_equal(apns_device_path(String("5e0a1f")), "/3/device/5e0a1f")
    assert_false(is_apns_device_token(String("5e0a1f/../x")))
```

A signing key from a `.p8` file and the provider token it signs. The key
here is the published P-256 test key of RFC 6979 appendix A.2.5, written as
a `.p8` would hold it; a real one is read from a secret store:

```mojo module
from std.testing import assert_equal, assert_true
from encoding import base64_url_decode_nopad, hex_decode, pem_encode
from secret_store import SecretValue
from apns import ApnsSigningKey


def main() raises:
    var der = hex_decode(String(
        "308193020100301306072A8648CE3D020106082A8648CE3D0301070479307702010104"
        "20C9AFA9D845BA75166B5C215767B1D6934E50C3DB36E89B127B8A622B120F6721A00A"
        "06082A8648CE3D030107A1440342000460FED4BA255A9D31C961EB74C6356D68C049B8"
        "923B61FA6CE669622E60F29FB67903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E"
        "9F5177A3C294D4462299"
    ).as_bytes())
    var p8 = SecretValue.from_string(pem_encode("PRIVATE KEY", Span(der)))
    var key = ApnsSigningKey.from_p8(p8, String("ABC123DEFG"), String("DEF123GHIJ"))

    assert_equal(key.key_id(), "ABC123DEFG")
    assert_equal(key.team_id(), "DEF123GHIJ")
    var token = key.provider_token(Int64(1_790_000_000))
    var parts = token.split(".")
    assert_equal(len(parts), 3)
    var claims = base64_url_decode_nopad(String(parts[1]))
    assert_equal(String(unsafe_from_utf8=Span(claims)), '{"iss":"DEF123GHIJ","iat":1790000000}')

    # A file that is not a P-256 key raises when it is read.
    var refused = String()
    try:
        _ = ApnsSigningKey.from_p8(SecretValue.from_string(String("not a key")), String("ABC123DEFG"), String("DEF123GHIJ"))
    except e:
        refused = String(e)
    assert_equal(refused, "apns: the .p8 is not one PEM PRIVATE KEY block")
```

The endpoints, the topic check, the reason reader and the system clock:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from apns import ApnsEndpoint, SystemApnsClock, apns_reason, check_apns_topic


def main() raises:
    assert_equal(ApnsEndpoint.production().host, "api.push.apple.com")
    assert_equal(ApnsEndpoint.development().host, "api.sandbox.push.apple.com")
    assert_false(ApnsEndpoint.loopback_plaintext(8443).tls)

    check_apns_topic(String("com.example.app"))
    var refused = String()
    try:
        check_apns_topic(String("com.example app"))
    except e:
        refused = String(e)
    assert_equal(refused, "apns: the topic (the app's bundle id) holds a byte outside [A-Za-z0-9.-]")

    var body = List[UInt8]()
    body.extend(Span(String('{"reason":"Unregistered"}').as_bytes()))
    assert_equal(apns_reason(body), "Unregistered")

    var clock = SystemApnsClock()
    assert_true(clock.now_unix_seconds() > Int64(0))
```

A provider for the production endpoint, bound to the reactor of the
`BlockingRuntime` a synchronous program built, in a `ProviderRegistry`.
Nothing is sent:

```mojo module
from std.testing import assert_false, assert_true
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from encoding import hex_decode, pem_encode
from http_client.client import HttpClient
from http_core.transport.kernel_tcp import KernelTcpConnector
from push_provider import DeviceCredential, DeviceTransport, ProviderRegistry
from secret_store import SecretValue
from apns import ApnsEndpoint, ApnsProvider, ApnsSigningKey, SystemApnsClock


def main() raises:
    var der = hex_decode(String(
        "308193020100301306072A8648CE3D020106082A8648CE3D0301070479307702010104"
        "20C9AFA9D845BA75166B5C215767B1D6934E50C3DB36E89B127B8A622B120F6721A00A"
        "06082A8648CE3D030107A1440342000460FED4BA255A9D31C961EB74C6356D68C049B8"
        "923B61FA6CE669622E60F29FB67903FE1008B8BC99A41AE9E95628BC64F2F1B20C2D7E"
        "9F5177A3C294D4462299"
    ).as_bytes())
    var p8 = SecretValue.from_string(pem_encode("PRIVATE KEY", Span(der)))
    var key = ApnsSigningKey.from_p8(p8, String("ABC123DEFG"), String("DEF123GHIJ"))

    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    var provider = ApnsProvider[KernelTcpConnector, SystemApnsClock](
        HttpClient[KernelTcpConnector].with_request_timeout_us(KernelTcpConnector.new(), 10_000_000),
        key^,
        String("com.example.app"),
        ApnsEndpoint.production(),
        SystemApnsClock(),
    )
    assert_true(provider.serves(DeviceTransport.apns()))
    var registry = ProviderRegistry(
        provider^.on_reactor[BlockingRuntime[NoopSink]](rt.reactor())
    )
    # No provider of the registry serves an fcm credential: DEAD, and nothing
    # is sent.
    var outcome = registry.send_via(DeviceCredential.fcm(String("f00d")), String("evt-0001"), String("job.failed"))
    assert_true(outcome.is_dead())
    assert_false(outcome.is_accepted())
```
