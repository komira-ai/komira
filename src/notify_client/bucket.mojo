# =============================================================================
# notify_client/bucket.mojo -- the time bucket a recurring condition's dedupe
#   key is stamped with.
# =============================================================================
#
# The notification service makes one notification per dedupe key, ever: a
# publish is an insert-if-absent on the key. So a producer that stamps the key
# with `service_event_bucket(now_us)` gets a rate limit with no state of its
# own: at most one notification per (subject, kind, bucket), 12 an hour and
# 288 a day for a 300-second window, held by the service's unique key across
# the producer's restarts and replicas.
#
# One window, one home. A producer that detects a condition over a window
# ("three restarts in 300 seconds") counts over `SERVICE_EVENT_WINDOW_US`
# too, so the detector and the rate limit cannot disagree.
#
# The bucket floats on an absolute grid (`floor(now_us / W)`), so a condition
# that straddles a grid line is told twice within seconds: the bound is one
# notification per bucket, not one per 300 seconds of wall time. A sliding
# window would need to read back what the service already holds, which a
# publish does not do.
#
# A floor, not a truncation: a division that rounds toward zero would put -1
# and +1 in one bucket 0 and drop a real notification on a clock set before
# the epoch, so the negative arm is spelled out.
# =============================================================================


comptime SERVICE_EVENT_WINDOW_US: Int64 = 300_000_000
"""The bucket's window: 300 seconds, in microseconds."""


def service_event_bucket(now_us: Int64) -> Int64:
    """`floor(now_us / SERVICE_EVENT_WINDOW_US)`, for negative times too.

    For a negative time only a non-negative number is divided, so the answer
    does not depend on how `//` rounds a negative one: with
    `m = -(now_us + 1)` (0 or more, and `Int64.MAX` for `Int64.MIN`, so
    nothing overflows), the floor is `-(m // W) - 1`."""
    if now_us >= Int64(0):
        return now_us // SERVICE_EVENT_WINDOW_US
    var m = -(now_us + Int64(1))
    return -(m // SERVICE_EVENT_WINDOW_US) - Int64(1)
