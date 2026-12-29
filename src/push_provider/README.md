# `push_provider`

## Responsibility

The seam a push is delivered through, and the fan-out of one wake to many
devices.

- A push is a wake, never a message. It tells one device that notification
  `id`, of kind `kind`, exists; the device fetches the notification itself,
  with its person's token. The provider seam, `send_one(credential, id,
  kind, reactor)`, has no parameter for a title, a body or anything else a
  notification says, and `wake_data(id, kind)`, the data a wake carries, is
  exactly the two members `id` and `kind`.
- One provider per transport (FCM, APNs, Web Push, WNS). Each maps its
  transport's answer to one `DeliveryOutcome`: ACCEPTED, DEAD (the
  credential will never work again: remove the device row by credential and
  owner) or TRANSIENT (anything else: keep it; nothing is retried). A
  failure of one credential is an outcome; a failure that stops every send,
  such as a provider that cannot get its own access token, raises.
- `ProviderRegistry` hands each credential to the first provider that serves
  its transport. A credential that no provider serves is DEAD, never
  dropped and never an error, so its device registers again over a served
  transport. A new transport is a new provider, never a branch where the
  credentials are fanned out.
- `notify` answers a `NotifyResponse` whose counts balance: accepted + dead
  + transient = sent, one outcome per credential. `sent() == 0` means no
  credential was given, so it never reads like a fan-out whose every send
  was transiently refused. Dead credentials are named by their position in
  the list given, because one token can be registered by two people.

This package sends nothing itself: each transport's provider is its own
package, and choosing the devices, deleting dead ones and logging a failure
are the caller's.

## API

Everything is exported from `push_provider`:

- `DeviceTransport(name)`, and `DeviceTransport.fcm()`, `.apns()`,
  `.webpush()` and `.wns()`; `name()`, and `is_known()` for those four. Any
  other name is a value too, which no provider serves.
- `DeviceCredential(transport, token, webpush_p256dh, webpush_auth)` and
  `DeviceCredential.fcm(token)`. It is not `Writable`, so a credential is
  never printed by accident.
- `DeliveryOutcome.accepted()`, `.dead()` and `.transient()`;
  `is_accepted()`, `is_dead()`, `is_transient()` and `name()`.
- `trait PushDeliveryProvider`: `serves(transport) -> Bool` and
  `send_one[RT: Runtime](mut self, credential, id, kind, mut reactor:
  Reactor[RT.Sink]) raises -> DeliveryOutcome`. The reactor is the caller's:
  a provider sends on it and starts no runtime of its own.
- `wake_data(id, kind)`: the `json` object `{"id": id, "kind": kind}`.
- `ProviderRegistry[*Providers](provider, ...)`: `send_via[RT](credential,
  id, kind, reactor)` for one credential, and `notify[RT](credentials, id,
  kind, reactor)`, which sends to each in order on the caller's reactor and
  answers a `NotifyResponse` (`sent()`, `accepted()`, `dead()`,
  `transient()`, `dead_positions()`). When a provider raises, `notify`
  raises the same error and tries no later credential.

## Examples

Every example below runs as a test when the package is built. None sends
anything.

A provider for one transport, and a fan-out over a registry that has only
that provider. The `apns` credential is DEAD because nothing serves it:

```mojo module
from std.testing import assert_equal
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from push_provider import (
    DeliveryOutcome,
    DeviceCredential,
    DeviceTransport,
    ProviderRegistry,
    PushDeliveryProvider,
    wake_data,
)


struct LoggingFcm(Movable, PushDeliveryProvider):
    """Accepts every FCM credential and keeps the wake it would send."""

    var sent: List[String]

    def __init__(out self):
        self.sent = List[String]()

    def serves(self, transport: DeviceTransport) -> Bool:
        return transport == DeviceTransport.fcm()

    def send_one[
        RT: Runtime
    ](
        mut self,
        credential: DeviceCredential,
        id: String,
        kind: String,
        mut reactor: Reactor[RT.Sink],
    ) raises -> DeliveryOutcome:
        self.sent.append(wake_data(id, kind).serialize())
        return DeliveryOutcome.accepted()


def main() raises:
    var rt = BlockingRuntime[NoopSink].new(NoopSink(_placeholder=UInt8(0)))
    ref reactor = rt.reactor()
    var registry = ProviderRegistry[LoggingFcm](LoggingFcm())
    var devices = List[DeviceCredential]()
    devices.append(DeviceCredential.fcm(String("registration-token-1")))
    devices.append(
        DeviceCredential(
            DeviceTransport.apns(), String("device-token-2"), String(""), String("")
        )
    )
    var response = registry.notify[BlockingRuntime[NoopSink]](
        devices, String("evt-0001"), String("job.failed"), reactor
    )
    assert_equal(response.sent(), 2)
    assert_equal(response.accepted(), 1)
    assert_equal(response.dead(), 1)
    assert_equal(response.transient(), 0)
    assert_equal(response.dead_positions()[0], 1)

    var nothing = registry.notify[BlockingRuntime[NoopSink]](
        List[DeviceCredential](), String("evt-0002"), String("job.failed"), reactor
    )
    assert_equal(nothing.sent(), 0)
```

The values of the seam: a wake's data, the transport names and the
outcomes:

<!-- mojo-hidden from std.testing import assert_equal, assert_false, assert_true -->
```mojo
from push_provider import DeliveryOutcome, DeviceTransport, NotifyResponse, wake_data

assert_equal(wake_data(String("evt-0001"), String("job.failed")).serialize(), '{"id":"evt-0001","kind":"job.failed"}')

assert_true(DeviceTransport.webpush().is_known())
assert_false(DeviceTransport(String("carrier-pigeon")).is_known())
assert_equal(DeviceTransport.wns().name(), "wns")

var outcomes = List[DeliveryOutcome]()
outcomes.append(DeliveryOutcome.transient())
outcomes.append(DeliveryOutcome.dead())
var response = NotifyResponse(outcomes^)
assert_equal(response.accepted() + response.dead() + response.transient(), response.sent())
assert_equal(DeliveryOutcome.transient().name(), "transient")
```
