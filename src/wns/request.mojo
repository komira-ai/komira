# =============================================================================
# wns/request.mojo -- the one request a wake is: a raw notification POSTed
#   to the device's channel URI; the transport that sends it; the clock the
#   token's refresh reads.
# =============================================================================
#
#   POST <channel URI>
#   Authorization: Bearer <the provider's access token>
#   Content-Type: application/octet-stream
#   X-WNS-Type: wns/raw
#   X-WNS-Cache-Policy: cache
#   X-WNS-TTL: 3600
#   {"id":"<id>","kind":"<kind>"}
#
# A raw notification is the WNS type that shows nothing: the Windows app
# receives the bytes (in its background task, or while running) and the
# system never draws a toast or a tile from them. The body is push_provider's
# `wake_data(id, kind)`, exactly the two members `id` and `kind`; there is no
# field for content. `X-WNS-Cache-Policy: cache` has WNS keep the wake while
# the device is offline (it keeps the latest one per channel), and
# `X-WNS-TTL: 3600` bounds that to an hour, the lifetime the FCM wake's Web
# Push stanza has.
#
# `WnsRequest` is that request's values (the channel URI, the access token,
# the body); a `WnsTransport` writes it with those headers and answers the
# HTTP status. `WnsHttpTransport` (http.mojo) is the one over http_client; a
# test passes a fake that records what it was given.
#
# `WnsClock` is the wall clock in whole Unix seconds, which the provider's
# `ClientSecretSource` reads to decide when its token is due for a refresh;
# `SystemWnsClock` reads `clock.now_unix_ms`.
#
# ENCAPSULATION: values in and out. `WnsRequest` holds an access token, so it
# is not `Writable`. No pointer crosses this file's API.
# =============================================================================

from clock import now_unix_ms
from push_provider import wake_data


comptime WNS_TYPE_RAW: String = "wns/raw"
comptime WNS_CONTENT_TYPE: String = "application/octet-stream"
comptime WNS_CACHE_POLICY: String = "cache"
comptime WNS_TTL_S: Int = 3600


@fieldwise_init
struct WnsRequest(Copyable, Movable, Deinitable):
    """One wake to one channel (see the file header).

    - `channel_uri`: where it is POSTed, the device's credential.
    - `access_token`: the provider's token, sent as `Bearer <token>`.
    - `body`: the raw notification's bytes, `{"id":..,"kind":..}`."""

    var channel_uri: String
    var access_token: String
    var body: String


def wns_raw_request(
    channel_uri: String, access_token: String, id: String, kind: String
) raises -> WnsRequest:
    """The wake (`id`, `kind`) to `channel_uri` with `access_token`: its
    body is `wake_data(id, kind)` serialized. Raises only if `json` refuses
    to build the wake's object."""
    return WnsRequest(
        channel_uri.copy(),
        access_token.copy(),
        wake_data(id, kind).serialize(),
    )


trait WnsTransport(Movable, Deinitable):
    """How a wake reaches WNS (see the file header)."""

    def post_wake(mut self, request: WnsRequest) raises -> Int:
        """POST `request` to its channel URI with the headers of the file
        header, and answer the HTTP status. Raises only when no answer
        came; a refusal is an answer."""
        ...


trait WnsClock(Movable, Deinitable):
    """The wall clock in whole Unix seconds."""

    def now_unix_seconds(mut self) -> Int64:
        ...


struct SystemWnsClock(Movable, Deinitable, WnsClock):
    """The process wall clock (`CLOCK_REALTIME`), in whole seconds."""

    def __init__(out self):
        pass

    def now_unix_seconds(mut self) -> Int64:
        return now_unix_ms() // Int64(1000)
