"""`push_provider`: the seam a push is delivered through, one provider per
transport, and the fan-out of one wake to many device credentials.

  delivery_provider.mojo  `DeviceTransport` (`fcm`, `apns`, `webpush`,
                          `wns`, or any other name a row stores),
                          `DeviceCredential`, `DeliveryOutcome` (ACCEPTED,
                          DEAD or TRANSIENT), the `PushDeliveryProvider`
                          trait (`serves`, `send_one(credential, id,
                          kind, reactor)`) and `wake_data`, a wake's whole
                          data: exactly `{id, kind}`.
  registry.mojo           `ProviderRegistry[*Providers]`: `send_via` routes
                          a credential to the first provider serving its
                          transport (DEAD when none does), and `notify`
                          fans one wake out and answers a `NotifyResponse`
                          whose counts balance.

It sends nothing itself: each transport's provider is its own package.
"""

from .delivery_provider import (
    DeliveryOutcome,
    DeviceCredential,
    DeviceTransport,
    PushDeliveryProvider,
    wake_data,
)
from .registry import NotifyResponse, ProviderRegistry
