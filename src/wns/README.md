# `wns`

## Responsibility

Windows Push Notification Services (WNS) as a `push_provider` provider: the
wake of a Windows app's device.

- A wake is a raw notification (`X-WNS-Type: wns/raw`), the WNS type that
  shows nothing on screen: its body is `push_provider`'s `wake_data(id,
  kind)`, exactly `{"id":..,"kind":..}`, and there is no field for content.
  It is POSTed to the device's channel URI with `X-WNS-Cache-Policy: cache`
  and `X-WNS-TTL: 3600`, so WNS holds it for an hour while the device is
  offline.
- The bearer token comes from the app's client id and client secret, with
  oauth's `ClientSecretSource` (the `client_credentials` grant with the
  secret in the form). A Microsoft Store app uses `WNS_LIVE_TOKEN_ENDPOINT`
  with its Package SID and `WNS_LIVE_SCOPE`; an app registered in Microsoft
  Entra ID uses its directory's v2.0 token endpoint with its client id and
  `WNS_ENTRA_SCOPE`. The source serves its token until 60 seconds before it
  expires, by the provider's clock.
- A channel URI is a credential a device registered, and the token is sent
  to it, so `wns_channel_refusal` passes only an `https://` URI whose host is
  a DNS name under `.notify.windows.com`. A refused URI is DEAD at once: no
  token is asked for and nothing is dialled.
- The answer: 2xx ACCEPTED, 410 (the channel expired) DEAD, anything else
  TRANSIENT, and a send that got no answer TRANSIENT too. A 401 also drops
  the held token, so the next send fetches a new one.
- A token that cannot be had raises `wns: no access token: <oauth's error>`
  from `send_one`, which stops the fan-out: no send could succeed. oauth's
  error holds no secret, token or body byte.

## API

Everything is exported from `wns`:

- `WnsProvider[S, W, K](tokens, transport, clock)`: `S` is the token
  source's transport (`TokenEndpointTransport`), `W` the wake's
  (`WnsTransport`), `K` the clock (`WnsClock`). `serves(transport)` is true
  for `wns` alone; `send_one(credential, id, kind)`; `tokens()` and
  `transport()`.
- `wns_channel_refusal(uri)`, "" or the reason, and `wns_outcome(status)`;
  `WNS_CHANNEL_HOST_SUFFIX`, `WNS_STATUS_GONE` and
  `WNS_STATUS_UNAUTHORIZED`.
- `WnsRequest(channel_uri, access_token, body)` and `wns_raw_request(...)`;
  `trait WnsTransport`: `post_wake(request) raises -> Int`, the status,
  raising only when no answer came; `WNS_TYPE_RAW`, `WNS_CONTENT_TYPE`,
  `WNS_CACHE_POLICY` and `WNS_TTL_S`.
- `WnsHttpTransport[C, RT, origin](http, reactor)`: both transports over an
  http_client `HttpClient[C]`; make one for the token source and one for the
  wakes. The runtime is the caller's: `reactor` is the `Reactor[RT.Sink]` of
  the caller's `RT: Runtime`, and the transport borrows it (`origin` is its
  origin). The token transport and the wake transport of one provider take
  two reactors, since a call cannot take two values that borrow one reactor
  mutably. A synchronous caller passes the reactor of a `BlockingRuntime` it
  built; a task on `WorkStealingRuntime` passes a reactor it built in its
  step. The library starts no runtime. The deadline of a call is the
  client's.
- `trait WnsClock` (`now_unix_seconds`) and `SystemWnsClock`.
- `WNS_LIVE_TOKEN_ENDPOINT`, `WNS_LIVE_SCOPE` and `WNS_ENTRA_SCOPE`.

## Examples

Every example below runs as a test when the package is built. None opens a
connection.

A provider over a token endpoint and a WNS that answer from a script: the
first wake is accepted, an expired channel is DEAD, and a channel URI on
another host is DEAD without the token being sent anywhere:

```mojo module
from std.testing import assert_equal
from oauth import ClientSecretSource, TokenEndpointReply, TokenEndpointTransport, render_token_response
from push_provider import DeviceCredential, DeviceTransport
from secret_store import SecretValue
from wns import WNS_LIVE_SCOPE, WNS_LIVE_TOKEN_ENDPOINT, WnsClock, WnsProvider, WnsRequest, WnsTransport


struct OneToken(Movable, TokenEndpointTransport):
    def __init__(out self):
        pass

    def post_form(mut self, url: String, form: String) raises -> TokenEndpointReply:
        return TokenEndpointReply(200, render_token_response("tok-1", 86400, ""))


struct ScriptedWns(Movable, WnsTransport):
    """Answers 410 for the channel `.../?token=gone`, 200 otherwise, and
    keeps every request."""

    var sent: List[WnsRequest]

    def __init__(out self):
        self.sent = List[WnsRequest]()

    def post_wake(mut self, request: WnsRequest) raises -> Int:
        self.sent.append(request.copy())
        if request.channel_uri.endswith("?token=gone"):
            return 410
        return 200


struct At(Movable, WnsClock):
    def __init__(out self):
        pass

    def now_unix_seconds(mut self) -> Int64:
        return 1000


def channel(uri: String) -> DeviceCredential:
    return DeviceCredential(DeviceTransport.wns(), uri.copy(), String(""), String(""))


def main() raises:
    var tokens = ClientSecretSource[OneToken](
        OneToken(),
        SecretValue.from_string("app-secret"),
        client_id="ms-app://s-1-15-2-1111",
        token_endpoint=WNS_LIVE_TOKEN_ENDPOINT,
        scope=WNS_LIVE_SCOPE,
    )
    var wns = WnsProvider[OneToken, ScriptedWns, At](tokens^, ScriptedWns(), At())

    var ok = wns.send_one(channel("https://db5.notify.windows.com/?token=a1"), "evt-0001", "job.failed")
    assert_equal(ok.name(), "accepted")
    assert_equal(wns.transport().sent[0].body, '{"id":"evt-0001","kind":"job.failed"}')
    assert_equal(wns.transport().sent[0].access_token, "tok-1")

    var gone = wns.send_one(channel("https://db5.notify.windows.com/?token=gone"), "evt-0001", "job.failed")
    assert_equal(gone.name(), "dead")

    var elsewhere = wns.send_one(channel("https://collector.example/?token=a1"), "evt-0001", "job.failed")
    assert_equal(elsewhere.name(), "dead")
    assert_equal(len(wns.transport().sent), 2)
```

The outcome map and the channel check on their own:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from wns import WNS_CACHE_POLICY, WNS_CONTENT_TYPE, WNS_ENTRA_SCOPE, WNS_TTL_S, WNS_TYPE_RAW
from wns import wns_channel_refusal, wns_outcome, wns_raw_request

var request = wns_raw_request("https://db5.notify.windows.com/?token=a1", "tok-1", "evt-0001", "job.failed")
assert_equal(request.body, '{"id":"evt-0001","kind":"job.failed"}')
assert_equal(WNS_TYPE_RAW, "wns/raw")
assert_equal(WNS_CONTENT_TYPE, "application/octet-stream")
assert_equal(WNS_CACHE_POLICY, "cache")
assert_equal(WNS_TTL_S, 3600)
assert_equal(WNS_ENTRA_SCOPE, "https://wns.windows.com/.default")

assert_equal(wns_outcome(200).name(), "accepted")
assert_equal(wns_outcome(410).name(), "dead")
assert_equal(wns_outcome(404).name(), "transient")
assert_equal(wns_outcome(401).name(), "transient")

assert_equal(wns_channel_refusal("https://wns2-by3p.notify.windows.com/w/?token=BQYAAAA"), "")
assert_equal(wns_channel_refusal("https://db5.notify.windows.com@collector.example/"), "has a host that is not a DNS name")
```

The production transport over http_client, here over http_core's scripted
connector, which answers from a script and keeps what was written, so no
socket is opened; production passes a TLS connector of its own. The example
is a synchronous caller: it builds the `BlockingRuntime` and passes its
reactor in:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from std.memory import ArcPointer
from async_rt.ops.waker_sink import NoopSink
from async_rt.runtime.blocking_runtime import BlockingRuntime
from http_client.client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from wns import SystemWnsClock, WnsClock, WnsHttpTransport, WnsRequest

var answer = List[UInt8]()
answer.extend(Span(String("HTTP/1.1 410 Gone\r\nContent-Length: 0\r\n\r\n").as_bytes()))
var written = ArcPointer[List[UInt8]](List[UInt8]())
var connector = ScriptedConnector.with_stream_tls(ScriptedStream.from_read_script_with_capture(answer^, written))
var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
ref reactor = rt.reactor()
var transport = WnsHttpTransport[ScriptedConnector, BlockingRuntime[NoopSink], origin_of(reactor)](
    HttpClient[ScriptedConnector].with_defaults(connector^), reactor
)
var status = transport.post_wake(WnsRequest(String("https://db5.notify.windows.com/?token=a1"), String("tok-1"), String("{}")))
assert_equal(status, 410)
assert_true(String(from_utf8_lossy=Span(written[].copy())).startswith("POST /?token=a1 HTTP/1.1\r\n"))

var clock = SystemWnsClock()
assert_true(clock.now_unix_seconds() > 0)
```
