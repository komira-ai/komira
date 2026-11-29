# =============================================================================
# gcp_fcm/message.mojo -- the FCM HTTP v1 `messages:send` request:
#   the content-blind wake, the request body, the path and the OAuth scope.
# =============================================================================
#
# A wake carries `id` and `kind`, and `source` when the caller gives one,
# and nothing else (`FcmWake`). The device that receives it fetches the
# content over its own authenticated channel (from `source`, or from the
# one service it knows); the push service never sees it. The body is
#
#   {"message":{"token":"<registration token>",
#               "data":{"id":"<id>","kind":"<kind>","source":"<source>"},
#               "android":{"priority":"HIGH"},
#               "apns":{"headers":{"apns-priority":"5",
#                                  "apns-push-type":"background"},
#                       "payload":{"aps":{"content-available":1}}},
#               "webpush":{"headers":{"Urgency":"high","TTL":"3600"}}}}
#
# where the `source` member is written only when the wake has a source. There
# is no `notification` block, so the message is data-only: the app's own code
# runs on receipt and decides what to show. The three platform stanzas wake an
# app that is in the background:
#
#   * `android.priority` HIGH: delivered at once to a device in Doze.
#   * `apns`: a background push (`apns-push-type: background`) at
#     `apns-priority: 5`, the only priority APNs accepts for a background push,
#     with `aps.content-available: 1` (a JSON number), which is what makes iOS
#     run the app for a message that carries no alert.
#   * `webpush`: `Urgency: high`, so a browser's push service delivers it to a
#     device saving power, and `TTL: 3600`, the seconds the push service keeps
#     it for a device that is offline.
#
# The field names and the enum spelling are FCM's v1 REST reference
# (`Message`, `AndroidConfig`, `AndroidMessagePriority`, `ApnsConfig`,
# `WebpushConfig`); the APNs and Web Push header names and values are those
# of APNs and of RFC 8030. Every string value is escaped by json, so a `"` or
# `\` in a token or a wake field cannot leave its string.
#
# `FCM_SCOPE` is the OAuth scope FCM v1 accepts for `messages:send`;
# `fcm_adc_options()` asks Application Default Credentials for a token with
# exactly that scope.
# =============================================================================

from gcp_core import AdcOptions
from json import JsonValue


comptime FCM_HOST: String = "fcm.googleapis.com"
"""The FCM HTTP v1 host."""
comptime FCM_SCOPE: String = "https://www.googleapis.com/auth/firebase.messaging"
"""The OAuth 2.0 scope of FCM HTTP v1 `messages:send`."""
comptime FCM_ANDROID_PRIORITY: String = "HIGH"
"""`AndroidMessagePriority` of every wake."""
comptime _APNS_PRIORITY: String = "5"
comptime _APNS_PUSH_TYPE: String = "background"
comptime _WEBPUSH_URGENCY: String = "high"
comptime _WEBPUSH_TTL_S: String = "3600"


struct FcmWake(Copyable, Movable, Deinitable):
    """What a woken device is told: which item (`id`), what kind of event
    (`kind`) and, when given, which service holds it (`source`). These are
    the message's whole `data` map; there is no field for content. A wake
    built with no `source` sends no `source` key."""

    var id: String
    var kind: String
    var source: Optional[String]

    def __init__(
        out self,
        var id: String,
        var kind: String,
        var source: Optional[String] = None,
    ):
        self.id = id^
        self.kind = kind^
        self.source = source^


def _require(what: String, value: String) raises:
    if value.byte_length() == 0:
        raise Error("gcp_fcm: the " + what + " is empty")


def check_project_id(project_id: String) raises:
    """A project id: non-empty, only `[a-z0-9.:-]` (a project id, or a
    legacy domain-scoped `example.com:project`), and starting with
    `[a-z0-9]`. It is spliced into the request path, so a `/`, `?` or `#`
    would send the request elsewhere. A server that normalises dot
    segments (RFC 3986 section 6.2.2.3) would remove a `..` segment together
    with `projects`, sending the request to `/v1/messages:send`, and a `.`
    segment, sending it to `/v1/projects/messages:send`."""
    var b = project_id.as_bytes()
    if len(b) == 0:
        raise Error("gcp_fcm: the project id is empty")
    for i in range(len(b)):
        var c = b[i]
        var ok = (
            (c >= UInt8(ord("a")) and c <= UInt8(ord("z")))
            or (c >= UInt8(ord("0")) and c <= UInt8(ord("9")))
            or c == UInt8(ord("."))
            or c == UInt8(ord(":"))
            or c == UInt8(ord("-"))
        )
        if not ok:
            raise Error(
                "gcp_fcm: the project id holds a byte outside"
                " [a-z0-9.:-]"
            )
    var first = b[0]
    if not (
        (first >= UInt8(ord("a")) and first <= UInt8(ord("z")))
        or (first >= UInt8(ord("0")) and first <= UInt8(ord("9")))
    ):
        raise Error(
            "gcp_fcm: the project id does not start with [a-z0-9]"
        )


def fcm_send_path(project_id: String) raises -> String:
    """`/v1/projects/<project_id>/messages:send`."""
    check_project_id(project_id)
    return String("/v1/projects/") + project_id + String("/messages:send")


def _string_member(
    mut obj: JsonValue, key: String, value: String
) raises:
    obj.set_member(key.copy(), JsonValue.from_string(value.copy()))


def fcm_message_json(device_token: String, wake: FcmWake) raises -> String:
    """The `messages:send` body for one registration token (module header).
    Refused when the token, the wake's `id` or `kind`, or a `source` it has
    is empty: FCM would answer an empty token with INVALID_ARGUMENT, and an
    empty wake field reaches the device as a wake it cannot act on. A wake
    with no `source` is sent with `id` and `kind` only."""
    _require(String("device token"), device_token)
    _require(String("wake id"), wake.id)
    _require(String("wake kind"), wake.kind)
    if wake.source:
        _require(String("wake source"), wake.source.value())
    var data = JsonValue.empty_object()
    _string_member(data, String("id"), wake.id)
    _string_member(data, String("kind"), wake.kind)
    if wake.source:
        _string_member(data, String("source"), wake.source.value())
    var android = JsonValue.empty_object()
    _string_member(android, String("priority"), String(FCM_ANDROID_PRIORITY))
    var apns_headers = JsonValue.empty_object()
    _string_member(apns_headers, String("apns-priority"), String(_APNS_PRIORITY))
    _string_member(
        apns_headers, String("apns-push-type"), String(_APNS_PUSH_TYPE)
    )
    var aps = JsonValue.empty_object()
    aps.set_member(String("content-available"), JsonValue.from_i64(1))
    var apns_payload = JsonValue.empty_object()
    apns_payload.set_member(String("aps"), aps^)
    var apns = JsonValue.empty_object()
    apns.set_member(String("headers"), apns_headers^)
    apns.set_member(String("payload"), apns_payload^)
    var webpush_headers = JsonValue.empty_object()
    _string_member(webpush_headers, String("Urgency"), String(_WEBPUSH_URGENCY))
    _string_member(webpush_headers, String("TTL"), String(_WEBPUSH_TTL_S))
    var webpush = JsonValue.empty_object()
    webpush.set_member(String("headers"), webpush_headers^)
    var message = JsonValue.empty_object()
    _string_member(message, String("token"), device_token)
    message.set_member(String("data"), data^)
    message.set_member(String("android"), android^)
    message.set_member(String("apns"), apns^)
    message.set_member(String("webpush"), webpush^)
    var body = JsonValue.empty_object()
    body.set_member(String("message"), message^)
    return body.serialize()


def fcm_adc_options() -> AdcOptions:
    """Application Default Credentials options asking for `FCM_SCOPE` and
    nothing else."""
    var scopes = List[String]()
    scopes.append(String(FCM_SCOPE))
    return AdcOptions(scopes^)
