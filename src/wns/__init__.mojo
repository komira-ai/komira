"""`wns`: Windows Push Notification Services as a push_provider
provider. A wake is a raw notification, `{"id":..,"kind":..}` and nothing
else, POSTed to the device's channel URI with a bearer token the app gets
with its client secret (oauth's `ClientSecretSource`).

  channel.mojo   `wns_channel_refusal`, which passes only an https channel
                 URI on a host under `.notify.windows.com`, and
                 `wns_outcome`: 2xx ACCEPTED, 410 DEAD, anything else
                 TRANSIENT.
  request.mojo   `WnsRequest` and `wns_raw_request`, the `WnsTransport`
                 trait, and the `WnsClock` trait with `SystemWnsClock`.
  provider.mojo  `WnsProvider[S, W, K]`, the `PushDeliveryProvider` for
                 `wns`; the token endpoints and scopes of the two app
                 registrations.
  http.mojo      `WnsHttpTransport[C, RT, origin]`, the wake and token
                 transports over http_client, on the reactor its caller
                 passes in.
"""

from .channel import (
    WNS_CHANNEL_HOST_SUFFIX,
    WNS_STATUS_GONE,
    wns_channel_refusal,
    wns_outcome,
)
from .http import WnsHttpTransport
from .provider import (
    WNS_ENTRA_SCOPE,
    WNS_LIVE_SCOPE,
    WNS_LIVE_TOKEN_ENDPOINT,
    WNS_STATUS_UNAUTHORIZED,
    WnsProvider,
)
from .request import (
    WNS_CACHE_POLICY,
    WNS_CONTENT_TYPE,
    WNS_TTL_S,
    WNS_TYPE_RAW,
    SystemWnsClock,
    WnsClock,
    WnsRequest,
    WnsTransport,
    wns_raw_request,
)
