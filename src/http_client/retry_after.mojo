# =============================================================================
# src/http_client/retry_after.mojo — a response's Retry-After, in seconds
# =============================================================================
#
# A server that answers 429 or 503 may say how long to wait in `Retry-After`
# (RFC 9110 section 10.2.3): whole seconds, or an HTTP date. Only the seconds
# form is read. The value is trimmed of spaces and tabs and read as an
# unsigned 64-bit decimal number, an optional leading `+` allowed; anything
# else reads as absent: the date form, a negative or fractional number, an
# empty value, a number past 2^64 - 1. What a caller does with the wait (a
# floor under its backoff, a cap) is the caller's.
# =============================================================================

from http_client.header_map import HeaderMap


comptime _U64_MAX: UInt64 = UInt64(0xFFFF_FFFF_FFFF_FFFF)


def parse_retry_after_seconds(value: String) -> Optional[UInt64]:
    """The seconds `value` (a `Retry-After` value) holds, or None when it
    does not hold whole seconds."""
    var bytes = value.as_bytes()
    var start = 0
    var end = len(bytes)
    while start < end and (bytes[start] == 32 or bytes[start] == 9):
        start += 1
    while end > start and (bytes[end - 1] == 32 or bytes[end - 1] == 9):
        end -= 1
    if start < end and bytes[start] == 43:  # "+"
        start += 1
    if start == end:
        return None
    var seconds = UInt64(0)
    for i in range(start, end):
        var b = bytes[i]
        if b < 48 or b > 57:
            return None
        var digit = UInt64(b - 48)
        if seconds > (_U64_MAX - digit) // 10:
            return None
        seconds = seconds * 10 + digit
    return seconds


def retry_after_seconds(headers: HeaderMap) -> Optional[UInt64]:
    """The seconds the first `Retry-After` header of `headers` holds, or
    None when there is none or it does not hold whole seconds."""
    var value = headers.get("retry-after")
    if not value:
        return None
    return parse_retry_after_seconds(value.value())
