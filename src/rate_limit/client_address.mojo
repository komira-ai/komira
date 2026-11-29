# =============================================================================
# client_address.mojo — the client address a per-address budget is keyed by.
# =============================================================================
#
# The address must be one the client cannot choose. Every hop of
# `X-Forwarded-For` that the client sent is the client's to write, and a
# proxy appends the address it received the request from at the right-hand
# end. So the client address is:
#
#   * with no proxy in front (`trusted_proxies` 0), the transport's peer
#     address;
#   * behind `trusted_proxies` proxies that the operator runs, each appending
#     one hop, the hop that the outermost of them appended: the
#     `trusted_proxies`-th hop counted from the right. Whatever the client put
#     to its left is never read, so rotating it does not change the address;
#   * when the header holds fewer hops than that, the request did not pass
#     through every proxy the operator named, so no hop is trusted and the
#     answer is the peer address.
#
# The header value is the field's value, with several `X-Forwarded-For` lines
# joined by commas in the order received (RFC 9110 section 5.3). Hops are
# split at commas and trimmed of spaces and tabs; they are not parsed.
# =============================================================================


struct ClientAddress(ImplicitlyCopyable, Movable):
    """Where the client address comes from: the transport, or the hop the
    outermost of `trusted_proxies()` operator-run proxies appended."""

    var _trusted_proxies: Int

    def __init__(out self, trusted_proxies: Int) raises:
        """Raises `RateLimitError: trusted_proxies must be at least 0`."""
        if trusted_proxies < 0:
            raise Error("RateLimitError: trusted_proxies must be at least 0")
        self._trusted_proxies = trusted_proxies

    def trusted_proxies(self) -> Int:
        """The number of operator-run proxies in front of the service."""
        return self._trusted_proxies

    def of(self, peer: String, forwarded_for: String) -> String:
        """The client address of a request whose transport peer is `peer` and
        whose `X-Forwarded-For` value is `forwarded_for` (empty when absent)."""
        if self._trusted_proxies == 0:
            return peer
        var hops = _hops(forwarded_for)
        if len(hops) < self._trusted_proxies:
            return peer
        return hops[len(hops) - self._trusted_proxies]


def _is_blank(b: UInt8) -> Bool:
    # A space or a tab: the optional whitespace of a list (RFC 9110 5.6.1).
    return b == UInt8(32) or b == UInt8(9)


def _hops(value: String) -> List[String]:
    """`value` split at commas, each part trimmed of spaces and tabs. An empty
    value has no hops."""
    var out = List[String]()
    var b = value.as_bytes()
    var n = len(b)
    if n == 0:
        return out^
    var start = 0
    for i in range(n + 1):
        if i == n or b[i] == UInt8(44):
            var lo = start
            var hi = i
            while lo < hi and _is_blank(b[lo]):
                lo += 1
            while hi > lo and _is_blank(b[hi - 1]):
                hi -= 1
            var part = List[UInt8](capacity=hi - lo)
            for j in range(lo, hi):
                part.append(b[j])
            # `part` is valid UTF-8: `value` is a String, and it was cut only
            # at ASCII bytes (commas, spaces, tabs).
            out.append(String(unsafe_from_utf8=part^))
            start = i + 1
    return out^
