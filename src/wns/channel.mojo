# =============================================================================
# wns/channel.mojo -- which channel URIs a wake may be sent to, and what
#   each answer of WNS means.
# =============================================================================
#
# THE CHANNEL. A WNS device credential is a channel URI, which the Windows
# app got from WNS and registered with the service: for example
# `https://db5.notify.windows.com/?token=AwYAAAB...`. The provider POSTs the
# wake to it with its own access token in `Authorization`, so a URI that
# named any other host would hand that token to whoever registered it. A
# credential is device-supplied input; `wns_channel_refusal(uri)` is "" only
# for a URI that WNS itself could have issued:
#
#   * it starts `https://` (byte for byte: WNS issues no other spelling);
#   * every byte is printable ASCII other than a space, and there is no `#`;
#   * the host, the bytes up to the first `/` or `?`, is a DNS name of
#     letters, digits, `-` and `.` with no empty label, so no userinfo (`@`),
#     port (`:`) or percent-escape can ride in it;
#   * the host, compared without regard to case, ends in
#     `.notify.windows.com` with at least one label before it.
#
# Otherwise it names the first problem. The provider answers DEAD for a
# refused URI without asking for a token or dialling anything: it can never
# be sent to, so its device row is removed and the device registers again.
# A service may call it when a device registers, to refuse such a URI then.
#
# THE ANSWER. `wns_outcome(status)` maps the HTTP status of the send:
#
#   200 to 299       ACCEPTED  (WNS took the wake)
#   410 Gone         DEAD      (the channel expired: the device must get a
#                               new one)
#   anything else    TRANSIENT (400, 401 an expired or refused token, 403,
#                               404, 405, 406 throttled, 413, 5xx, and 0
#                               for a send that got no answer)
#
# A 404 is TRANSIENT, as every status but 410 is: the one dead signal of
# this transport is 410. The provider also drops its held token on a 401
# (provider.mojo).
#
# ENCAPSULATION: `String` and `Int` in, values out. No pointer crosses this
# file's API.
# =============================================================================

from push_provider import DeliveryOutcome


comptime WNS_CHANNEL_HOST_SUFFIX: String = ".notify.windows.com"
comptime WNS_STATUS_GONE: Int = 410

comptime _HTTPS: String = "https://"


def _is_host_byte(c: UInt8) -> Bool:
    return (
        (c >= 0x61 and c <= 0x7A)  # a-z
        or (c >= 0x41 and c <= 0x5A)  # A-Z
        or (c >= 0x30 and c <= 0x39)  # 0-9
        or c == 0x2D  # -
        or c == 0x2E  # .
    )


def _lower(c: UInt8) -> UInt8:
    if c >= 0x41 and c <= 0x5A:
        return c + 0x20
    return c


def wns_channel_refusal(uri: String) -> String:
    """The empty string for a channel URI a wake may be sent to, else the first problem
    (see the file header). Never raises."""
    var b = uri.as_bytes()
    var prefix_text = String(_HTTPS)
    var prefix = prefix_text.as_bytes()
    if len(b) < len(prefix):
        return String("is not an https URL")
    for i in range(len(prefix)):
        if b[i] != prefix[i]:
            return String("is not an https URL")
    for i in range(len(b)):
        if b[i] < 0x21 or b[i] > 0x7E:
            return String("holds a byte that is not printable ASCII")
        if b[i] == 0x23:  # '#'
            return String("has a fragment")
    var start = len(prefix)
    var end = start
    while end < len(b) and b[end] != 0x2F and b[end] != 0x3F:  # '/', '?'
        end += 1
    if end == start:
        return String("has no host")
    var after_dot = True
    for i in range(start, end):
        if not _is_host_byte(b[i]):
            return String("has a host that is not a DNS name")
        if b[i] == 0x2E:
            if after_dot:
                return String("has a host with an empty label")
            after_dot = True
        else:
            after_dot = False
    if after_dot:
        return String("has a host with an empty label")
    var suffix_text = String(WNS_CHANNEL_HOST_SUFFIX)
    var suffix = suffix_text.as_bytes()
    # A label before the suffix: the host is longer than the suffix (the
    # byte before the suffix's `.` is then a label byte, since no label is
    # empty).
    if end - start <= len(suffix):
        return String("is not on notify.windows.com")
    var at = end - len(suffix)
    for i in range(len(suffix)):
        if _lower(b[at + i]) != suffix[i]:
            return String("is not on notify.windows.com")
    return String("")


def wns_outcome(status: Int) -> DeliveryOutcome:
    """The outcome of a send WNS answered with `status`, or 0 for a send
    that got no answer (see the file header)."""
    if status >= 200 and status <= 299:
        return DeliveryOutcome.accepted()
    if status == WNS_STATUS_GONE:
        return DeliveryOutcome.dead()
    return DeliveryOutcome.transient()
