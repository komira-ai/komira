# =============================================================================
# webpush/provider.mojo: `WebPushProvider`, the Web Push transport of the
#   push delivery seam (RFC 8030 with VAPID, RFC 8292), and
#   `WebPushOnReactor`, which binds it to the reactor its sends run on
# =============================================================================
#
# A Web Push credential is a browser's subscription: the endpoint URL of its
# push resource (`DeviceCredential.token`) and the two keys the message is
# encrypted for (`webpush_p256dh`, `webpush_auth`, base64url). One wake is
#
#   POST <endpoint>
#   TTL: 3600
#   Urgency: high
#   Content-Encoding: aes128gcm
#   Content-Type: application/octet-stream
#   Authorization: vapid t=<JWT>, k=<public key>     (vapid.mojo)
#   <webpush_encrypt of wake_data(id, kind)>         (message.mojo)
#
# The body is the wake's whole data, `{"id":...,"kind":...}`, encrypted for
# the subscription, so the push service sees nothing of it and the browser's
# service worker reads only the id and kind. TTL 3600 and urgency high are
# the wake's shape on every transport (the FCM wake's Web Push stanza is the
# same). The push service's answer maps to the seam's outcome
# (`webpush_outcome`): any 2xx is ACCEPTED (RFC 8030 section 5 answers 201),
# 404 and 410 are DEAD (the subscription expired or was removed, section
# 7.3), and every other status is TRANSIENT: a 400, 401, 403 or 413 is a
# refusal of this request, a 429 or 5xx the service's own state, and neither
# says the subscription is gone.
#
# ORDER, and what raises. `send_one`
#   1. builds the wake and raises when it is longer than a push message holds
#      (the same for every credential, so the fan-out stops);
#   2. reads the credential (`WebPushSubscription.from_credential`): a
#      credential that can never be sent to (not a webpush one, an endpoint
#      that is not an https URL of a public DNS host on port 443, a key that is not
#      base64url, of the wrong length or not a P-256 point) is DEAD, with
#      nothing sent;
#   3. reads the clock and signs the VAPID token, and raises when the clock
#      reads 0 or less: without a token no push service accepts a message;
#   4. encrypts, and raises what `webpush_encrypt` raises (the system CSPRNG
#      failing): the subscription's keys were checked in step 2;
#   5. sends. A send with no answer (refused, reset, past the HttpClient's
#      request timeout) is TRANSIENT, except `HttpError[URL_INVALID]`, which
#      raises: the endpoints' scheme and the connector disagree, so every
#      send would fail the same way.
#
# THE DEADLINE of one send is the request timeout of the `HttpClient` the
# provider is given (`HttpClient.with_request_timeout_us`); its 600-second
# default is the caller's to shorten.
#
# THE RUNTIME is the caller's (docs/design/work_stealing_runtime.md, "A
# library never picks or starts a runtime"): `send_one[RT]` sends on the
# reactor its caller passes, the one `HttpClient.send_buffered[RT]` takes, of
# the runtime `RT` the program built, and the provider starts no runtime of
# its own. A synchronous caller passes the reactor of its `BlockingRuntime`.
# `WebPushOnReactor` holds a provider and a borrow of one such reactor, and
# is the `PushDeliveryProvider` a `ProviderRegistry` routes through, whose
# `send_one` takes no reactor.
#
# THE ENDPOINT is chosen by whoever registered the subscription, so it is
# held to what a push service's URL is: `WebPushEndpoints.https()` takes an
# https URL of visible ASCII with no user information and no fragment, whose
# host is a public DNS name (two or more labels, the last starting with a
# letter, so no IP literal; not `localhost` or a name under `localhost`,
# `local` or `internal`) and whose port is 443. A wake can then reach only
# port 443 of a named host, and the endpoint cannot write its own request
# line or headers. A public name that resolves to an internal address is not
# refused here: that needs the dial's own address check. `WebPushEndpoints.loopback_plaintext()` takes
# only plain http to 127.0.0.1 with a port, for a fake push service in a
# test.
#
# A response's body is not read: the outcome is the status alone, and no
# text of the push service's answer, and no endpoint, is kept or raised.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from crypto import p256_ecdh
from encoding import base64_url_decode_nopad
from http_client.body import BytesBody
from http_client.client import HttpClient, build_request_with_body
from http_client.header_map import HeaderMap
from http_client.url import Url
from http_core.codec.types import HttpMethod
from http_core.transport.io_stream import Connector
from push_provider import (
    DeliveryOutcome,
    DeviceCredential,
    DeviceTransport,
    PushDeliveryProvider,
    wake_data,
)

from .message import (
    AUTH_SECRET_SIZE,
    MAX_PLAINTEXT_SIZE,
    PUBLIC_KEY_SIZE,
    webpush_encrypt,
)
from .vapid import (
    VAPID_TOKEN_LIFETIME_SECONDS,
    VapidClock,
    VapidKey,
    _strip_padding,
    check_vapid_subject,
    vapid_audience,
)


comptime WEBPUSH_TTL_SECONDS: Int = 3600
"""The `TTL` of every wake: a push service keeps an undelivered wake for an
hour."""
comptime WEBPUSH_URGENCY: String = "high"
"""The `Urgency` of every wake (RFC 8030 section 5.3)."""
comptime WEBPUSH_CONTENT_ENCODING: String = "aes128gcm"
comptime WEBPUSH_CONTENT_TYPE: String = "application/octet-stream"
comptime WEBPUSH_PORT: UInt16 = 443
comptime _URL_INVALID: String = "HttpError[URL_INVALID]"
comptime _LOOPBACK_HOST: String = "127.0.0.1"


def webpush_outcome(status: Int) -> DeliveryOutcome:
    """What a push service's HTTP status means for the subscription: 200 to
    299 ACCEPTED, 404 and 410 DEAD, anything else TRANSIENT."""
    if status >= 200 and status <= 299:
        return DeliveryOutcome.accepted()
    if status == 404 or status == 410:
        return DeliveryOutcome.dead()
    return DeliveryOutcome.transient()


def _is_lower_letter(c: UInt8) -> Bool:
    return c >= UInt8(ord("a")) and c <= UInt8(ord("z"))


def _is_local_name(lowered: String) -> Bool:
    """`localhost`, or a name under `localhost`, `local` (mDNS) or
    `internal` (a private network's names)."""
    return (
        lowered == "localhost"
        or lowered.endswith(".localhost")
        or lowered.endswith(".local")
        or lowered.endswith(".internal")
    )


def _check_dns_host(host: String) raises:
    """Refuses a host that is not a public DNS name of a push service: two or
    more non-empty labels of `[a-z0-9-]` (after lower-casing) separated by
    dots, the last one starting with a letter (so no IPv4 literal in any of
    the forms a resolver accepts), and not a local name (`_is_local_name`).
    A single label is refused: a resolver's search domain would complete it
    to a name of the local network. An IPv6 literal holds a `:` and is
    refused by the byte check."""
    var lowered = host.lower()
    var b = lowered.as_bytes()
    var label_start = 0
    var last_label = 0
    for i in range(len(b) + 1):
        if i == len(b) or b[i] == UInt8(ord(".")):
            if i == label_start:
                raise Error("webpush: the endpoint's host is not a DNS name")
            last_label = label_start
            label_start = i + 1
            continue
        var c = b[i]
        if not (
            _is_lower_letter(c)
            or (c >= UInt8(ord("0")) and c <= UInt8(ord("9")))
            or c == UInt8(ord("-"))
        ):
            raise Error("webpush: the endpoint's host is not a DNS name")
    # The loop refused an empty host and an empty label, so the last label
    # (after the last dot, or the whole host) has a first byte.
    if _is_local_name(lowered):
        raise Error("webpush: the endpoint's host is a local name")
    if last_label == 0 or not _is_lower_letter(b[last_label]):
        raise Error("webpush: the endpoint's host is not a DNS name")


struct WebPushEndpoints(ImplicitlyCopyable, Movable):
    """Which endpoint URLs a provider sends to (module header):
    `https()` in production, `loopback_plaintext()` in a test."""

    var _loopback_plaintext: Bool

    def __init__(out self, *, _loopback_plaintext: Bool):
        self._loopback_plaintext = _loopback_plaintext

    @staticmethod
    def https() -> WebPushEndpoints:
        """https to port 443 of a DNS host, with no user information."""
        return WebPushEndpoints(_loopback_plaintext=False)

    @staticmethod
    def loopback_plaintext() -> WebPushEndpoints:
        """Plain http to 127.0.0.1 with a port, and nothing else: a fake
        push service in a test."""
        return WebPushEndpoints(_loopback_plaintext=True)

    def is_loopback_plaintext(self) -> Bool:
        return self._loopback_plaintext

    def check(self, endpoint: String) raises -> Url:
        """`endpoint` parsed, when it is one these endpoints take.

        Raises (never quoting the endpoint, which is a credential):
            "webpush: the endpoint holds a byte outside visible ASCII"
            "webpush: the endpoint carries a fragment"
            "webpush: the endpoint is not a URL"
            "webpush: the endpoint carries user information"
            "webpush: the endpoint is not https"
            "webpush: the endpoint's host is not a DNS name"
            "webpush: the endpoint's host is a local name"
            "webpush: the endpoint's port is not 443"
            "webpush: a plaintext endpoint must be http://127.0.0.1 with a
             port"
        """
        # The path and query go into the request line as they are, so a
        # space, a control byte (CR, LF) or a non-ASCII byte would let the
        # endpoint write its own request line and headers.
        var bytes = endpoint.as_bytes()
        for i in range(len(bytes)):
            if bytes[i] <= UInt8(0x20) or bytes[i] >= UInt8(0x7F):
                raise Error(
                    "webpush: the endpoint holds a byte outside visible ASCII"
                )
        if endpoint.find("#").or_else(-1) >= 0:
            raise Error("webpush: the endpoint carries a fragment")
        var url: Url
        try:
            url = Url.parse(endpoint)
        except:
            raise Error("webpush: the endpoint is not a URL")
        if url.userinfo.byte_length() > 0:
            raise Error("webpush: the endpoint carries user information")
        if self._loopback_plaintext:
            if (
                not url.is_http()
                or url.host != String(_LOOPBACK_HOST)
                or url.port == UInt16(0)
            ):
                raise Error(
                    "webpush: a plaintext endpoint must be http://127.0.0.1"
                    " with a port"
                )
            return url^
        if not url.is_https():
            raise Error("webpush: the endpoint is not https")
        _check_dns_host(url.host)
        if url.port != UInt16(0) and url.port != WEBPUSH_PORT:
            raise Error("webpush: the endpoint's port is not 443")
        return url^


def _decode_key(text: String, what: String) raises -> List[UInt8]:
    try:
        return base64_url_decode_nopad(_strip_padding(text))
    except:
        raise Error("webpush: the " + what + " is not base64url")


struct WebPushSubscription(Movable, Deinitable):
    """A Web Push credential read and checked: the endpoint, the user
    agent's public key and the authentication secret. Not `Writable`: it is
    a credential."""

    var endpoint: String
    var p256dh: Array[UInt8, 65]
    var auth: Array[UInt8, 16]

    def __init__(
        out self,
        var endpoint: String,
        var p256dh: Array[UInt8, 65],
        var auth: Array[UInt8, 16],
    ):
        self.endpoint = endpoint^
        self.p256dh = p256dh^
        self.auth = auth^

    def url(self) raises -> Url:
        """The endpoint parsed. `from_credential` parsed it already, so this
        raises only as `Url.parse` would have there."""
        return Url.parse(self.endpoint)

    @staticmethod
    def from_credential(
        credential: DeviceCredential, endpoints: WebPushEndpoints
    ) raises -> WebPushSubscription:
        """The subscription `credential` holds, when it is a webpush one
        that can be sent to: its token passes `endpoints.check`, its
        `webpush_p256dh` is a P-256 point and its `webpush_auth` 16 bytes,
        each base64url with or without padding.

        Raises, besides what `WebPushEndpoints.check` raises:
            "webpush: the credential's transport is not webpush"
            "webpush: the p256dh key is not base64url"
            "webpush: the p256dh key must be 65 bytes, got <n>"
            "webpush: the p256dh key is not a point on P-256"
            "webpush: the auth secret is not base64url"
            "webpush: the auth secret must be 16 bytes, got <n>"
        """
        if credential.transport != DeviceTransport.webpush():
            raise Error("webpush: the credential's transport is not webpush")
        _ = endpoints.check(credential.token)
        var key = _decode_key(credential.webpush_p256dh, String("p256dh key"))
        if len(key) != PUBLIC_KEY_SIZE:
            raise Error(
                "webpush: the p256dh key must be 65 bytes, got "
                + String(len(key))
            )
        var one = Array[UInt8, 32](fill=UInt8(0))
        one[31] = UInt8(1)
        try:
            # 1 * P is P: p256_ecdh refuses exactly the encodings and points
            # webpush_encrypt would, so a key that passes here encrypts.
            _ = p256_ecdh(Span[UInt8](one), Span[UInt8](key))
        except:
            raise Error("webpush: the p256dh key is not a point on P-256")
        var secret = _decode_key(credential.webpush_auth, String("auth secret"))
        if len(secret) != AUTH_SECRET_SIZE:
            raise Error(
                "webpush: the auth secret must be 16 bytes, got "
                + String(len(secret))
            )
        var p256dh = Array[UInt8, 65](fill=UInt8(0))
        for i in range(PUBLIC_KEY_SIZE):
            p256dh[i] = key[i]
        var auth = Array[UInt8, 16](fill=UInt8(0))
        for i in range(AUTH_SECRET_SIZE):
            auth[i] = secret[i]
        return WebPushSubscription(credential.token.copy(), p256dh^, auth^)


struct WebPushProvider[C: Connector, K: VapidClock](Movable, Deinitable):
    """The Web Push provider: serves `webpush` credentials and sends each one
    wake signed with one VAPID key, on the reactor its caller passes (module
    header); `on_reactor` binds it to one as a `PushDeliveryProvider`.

    - `C`: the connector `HttpClient` dials: a TLS one for
      `WebPushEndpoints.https()` (http_client's `kernel_tls_scheme_connector`),
      a plaintext one for `loopback_plaintext()`.
    - `K`: the clock `exp` is read from; `SystemVapidClock` in production."""

    var _http: HttpClient[Self.C]
    var _key: VapidKey
    var _subject: String
    var _clock: Self.K
    var _endpoints: WebPushEndpoints

    def __init__(
        out self,
        var http: HttpClient[Self.C],
        var key: VapidKey,
        var subject: String,
        var clock: Self.K,
        endpoints: WebPushEndpoints = WebPushEndpoints.https(),
    ) raises:
        """A provider signing as `key` with the contact `subject`. Raises as
        `check_vapid_subject` does."""
        check_vapid_subject(subject)
        self._http = http^
        self._key = key^
        self._subject = subject^
        self._clock = clock^
        self._endpoints = endpoints

    def serves(self, transport: DeviceTransport) -> Bool:
        """Only `webpush`."""
        return transport == DeviceTransport.webpush()

    def on_reactor[
        RT: Runtime
    ](var self, mut reactor: Reactor[RT.Sink]) -> WebPushOnReactor[
        Self.C, Self.K, RT, origin_of(reactor)
    ]:
        """This provider, its sends run on `reactor`, the reactor of the
        caller's runtime `RT`, as a `PushDeliveryProvider`
        (`WebPushOnReactor`). The borrow of `reactor` lasts as long as the
        result."""
        return WebPushOnReactor[Self.C, Self.K, RT, origin_of(reactor)](
            self^, reactor
        )

    def send_one[
        RT: Runtime
    ](
        mut self,
        credential: DeviceCredential,
        id: String,
        kind: String,
        mut reactor: Reactor[RT.Sink],
    ) raises -> DeliveryOutcome:
        """Send the wake (`id`, `kind`) to the subscription `credential`
        holds, the request driven on `reactor`, the reactor of the caller's
        runtime `RT` (module header for the order and what raises)."""
        var wake = wake_data(id, kind).serialize()
        if wake.byte_length() > MAX_PLAINTEXT_SIZE:
            raise Error(
                "webpush: the wake is "
                + String(wake.byte_length())
                + " bytes, more than the 3993 a push message holds; nothing"
                " was sent"
            )
        var sub: WebPushSubscription
        try:
            sub = WebPushSubscription.from_credential(credential, self._endpoints)
        except:
            return DeliveryOutcome.dead()
        var now = self._clock.now_unix_seconds()
        if now <= 0:
            raise Error(
                "webpush: the clock could not be read, so no VAPID token can"
                " be signed; nothing was sent"
            )
        var url = sub.url()
        var authorization = self._key.authorization(
            vapid_audience(url),
            now + VAPID_TOKEN_LIFETIME_SECONDS,
            self._subject,
        )
        var body = webpush_encrypt(
            Span[UInt8](sub.p256dh), Span[UInt8](sub.auth), wake.as_bytes()
        )
        var headers = HeaderMap()
        headers.append(String("TTL"), String(WEBPUSH_TTL_SECONDS))
        headers.append(String("Urgency"), String(WEBPUSH_URGENCY))
        headers.append(String("Content-Encoding"), String(WEBPUSH_CONTENT_ENCODING))
        headers.append(String("Content-Type"), String(WEBPUSH_CONTENT_TYPE))
        headers.append(String("Authorization"), authorization^)
        var req = build_request_with_body[BytesBody](
            HttpMethod.post(),
            url^,
            headers^,
            BytesBody.from_bytes(body^),
        )
        try:
            var resp = self._http.send_buffered[RT, BytesBody](req^, reactor)
            return webpush_outcome(Int(resp.status))
        except e:
            if String(e).find(_URL_INVALID).or_else(-1) >= 0:
                raise Error(
                    "webpush: http_client refused the request URL"
                    " (HttpError[URL_INVALID]: the endpoints' scheme and the"
                    " connector disagree); nothing was sent"
                )
            return DeliveryOutcome.transient()


struct WebPushOnReactor[
    C: Connector,
    K: VapidClock,
    RT: Runtime,
    origin: Origin[mut=True],
](PushDeliveryProvider):
    """A `WebPushProvider` and a borrow of the reactor its sends run on, the
    reactor of the caller's runtime `RT`: push_provider's
    `PushDeliveryProvider` for the `webpush` transport, for a
    `ProviderRegistry`. Built by `WebPushProvider.on_reactor`."""

    var _provider: WebPushProvider[Self.C, Self.K]
    var _reactor: Pointer[Reactor[Self.RT.Sink], Self.origin]

    def __init__(
        out self,
        var provider: WebPushProvider[Self.C, Self.K],
        ref [Self.origin] reactor: Reactor[Self.RT.Sink],
    ):
        self._provider = provider^
        self._reactor = Pointer(to=reactor)

    def serves(self, transport: DeviceTransport) -> Bool:
        """Only `webpush` (`WebPushProvider.serves`)."""
        return self._provider.serves(transport)

    def send_one(
        mut self, credential: DeviceCredential, id: String, kind: String
    ) raises -> DeliveryOutcome:
        """`WebPushProvider.send_one` on the borrowed reactor."""
        return self._provider.send_one[Self.RT](
            credential, id, kind, self._reactor[]
        )
