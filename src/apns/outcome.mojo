# =============================================================================
# apns/outcome.mojo -- APNs's answer to one send, as push_provider's
#   `DeliveryOutcome`.
# =============================================================================
#
# APNs answers 200 with no body when it accepts a push, and otherwise a
# status with the body `{"reason":"<Reason>"}` (and, on 410, a timestamp).
# The map:
#
#   2xx                       ACCEPTED
#   410, any reason           DEAD: the device token is no longer active for
#                             the topic (`Unregistered`, `ExpiredToken`)
#   400 `BadDeviceToken`      DEAD: the token is not a token of this
#                             environment
#   anything else             TRANSIENT
#
# So every other 400 (`DeviceTokenNotForTopic`, `BadTopic`, `TopicDisallowed`,
# `PayloadEmpty`, ...) keeps the device: each names the provider's own
# configuration or request, not the device. A 403 (`ExpiredProviderToken`,
# `InvalidProviderToken`) is the provider token's, not the device's. A 413
# (`PayloadTooLarge`) is the payload's. 429 (`TooManyRequests`,
# `TooManyProviderTokenUpdates`), 500 and 503 are APNs's own state.
#
# The reason is read byte for byte (`baddevicetoken` is not
# `BadDeviceToken`), and only from a body of at most
# `APNS_MAX_ERROR_BODY_BYTES` that parses as a JSON object with a string
# `reason`; any other body has no reason, so a 400 with it is TRANSIENT.
#
# A provider pointed at the wrong environment (a development token sent to
# the production endpoint, or the reverse) is answered `BadDeviceToken` for
# every device, and every one is DEAD. The endpoint is configuration,
# checked once where the service is deployed.
# =============================================================================

from json import parse_json_bytes
from push_provider import DeliveryOutcome


comptime APNS_MAX_ERROR_BODY_BYTES: Int = 4096
comptime APNS_BAD_DEVICE_TOKEN: String = "BadDeviceToken"


def apns_reason(body: List[UInt8]) -> String:
    """The `reason` of an APNs error body, or the empty string when the
    body is longer than `APNS_MAX_ERROR_BODY_BYTES` or is not a JSON object
    whose `reason` is a string."""
    if len(body) > APNS_MAX_ERROR_BODY_BYTES:
        return String()
    try:
        return parse_json_bytes(body, 2).get(String("reason")).as_string()
    except:
        return String()


def apns_outcome(status: Int, body: List[UInt8]) -> DeliveryOutcome:
    """The outcome of a send APNs answered with `status` and `body` (module
    header for the map)."""
    if status >= 200 and status < 300:
        return DeliveryOutcome.accepted()
    if status == 410:
        return DeliveryOutcome.dead()
    if status == 400 and apns_reason(body) == String(APNS_BAD_DEVICE_TOKEN):
        return DeliveryOutcome.dead()
    return DeliveryOutcome.transient()
