# =============================================================================
# notify_client/key.mojo -- dedupe keys: `<kind>:<part>:<part>...`.
# =============================================================================
#
# The service makes one notification per (environment, app, dedupe key), ever,
# and refuses a key that does not start with its kind and a colon. A key names
# one instance of a condition: its parts are ids (a job id, a review id and a
# reviewer), never customer-authored text. A condition that can clear and come
# back puts what separates one occurrence from the next into the key: an event
# id, the episode (the time the producer first saw it), or a time bucket
# (`bucketed_dedupe_key`).
#
# What the builders refuse, each before anything is sent, so a producer's
# mistake is its own error at once and never a silent collision:
#   * a kind that is not `[a-z][a-z0-9_]{0,62}` (the service's kind rule);
#   * no part at all, an empty part, or a part holding a `:` (the join would
#     make `a` + `b:c` and `a:b` + `c` one key, so two instances would
#     suppress each other);
#   * a byte outside printable ASCII (0x20 to 0x7E);
#   * a key over 200 bytes (the service's limit; a key is never cut, since a
#     cut key could equal another instance's).
#
# A shared package declares no app's kinds: each producer declares its own
# kind constants and passes them here.
# =============================================================================

from .bucket import service_event_bucket


comptime DEDUPE_KEY_MAX_BYTES: Int = 200
"""The longest dedupe key the service accepts, in bytes."""

comptime KIND_MAX_BYTES: Int = 63
"""The longest kind: a letter and up to 62 more bytes."""


def check_kind(kind: String) raises:
    """Refuses a kind that is not `[a-z][a-z0-9_]{0,62}`."""
    var b = kind.as_bytes()
    if len(b) == 0:
        raise Error("notify_client: the kind is empty")
    if len(b) > KIND_MAX_BYTES:
        raise Error("notify_client: the kind is over 63 bytes")
    if b[0] < UInt8(ord("a")) or b[0] > UInt8(ord("z")):
        raise Error("notify_client: the kind does not start with a letter a to z")
    for i in range(1, len(b)):
        var c = b[i]
        var ok = (
            (c >= UInt8(ord("a")) and c <= UInt8(ord("z")))
            or (c >= UInt8(ord("0")) and c <= UInt8(ord("9")))
            or c == UInt8(ord("_"))
        )
        if not ok:
            raise Error("notify_client: the kind holds a byte outside [a-z0-9_]")


def _check_part(part: String, index: Int) raises:
    var b = part.as_bytes()
    if len(b) == 0:
        raise Error(String("notify_client: key part ") + String(index) + " is empty")
    for i in range(len(b)):
        var c = b[i]
        if c == UInt8(ord(":")):
            raise Error(String("notify_client: key part ") + String(index) + " holds a ':'")
        if c < UInt8(0x20) or c > UInt8(0x7E):
            raise Error(
                String("notify_client: key part ")
                + String(index)
                + " holds a byte outside printable ASCII"
            )


def dedupe_key(kind: String, parts: List[String]) raises -> String:
    """`<kind>:<parts[0]>:<parts[1]>...`, refused as the file header says."""
    check_kind(kind)
    if len(parts) == 0:
        raise Error("notify_client: a dedupe key needs at least one part")
    var out = kind.copy()
    for i in range(len(parts)):
        _check_part(parts[i], i)
        out += ":"
        out += parts[i]
    if out.byte_length() > DEDUPE_KEY_MAX_BYTES:
        raise Error("notify_client: the dedupe key is over 200 bytes")
    return out^


def bucketed_dedupe_key(kind: String, parts: List[String], now_us: Int64) raises -> String:
    """`dedupe_key(kind, parts)` with `service_event_bucket(now_us)` as its last
    part: one notification per instance per 300-second bucket."""
    var with_bucket = parts.copy()
    with_bucket.append(String(service_event_bucket(now_us)))
    return dedupe_key(kind, with_bucket)
