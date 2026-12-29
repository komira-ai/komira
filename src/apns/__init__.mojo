"""apns: push_provider's provider for the `apns` transport, over the Apple
Push Notification service's HTTP/2 API with token-based authentication.

- `ApnsProvider[C, K]` (`serves` only `apns`; `send_one[RT](credential,
  id, kind, reactor)`, on the reactor of the caller's runtime `RT`; the
  package starts no runtime) sends one alert push per credential:
  `apns-push-type: alert`, priority 10, the fixed alert `APNS_ALERT_BODY`
  with `mutable-content: 1`,
  and the wake data `id` and `kind` (message.mojo says why an alert push
  and not a background one). Its answer is ACCEPTED (2xx), DEAD (410, or
  400 `BadDeviceToken`, or a token that is not hex) or TRANSIENT
  (outcome.mojo).
- `ApnsOnReactor[C, K, RT, origin]` (`provider^.on_reactor[RT](reactor)`):
  the provider bound to one reactor, as push_provider's
  `PushDeliveryProvider` for a `ProviderRegistry`.
- `ApnsSigningKey.from_p8(p8, key_id, team_id)` reads a team's `.p8` auth
  key and signs the ES256 provider tokens; a key that cannot sign raises
  when it is read, before any send.
- `ApnsEndpoint.production()`, `.development()` and
  `.loopback_plaintext(port)`.
- `ApnsClock` and `SystemApnsClock`: the wall clock the provider reads.
"""

from .clock import ApnsClock, SystemApnsClock
from .message import (
    APNS_ALERT_BODY,
    APNS_DEVELOPMENT_HOST,
    APNS_DEVICE_PATH_PREFIX,
    APNS_EXPIRATION_S,
    APNS_PORT,
    APNS_PRIORITY,
    APNS_PRODUCTION_HOST,
    APNS_PUSH_TYPE,
    apns_device_path,
    apns_wake_json,
    check_apns_topic,
    is_apns_device_token,
)
from .outcome import (
    APNS_BAD_DEVICE_TOKEN,
    APNS_MAX_ERROR_BODY_BYTES,
    apns_outcome,
    apns_reason,
)
from .provider import (
    APNS_TOKEN_REUSE_S,
    ApnsEndpoint,
    ApnsOnReactor,
    ApnsProvider,
)
from .signing_key import APNS_ID_LEN, ApnsSigningKey, check_apns_identifier
