# =============================================================================
# notify_signal/share.mojo -- a person's inbox share on the relay, and the
#   signal it carries.
# =============================================================================
#
# Each person has one share on the environment's relay, owned by the
# notification service's app (docs/design/environment_relay.md, section 3):
#
#   <app>/inbox/<segment of the person's sub>     e.g. notifications/inbox/u-7f3a
#
# The service publishes into it when that person's inbox changed, and grants
# the person's browser a ticket for it, so both sides name the share with
# `inbox_share` and cannot drift.
#
# THE SEGMENT. A share segment is 1 to 64 bytes of ALPHA, DIGIT, `.`, `_`,
# `~` and `-`; a `sub` is 1 to 256 printable ASCII bytes. A sub that is
# already a segment, and does not start with `~`, is its own segment. Any
# other sub becomes `~` and the first 62 lowercase hex digits of its SHA-256:
# 63 bytes, a valid segment, and never equal to a verbatim one (a verbatim
# segment never starts with `~`). So every person has exactly one share, and
# two people share one only through a collision of 248 bits of SHA-256.
#
# THE SIGNAL. `INBOX_REF` is the signal's only content: the relay writes
#
#   {"type":"stale","share":"notifications/inbox/u-7f3a","ref":"inbox"}
#
# and a browser that receives it marks its inbox views stale and refetches
# them from the service's API. No id, kind, title or body of a notification
# is ever in a signal; the relay never holds a notification.
#
# Refusals raise `relay: <code>`, the codes `relay_sdk` gives: `bad_body`
# for a sub outside its grammar, `bad_share` for an app name outside its
# grammar. The text never repeats the value refused.
# =============================================================================

from crypto import hex_lower_array_32, sha256
from relay import is_app_name
from relay_sdk import ShareId, Signal, check_subject


comptime INBOX_REF: String = "inbox"
comptime INBOX_SEGMENT: String = "inbox"
comptime SEGMENT_MAX_BYTES: Int = 64
comptime HASHED_SEGMENT_HEX_DIGITS: Int = 62


def _is_segment_byte(c: UInt8) -> Bool:
    return (
        (c >= UInt8(ord("a")) and c <= UInt8(ord("z")))
        or (c >= UInt8(ord("A")) and c <= UInt8(ord("Z")))
        or (c >= UInt8(ord("0")) and c <= UInt8(ord("9")))
        or c == UInt8(ord("."))
        or c == UInt8(ord("_"))
        or c == UInt8(ord("~"))
        or c == UInt8(ord("-"))
    )


def _is_verbatim(sub: String) -> Bool:
    """`sub` is a segment and does not start with `~`. The caller has
    checked it is not empty."""
    var b = sub.as_bytes()
    if len(b) > SEGMENT_MAX_BYTES or b[0] == UInt8(ord("~")):
        return False
    for i in range(len(b)):
        if not _is_segment_byte(b[i]):
            return False
    return True


def inbox_segment(sub: String) raises -> String:
    """The share segment of a person's `sub` (the file header). Raises
    `relay: bad_body` for a sub outside 1 to 256 printable ASCII bytes."""
    check_subject(sub)
    if _is_verbatim(sub):
        return sub.copy()
    var hex = hex_lower_array_32(sha256(sub.as_bytes()))
    return String("~") + String(hex[byte=0:HASHED_SEGMENT_HEX_DIGITS])


def inbox_share(app: String, sub: String) raises -> ShareId:
    """`<app>/inbox/<inbox_segment(sub)>`. Raises `relay: bad_share` for an
    app name outside `[a-z][a-z0-9-]{0,62}`, and `relay: bad_body` for a sub
    outside its grammar."""
    if not is_app_name(app):
        raise Error("relay: bad_share")
    return ShareId(app + "/" + INBOX_SEGMENT + "/" + inbox_segment(sub))


def inbox_signal() raises -> Signal:
    """The signal an inbox change sends: `ref` `inbox` and no cursor."""
    return Signal(INBOX_REF)
