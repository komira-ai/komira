# =============================================================================
# apns/message.mojo -- what one APNs wake sends: the path, the headers'
#   values and the payload.
# =============================================================================
#
#   POST /3/device/<device token>
#   apns-push-type: alert
#   apns-priority: 10
#   apns-topic: <the app's bundle id>
#   apns-expiration: <now + 3600, Unix seconds>
#   {"id":"<id>","kind":"<kind>","aps":{"alert":{"body":"New notification"},"mutable-content":1}}
#
# AN ALERT PUSH, NOT A BACKGROUND ONE. A background push (`apns-push-type:
# background`, priority 5, `content-available: 1`, no alert) is what the
# FCM wake's APNs stanza sends (gcp_fcm), and it is not a reliable wake on
# iOS: the system does not guarantee its delivery, delivers no more than a
# few an hour, drops it for an app the person force-quit, and never runs a
# Notification Service Extension for it. An alert push at priority 10 is
# delivered at once. Its alert is this package's own fixed words,
# `APNS_ALERT_BODY`, never a notification's title or body: the lock screen
# says only that something is there. `mutable-content: 1` lets the app's
# Notification Service Extension, when it has one, fetch the notification
# with the person's token and show it in place of the fixed words.
#
# The payload's members besides `aps` are exactly push_provider's
# `wake_data(id, kind)`: the notification's id and kind and nothing else.
#
# `apns-expiration` is one hour after the send, as gcp_fcm's Web Push TTL:
# a wake that cannot be delivered within the hour is dropped by APNs rather
# than shown late.
#
# THE DEVICE TOKEN is the hex string the app registered: it is the last
# segment of the request path, so a token that is empty or holds a byte
# outside [0-9A-Fa-f] is never sent (`is_apns_device_token`).
#
# THE TOPIC is the app's bundle id: a non-empty run of [A-Za-z0-9.-]
# (`check_apns_topic`), sent as a header value.
# =============================================================================

from json import JsonValue
from push_provider import wake_data


comptime APNS_PRODUCTION_HOST: String = "api.push.apple.com"
comptime APNS_DEVELOPMENT_HOST: String = "api.sandbox.push.apple.com"
comptime APNS_PORT: UInt16 = 443
comptime APNS_PUSH_TYPE: String = "alert"
comptime APNS_PRIORITY: String = "10"
comptime APNS_ALERT_BODY: String = "New notification"
comptime APNS_EXPIRATION_S: Int64 = 3600
comptime APNS_DEVICE_PATH_PREFIX: String = "/3/device/"


def is_apns_device_token(token: String) -> Bool:
    """Whether `token` can be an APNs device token: non-empty, and every
    byte a hex digit."""
    var b = token.as_bytes()
    if len(b) == 0:
        return False
    for i in range(len(b)):
        var c = b[i]
        var ok = (
            (c >= UInt8(ord("0")) and c <= UInt8(ord("9")))
            or (c >= UInt8(ord("a")) and c <= UInt8(ord("f")))
            or (c >= UInt8(ord("A")) and c <= UInt8(ord("F")))
        )
        if not ok:
            return False
    return True


def apns_device_path(token: String) raises -> String:
    """`/3/device/<token>`. Raises unless `is_apns_device_token(token)`."""
    if not is_apns_device_token(token):
        raise Error(
            "apns: a device token is a non-empty run of hex digits"
        )
    return String(APNS_DEVICE_PATH_PREFIX) + token


def check_apns_topic(topic: String) raises:
    """Refuse `topic` unless it is a non-empty run of [A-Za-z0-9.-] (a
    bundle id)."""
    var b = topic.as_bytes()
    if len(b) == 0:
        raise Error("apns: the topic (the app's bundle id) is empty")
    for i in range(len(b)):
        var c = b[i]
        var ok = (
            (c >= UInt8(ord("a")) and c <= UInt8(ord("z")))
            or (c >= UInt8(ord("A")) and c <= UInt8(ord("Z")))
            or (c >= UInt8(ord("0")) and c <= UInt8(ord("9")))
            or c == UInt8(ord("."))
            or c == UInt8(ord("-"))
        )
        if not ok:
            raise Error(
                "apns: the topic (the app's bundle id) holds a byte outside"
                " [A-Za-z0-9.-]"
            )


def apns_wake_json(id: String, kind: String) raises -> String:
    """The payload of the wake for notification `id` of kind `kind`:
    `wake_data(id, kind)` with the member `aps` added, which holds the fixed
    alert and `mutable-content: 1` (module header). Raises only if `json`
    refuses to add a member to a new object."""
    var alert = JsonValue.empty_object()
    alert.set_member(String("body"), JsonValue.from_string(String(APNS_ALERT_BODY)))
    var aps = JsonValue.empty_object()
    aps.set_member(String("alert"), alert^)
    aps.set_member(String("mutable-content"), JsonValue.from_i64(1))
    var payload = wake_data(id, kind)
    payload.set_member(String("aps"), aps^)
    return payload.serialize()
