# =============================================================================
# notify_client/outcome.mojo -- what a publish or a resolve came to.
# =============================================================================
#
# The service's answers, from its transition table:
#
#   publish  201 {notification, created: true}   CREATED
#            200 {notification, created: false}  REPEATED (the key already
#                                                 made one; nothing changed
#                                                 but a named recipient who
#                                                 had no inbox row yet)
#            200 {notification: null}             NO_RECIPIENTS (an explicit
#                                                 empty recipient list)
#   resolve  200 {notification}                   RESOLVED (it is resolved
#                                                 now, by this call or before)
#            200 {notification: null}             NOTHING_LIVE (no
#                                                 notification has the key)
#   any      another status, {code, message}      FAILED, with the code and
#                                                 the message
#
# and FAILED too for a 2xx whose body is not one of those shapes, and for a
# call that got no answer (client.mojo). `read_notify_reply` never raises:
# a reply it cannot read is a FAILED outcome saying so.
# =============================================================================

from json import JsonValue, parse_json_bytes


comptime NOTIFY_CREATED: Int = 0
comptime NOTIFY_REPEATED: Int = 1
comptime NOTIFY_NO_RECIPIENTS: Int = 2
comptime NOTIFY_RESOLVED: Int = 3
comptime NOTIFY_NOTHING_LIVE: Int = 4
comptime NOTIFY_FAILED: Int = 5

comptime _MAX_DEPTH: Int = 16


def notify_outcome_name(kind: Int) -> String:
    """`created`, `repeated`, `no_recipients`, `resolved`, `nothing_live`,
    `failed`, or `unknown(<n>)`."""
    if kind == NOTIFY_CREATED:
        return String("created")
    if kind == NOTIFY_REPEATED:
        return String("repeated")
    if kind == NOTIFY_NO_RECIPIENTS:
        return String("no_recipients")
    if kind == NOTIFY_RESOLVED:
        return String("resolved")
    if kind == NOTIFY_NOTHING_LIVE:
        return String("nothing_live")
    if kind == NOTIFY_FAILED:
        return String("failed")
    return String("unknown(") + String(kind) + ")"


@fieldwise_init
struct NotifyOutcome(Copyable, Movable):
    """What one call came to (the file header).

    - `kind`: one of the `NOTIFY_*` constants.
    - `http_status`: the status the service answered, 0 when none.
    - `notification_id`: the notification's id, empty when there is none.
    - `code`: the service's error code of a FAILED answer, else empty.
    - `detail`: what failed, for FAILED; empty otherwise."""

    var kind: Int
    var http_status: Int
    var notification_id: String
    var code: String
    var detail: String

    @staticmethod
    def failed(http_status: Int, var code: String, var detail: String) -> NotifyOutcome:
        return NotifyOutcome(NOTIFY_FAILED, http_status, String(), code^, detail^)

    def ok(self) -> Bool:
        """True for every kind but FAILED."""
        return self.kind != NOTIFY_FAILED


def _unreadable(status: Int) -> NotifyOutcome:
    return NotifyOutcome.failed(
        status,
        String(),
        String("HTTP ") + String(status) + ", a reply that is not the service's",
    )


def _read_success(status: Int, doc: JsonValue, resolve: Bool) raises -> NotifyOutcome:
    if not doc.has("notification"):
        return _unreadable(status)
    var n = doc.get("notification")
    if n.is_null():
        var kind = NOTIFY_NOTHING_LIVE if resolve else NOTIFY_NO_RECIPIENTS
        return NotifyOutcome(kind, status, String(), String(), String())
    if not n.is_object() or not n.has("id") or not n.get("id").is_string():
        return _unreadable(status)
    var id = n.get("id").as_string()
    if resolve:
        return NotifyOutcome(NOTIFY_RESOLVED, status, id^, String(), String())
    if not doc.has("created") or not doc.get("created").is_bool():
        return _unreadable(status)
    var kind = NOTIFY_CREATED if doc.get("created").as_bool() else NOTIFY_REPEATED
    return NotifyOutcome(kind, status, id^, String(), String())


def _read_error(status: Int, doc: JsonValue) raises -> NotifyOutcome:
    var code = String()
    var message = String()
    if doc.has("code") and doc.get("code").is_string():
        code = doc.get("code").as_string()
    if doc.has("message") and doc.get("message").is_string():
        message = doc.get("message").as_string()
    var detail = String("HTTP ") + String(status)
    if code.byte_length() > 0:
        detail += String(" ") + code
    if message.byte_length() > 0:
        detail += String(": ") + message
    return NotifyOutcome.failed(status, code^, detail^)


def read_notify_reply(status: Int, body: List[UInt8], resolve: Bool) -> NotifyOutcome:
    """The outcome of one answer (the file header); never raises."""
    var is_success = status >= 200 and status <= 299
    try:
        var doc = parse_json_bytes(body, _MAX_DEPTH)
        if not doc.is_object():
            if is_success:
                return _unreadable(status)
            return NotifyOutcome.failed(status, String(), String("HTTP ") + String(status))
        if is_success:
            return _read_success(status, doc, resolve)
        return _read_error(status, doc)
    except:
        if is_success:
            return _unreadable(status)
        return NotifyOutcome.failed(status, String(), String("HTTP ") + String(status))
