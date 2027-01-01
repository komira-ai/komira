# `push_provider`

## Responsibility

The seam a push is delivered through, and the fan-out of one wake to many
devices.

- A push is a wake, never a message. It tells one device that notification
  `id`, of kind `kind`, exists; the device fetches the notification itself,
  with its person's token. The provider seam, `send_one(credential, id,
  kind)`, has no parameter for a title, a body or anything else a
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
  `send_one(mut self, credential, id, kind) raises -> DeliveryOutcome`.
- `wake_data(id, kind)`: the `json` object `{"id": id, "kind": kind}`.
- `ProviderRegistry[*Providers](provider, ...)`: `send_via(credential, id,
  kind)` for one credential, and `notify(credentials, id, kind)`, which
  sends to each in order and answers a `NotifyResponse` (`sent()`,
  `accepted()`, `dead()`, `transient()`, `dead_positions()`). When a
  provider raises, `notify` raises the same error and tries no later
  credential.

## Examples

Every example below runs as a test when the package is built. None sends
anything.

A provider for one transport, and a fan-out over a registry that has only
that provider. The `apns` credential is DEAD because nothing serves it:

```mojo module
from std.testing import assert_equal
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

    def send_one(
        mut self, credential: DeviceCredential, id: String, kind: String
    ) raises -> DeliveryOutcome:
        self.sent.append(wake_data(id, kind).serialize())
        return DeliveryOutcome.accepted()


def main() raises:
    var registry = ProviderRegistry[LoggingFcm](LoggingFcm())
    var devices = List[DeviceCredential]()
    devices.append(DeviceCredential.fcm(String("registration-token-1")))
    devices.append(
        DeviceCredential(
            DeviceTransport.apns(), String("device-token-2"), String(""), String("")
        )
    )
    var response = registry.notify(devices, String("evt-0001"), String("job.failed"))
    assert_equal(response.sent(), 2)
    assert_equal(response.accepted(), 1)
    assert_equal(response.dead(), 1)
    assert_equal(response.transient(), 0)
    assert_equal(response.dead_positions()[0], 1)

    var nothing = registry.notify(List[DeviceCredential](), String("evt-0002"), String("job.failed"))
    assert_equal(nothing.sent(), 0)
```

The values of the seam: a wake's data, the transport names and the
outcomes:

```mojo module
from std.testing import assert_equal, assert_false, assert_true
from push_provider import DeliveryOutcome, DeviceTransport, NotifyResponse, wake_data


def main() raises:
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

## Build files

This package is built with buildrules' `mojo_package` and packaged for mopm as `komira-ai/push_provider`, version 0.1.0 (`mopm.toml`). The library is `src/push_provider/`, its tests are `tests/`. It depends on json, a sibling directory (`[dependencies]` of `mopm.toml`), so the `.conda` of this package records `mojo-komira-ai.json >=0.1,<0.2` as a dependency and holds none of that package's files: installing `push_provider` installs it with it. The files that are not sources:

| file | what |
|---|---|
| `mopm.toml` | the mopm manifest: name, version, the Mojo version, the dependencies and where the library and its tests are |
| `mopm.lock` | the toolchain pins and the path dependencies (no registry is reached: every dependency is a sibling) |
| `mopm-toolchain.toml` | the exact mopm and Mojo versions the build uses |
| `coverage_held` | the coverage metrics this package holds at the 99% target, one per line (`line`, `branch`), read by the coverage gate |
| `buildrules.mojo.lock.bzl`, `buildrules.mojo.bzl` | written by `buildrules mojo sync` from the files above and from the manifests of the dependencies; `buildrules mojo check` fails when they are stale |

`:lib` is the library file and exists only once every test of `tests/` has passed. After any change to a source, a test, or a manifest of this package or of a dependency, run `buildrules mojo sync`, commit what it writes, and build `komira//src/push_provider:lib` on the farm. A test file that the sync has not listed is not run: run the sync after adding one.

`:conda` is buildrules' `mojo_conda` over `:lib`: the `.conda` of the mopm package (`mojo-komira-ai.push_provider-0.1.0-mojo1.3.0_0.conda`), which therefore exists only once the tests have passed. Publishing it (`mopm publish`) uploads, so it is a step of a CI job that takes that file, not a build action.

`:push_provider` is `:lib` as komira's Mojo rules take it (`mojo_adopted_library`). Its `deps` are the adopted target of each package in `[dependencies]`, and the rule refuses a list that is not the closure `:lib` was built from. It also compiles and runs the README's examples above (`[tests][readme]`) against `:lib`; the tests are not run again.
