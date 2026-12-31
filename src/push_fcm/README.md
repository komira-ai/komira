# `push_fcm`

## Responsibility

The FCM provider of the push delivery seam: `FcmProvider` is a
`push_provider` `PushDeliveryProvider` that delivers credentials of the
`fcm` transport through gcp_fcm's `FcmClient`.

- It serves `fcm` and no other transport, compared byte for byte (`FCM` is
  not served), so a registry hands it FCM registration tokens only.
- Each send is a wake of the notification's `id` and `kind` and nothing
  else: the `FcmWake` has no `source`, so the message's data map is exactly
  `wake_data(id, kind)`. The message's platform stanzas, which wake a
  backgrounded app on Android, iOS and the web, are gcp_fcm's.
- The answer, as the seam's outcome: gcp_fcm's ACCEPTED (2xx) is ACCEPTED
  and its DEAD (HTTP 404, or FcmError `UNREGISTERED` at any status) is DEAD,
  so the device row is removed. Its TRANSIENT (429, 5xx, no answer) and
  REFUSED (400, 401, 403 and any other status) are both TRANSIENT: a 401 is
  the sender's credentials and a 400 or 403 the request, never proof that
  the device's token is gone, so only DEAD removes a device. Nothing is
  retried.
- One credential's failure is an outcome, so a fan-out goes on: a refused or
  unanswered send is TRANSIENT, and so is a credential whose token is empty,
  for which nothing is sent and no access token asked for (the credential
  is read before the wake, so this holds even when `id` or `kind` is empty).
- What fails every send raises gcp_fcm's error and stops the fan-out: no
  access token (`gcp_fcm: no access token (HTTP <status>); nothing was
  sent`, the token source's own text dropped), an empty access token, an
  empty `id` or `kind`, and a URL http_client refuses (the endpoint's scheme
  and the connector disagree).

Choosing the devices, removing a dead one and logging a failure are the
caller's.

## API

Everything is exported from `push_fcm`:

- `FcmProvider[C: Connector, T: GcpTokenSource, RT: Runtime](client,
  reactor)`, owning the gcp_fcm `FcmClient[C, T]` and the per-core
  `Reactor[RT.Sink]` it is given: every send drives that reactor, and the
  provider starts no runtime of its own; `serves(transport)` and
  `send_one(credential, id, kind)`, the `PushDeliveryProvider` methods. In
  production `T` is the type gcp_fcm's
  `fcm_application_default_token_source` returns (the `firebase.messaging`
  scope) and the client's endpoint is
  `FcmEndpoint.public()`.

## Examples

Every example below runs as a test when the package is built. None opens a
connection or needs credentials: the client sends over http_core's scripted
connector, which answers from a script and records what was written.

One wake through a registry holding the FCM provider. The `apns` credential
is DEAD because no provider serves it. The provider sends on the per-core
reactor its caller gives it (`host_reactor()`, defined in the example,
builds one on the host's backend):

```mojo module
from std.testing import assert_equal, assert_true
from std.sys.info import CompilationTarget
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from std.memory import ArcPointer
from gcp_core import StaticTokenSource
from gcp_fcm import FcmClient
from http_client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from push_fcm import FcmProvider
from push_provider import DeliveryOutcome, DeviceCredential, DeviceTransport, ProviderRegistry


def host_reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_macos():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)
    else:
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)

def answer(status_line: String, body: String) -> List[UInt8]:
    var text = (
        "HTTP/1.1 " + status_line + "\r\nContent-Type: application/json\r\nContent-Length: "
        + String(body.byte_length()) + "\r\nConnection: close\r\n\r\n" + body
    )
    var out = List[UInt8]()
    out.extend(Span(text.as_bytes()))
    return out^


def main() raises:
    var written = ArcPointer[List[UInt8]](List[UInt8]())
    var stream = ScriptedStream.from_read_script_with_capture(
        answer("200 OK", '{"name":"projects/demo-project/messages/0:7"}'), written
    )
    var provider = FcmProvider[ScriptedConnector, StaticTokenSource, BlockingRuntime[NoopSink]](
        FcmClient[ScriptedConnector, StaticTokenSource](
            HttpClient[ScriptedConnector].with_defaults(ScriptedConnector.with_stream_tls(stream^)),
            StaticTokenSource(String("example-bearer-token")),
            String("demo-project"),
        ),
        host_reactor(),
    )
    assert_true(provider.serves(DeviceTransport.fcm()))
    assert_true(not provider.serves(DeviceTransport.webpush()))

    var registry = ProviderRegistry[FcmProvider[ScriptedConnector, StaticTokenSource, BlockingRuntime[NoopSink]]](provider^)
    var devices = List[DeviceCredential]()
    devices.append(DeviceCredential.fcm(String("device-token-1")))
    devices.append(DeviceCredential(DeviceTransport.apns(), String("device-token-2"), String(""), String("")))
    var response = registry.notify(devices, String("evt-0001"), String("job.failed"))
    assert_equal(response.accepted(), 1)
    assert_equal(response.dead(), 1)
    assert_equal(response.dead_positions()[0], 1)

    var request_bytes = written[].copy()
    var request = String(unsafe_from_utf8=Span(request_bytes))
    assert_true(request.startswith("POST /v1/projects/demo-project/messages:send "))
    assert_true('"data":{"id":"evt-0001","kind":"job.failed"},"android"' in request)
```

An answer that does not prove the token dead keeps the device: a 401 is
TRANSIENT, and only a 404 or `UNREGISTERED` is DEAD:

```mojo module
from std.testing import assert_equal
from std.memory import ArcPointer
from gcp_core import StaticTokenSource
from gcp_fcm import FcmClient
from http_client import HttpClient
from http_core.transport.scripted import ScriptedConnector, ScriptedStream
from push_fcm import FcmProvider
from push_provider import DeliveryOutcome, DeviceCredential
from std.sys.info import CompilationTarget
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import BACKEND_EPOLL, BACKEND_KQUEUE, Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime


def host_reactor() raises -> Reactor[NoopSink]:
    comptime if CompilationTarget.is_macos():
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_KQUEUE)
    else:
        return Reactor[NoopSink](NoopSink(_placeholder=UInt8(0)), BACKEND_EPOLL)

def provider_answering(status_line: String, body: String) raises -> FcmProvider[ScriptedConnector, StaticTokenSource, BlockingRuntime[NoopSink]]:
    var text = (
        "HTTP/1.1 " + status_line + "\r\nContent-Type: application/json\r\nContent-Length: "
        + String(body.byte_length()) + "\r\nConnection: close\r\n\r\n" + body
    )
    var script = List[UInt8]()
    script.extend(Span(text.as_bytes()))
    return FcmProvider[ScriptedConnector, StaticTokenSource, BlockingRuntime[NoopSink]](
        FcmClient[ScriptedConnector, StaticTokenSource](
            HttpClient[ScriptedConnector].with_defaults(
                ScriptedConnector.with_stream_tls(ScriptedStream.from_read_script(script^))
            ),
            StaticTokenSource(String("example-bearer-token")),
            String("demo-project"),
        ),
        host_reactor(),
    )


def main() raises:
    var device = DeviceCredential.fcm(String("device-token-1"))

    var unauthenticated = provider_answering(
        "401 Unauthorized", '{"error":{"code":401,"message":"bad credentials","status":"UNAUTHENTICATED"}}'
    )
    assert_equal(unauthenticated.send_one(device, String("evt-0002"), String("job.failed")), DeliveryOutcome.transient())

    var gone = provider_answering(
        "404 Not Found",
        '{"error":{"code":404,"message":"not found","status":"NOT_FOUND","details":[{'
        + '"@type":"type.googleapis.com/google.firebase.fcm.v1.FcmError","errorCode":"UNREGISTERED"}]}}',
    )
    assert_equal(gone.send_one(device, String("evt-0002"), String("job.failed")), DeliveryOutcome.dead())
```
