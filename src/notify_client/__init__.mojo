"""`notify_client`: publish and resolve an app's notifications on the
notification service, never raising into the caller and naming each failure
once; and the time bucket and dedupe-key builders a producer keys its
notifications with.

  bucket.mojo   `SERVICE_EVENT_WINDOW_US` (300 seconds) and
                `service_event_bucket`, `floor(now_us / window)` for negative
                times too.
  key.mojo      `dedupe_key` (`<kind>:<part>:...`), `bucketed_dedupe_key`
                (the bucket as the last part) and `check_kind`, each refusing
                a key the service would refuse or that could collide.
  notice.mojo   `Notice`, `NotifyPerson`, the `SEVERITY_*` names and
                `notice_json`, the request body.
  outcome.mojo  `NotifyOutcome`, the `NOTIFY_*` kinds, `notify_outcome_name`
                and `read_notify_reply`, which never raises.
  client.mojo   `NotifyClient[C: Connector, T: TokenEndpointTransport]` and
                its `publish` and `resolve`, `NotifyEndpoint`,
                `HttpTokenTransport` (oauth's token-endpoint transport over
                http_client) and `failure_line`.

The package declares no app's kinds and reads no environment.
"""

from .bucket import SERVICE_EVENT_WINDOW_US, service_event_bucket
from .key import (
    DEDUPE_KEY_MAX_BYTES,
    KIND_MAX_BYTES,
    bucketed_dedupe_key,
    check_kind,
    dedupe_key,
)
from .notice import (
    SEVERITY_CRITICAL,
    SEVERITY_ERROR,
    SEVERITY_INFO,
    SEVERITY_WARNING,
    Notice,
    NotifyPerson,
    notice_json,
)
from .outcome import (
    NOTIFY_CREATED,
    NOTIFY_FAILED,
    NOTIFY_NOTHING_LIVE,
    NOTIFY_NO_RECIPIENTS,
    NOTIFY_REPEATED,
    NOTIFY_RESOLVED,
    NotifyOutcome,
    notify_outcome_name,
    read_notify_reply,
)
from .client import (
    FORM_CONTENT_TYPE,
    JSON_CONTENT_TYPE,
    LOOPBACK_HOST,
    NOTIFY_PATH,
    HttpTokenTransport,
    NotifyClient,
    NotifyEndpoint,
    failure_line,
)
