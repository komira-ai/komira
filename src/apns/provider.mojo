# =============================================================================
# apns/provider.mojo -- `ApnsProvider`: push_provider's provider for the
#   `apns` transport, over APNs's HTTP/2 API with token-based
#   authentication, and `ApnsOnReactor`, which binds it to the reactor its
#   sends run on as a `PushDeliveryProvider`.
# =============================================================================
#
#   POST https://api.push.apple.com/3/device/<device token>
#   authorization: bearer <provider token>
#   apns-push-type: alert
#   apns-priority: 10
#   apns-topic: <bundle id>
#   apns-expiration: <now + 3600>
#   content-type: application/json
#   <message.mojo's payload>
#
# sent through http_client's `HttpClient` over the connector the caller
# gives, and read by outcome.mojo. APNs speaks HTTP/2 only: in production the
# connector is a TLS one that offers `h2` by ALPN
# (`build_public_ca_tls_connector(host, alpn_h2=True)`), and the client sends
# over HTTP/2 when the server picks it.
#
# THE REACTOR. The provider starts no runtime (docs/design/
# work_stealing_runtime.md, "A library never picks or starts a runtime"):
# `send_one[RT]` drives the send on the reactor its caller passes, the one
# `HttpClient.send_buffered[RT]` takes, of the runtime `RT` the program
# built. A synchronous caller passes the reactor of its `BlockingRuntime`.
# `ApnsOnReactor` holds a provider and a borrow of one such reactor, and is
# the `PushDeliveryProvider` a `ProviderRegistry` routes through, whose
# `send_one` takes no reactor.
#
# THE PROVIDER TOKEN. The signing key is read when the provider is built
# (signing_key.mojo), so a key that cannot sign raises there, before any
# send: the service that builds the provider at boot does not start. The
# provider signs a token at its first send and reuses it while it is less
# than `APNS_TOKEN_REUSE_S` (50 minutes) old: APNs refuses a token older than
# an hour (403 `ExpiredProviderToken`) and one replaced more often than every
# 20 minutes (429 `TooManyProviderTokenUpdates`). A clock that reads earlier
# than the token's `iat` signs a new one.
#
# WHAT IS AN OUTCOME AND WHAT RAISES. A credential whose token cannot be an
# APNs device token (empty, or not hex) is DEAD and nothing is sent: it can
# never be delivered, and APNs would answer `BadDeviceToken`. A send that got
# no answer (no connection, a timeout, a reset) is TRANSIENT. What raises is
# the provider's configuration, the same for every credential, so the
# fan-out stops with it: a send http_client refuses as
# `HttpError[URL_INVALID]` (an https endpoint over a plaintext connector, an
# http one over a TLS connector) and a plaintext endpoint for a host other
# than 127.0.0.1. Beyond those, only a failure of crypto's signing or of
# `json` building the payload could raise; neither depends on the
# credential.
#
# THE ENDPOINT. `ApnsEndpoint.production()` is api.push.apple.com:443,
# `.development()` api.sandbox.push.apple.com:443 (the environment of an app
# signed for development). `.loopback_plaintext(port)` is plain http to
# 127.0.0.1, for a fake APNs in a test: the provider token crosses in clear,
# so the host is fixed and cannot be set.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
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
)

from .clock import ApnsClock
from .message import (
    APNS_DEVELOPMENT_HOST,
    APNS_EXPIRATION_S,
    APNS_PORT,
    APNS_PRIORITY,
    APNS_PRODUCTION_HOST,
    APNS_PUSH_TYPE,
    apns_device_path,
    apns_wake_json,
    check_apns_topic,
    is_apns_device_token,
)
from .outcome import apns_outcome
from .signing_key import ApnsSigningKey


comptime APNS_TOKEN_REUSE_S: Int64 = 3000
comptime _LOOPBACK_HOST: String = "127.0.0.1"
comptime _URL_INVALID_KIND: String = "HttpError[URL_INVALID]"


struct ApnsEndpoint(Copyable, Movable, Deinitable):
    """Where a wake is sent (module header)."""

    var host: String
    var port: UInt16
    var tls: Bool

    def __init__(out self, var host: String, port: UInt16, tls: Bool):
        self.host = host^
        self.port = port
        self.tls = tls

    @staticmethod
    def production() -> ApnsEndpoint:
        """https://api.push.apple.com:443."""
        return ApnsEndpoint(String(APNS_PRODUCTION_HOST), APNS_PORT, True)

    @staticmethod
    def development() -> ApnsEndpoint:
        """https://api.sandbox.push.apple.com:443."""
        return ApnsEndpoint(String(APNS_DEVELOPMENT_HOST), APNS_PORT, True)

    @staticmethod
    def loopback_plaintext(port: UInt16) raises -> ApnsEndpoint:
        """Plain http to 127.0.0.1:`port` (a fake APNs in a test)."""
        if port == 0:
            raise Error("apns: the APNs port is 0")
        return ApnsEndpoint(String(_LOOPBACK_HOST), port, False)

    def url(self, var path: String) raises -> Url:
        """The request URL. A plaintext endpoint built by hand for any host
        but 127.0.0.1 is refused here, before anything is signed or sent."""
        if self.tls:
            return Url.https(self.host.copy(), self.port, path^)
        if self.host != String(_LOOPBACK_HOST):
            raise Error(
                "apns: plain http is only for 127.0.0.1; the provider token"
                " would cross the network in clear"
            )
        return Url.http(self.host.copy(), self.port, path^)


def _send_failure(text: String) raises -> DeliveryOutcome:
    """What a send that got no answer means, from http_client's error text:
    `HttpError[URL_INVALID]` raises (the endpoint's scheme and the connector
    disagree, so every send fails the same way); any other failure is
    TRANSIENT."""
    if text.find(_URL_INVALID_KIND).or_else(-1) >= 0:
        raise Error(
            "apns: http_client refused the request URL"
            " (HttpError[URL_INVALID]: the endpoint's scheme and the"
            " connector disagree); nothing was sent"
        )
    return DeliveryOutcome.transient()


struct ApnsProvider[C: Connector, K: ApnsClock](Movable, Deinitable):
    """The provider of the `apns` transport for one app (one topic) under
    one signing key. Each send runs on the reactor its caller passes
    (module header); `on_reactor` binds the provider to one as a
    `PushDeliveryProvider`.

    - `C`: the connector `HttpClient` dials (module header).
    - `K`: the wall clock (`SystemApnsClock` in production)."""

    var _http: HttpClient[Self.C]
    var _key: ApnsSigningKey
    var _topic: String
    var _endpoint: ApnsEndpoint
    var _clock: Self.K
    var _token: String
    var _token_issued_at: Int64
    var _has_token: Bool

    def __init__(
        out self,
        var http: HttpClient[Self.C],
        var key: ApnsSigningKey,
        var topic: String,
        var endpoint: ApnsEndpoint,
        var clock: Self.K,
    ) raises:
        """A provider sending to `endpoint` for the app whose bundle id is
        `topic`. Raises for a topic `check_apns_topic` refuses."""
        check_apns_topic(topic)
        self._http = http^
        self._key = key^
        self._topic = topic^
        self._endpoint = endpoint^
        self._clock = clock^
        self._token = String()
        self._token_issued_at = 0
        self._has_token = False

    def serves(self, transport: DeviceTransport) -> Bool:
        """Only the `apns` transport."""
        return transport == DeviceTransport.apns()

    def _provider_token(mut self, now: Int64) raises -> String:
        """The token to send at `now`: the one in hand while it is from 0 to
        `APNS_TOKEN_REUSE_S` seconds old, else a new one issued at `now`."""
        if (
            self._has_token
            and now >= self._token_issued_at
            and now - self._token_issued_at < APNS_TOKEN_REUSE_S
        ):
            return self._token.copy()
        self._token = self._key.provider_token(now)
        self._token_issued_at = now
        self._has_token = True
        return self._token.copy()

    def on_reactor[
        RT: Runtime
    ](var self, mut reactor: Reactor[RT.Sink]) -> ApnsOnReactor[
        Self.C, Self.K, RT, origin_of(reactor)
    ]:
        """This provider, its sends run on `reactor`, the reactor of the
        caller's runtime `RT`, as a `PushDeliveryProvider` (`ApnsOnReactor`).
        The borrow of `reactor` lasts as long as the result."""
        return ApnsOnReactor[Self.C, Self.K, RT, origin_of(reactor)](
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
        """Wake the device of `credential` with notification `id` of kind
        `kind`, the request driven on `reactor`, the reactor of the caller's
        runtime `RT` (module header for what is an outcome and what
        raises)."""
        if not is_apns_device_token(credential.token):
            return DeliveryOutcome.dead()
        var url = self._endpoint.url(apns_device_path(credential.token))
        var body = apns_wake_json(id, kind)
        var now = self._clock.now_unix_seconds()
        var bearer = self._provider_token(now)
        var headers = HeaderMap()
        headers.append(String("authorization"), String("bearer ") + bearer)
        headers.append(String("apns-push-type"), String(APNS_PUSH_TYPE))
        headers.append(String("apns-priority"), String(APNS_PRIORITY))
        headers.append(String("apns-topic"), self._topic.copy())
        headers.append(
            String("apns-expiration"), String(now + APNS_EXPIRATION_S)
        )
        headers.append(String("content-type"), String("application/json"))
        var req = build_request_with_body[BytesBody](
            HttpMethod.post(),
            url^,
            headers^,
            BytesBody.from_str(body),
        )
        try:
            var resp = self._http.send_buffered[RT, BytesBody](req^, reactor)
            return apns_outcome(Int(resp.status), resp.body.take_bytes())
        except e:
            return _send_failure(String(e))


struct ApnsOnReactor[
    C: Connector,
    K: ApnsClock,
    RT: Runtime,
    origin: Origin[mut=True],
](PushDeliveryProvider):
    """An `ApnsProvider` and a borrow of the reactor its sends run on, the
    reactor of the caller's runtime `RT`: push_provider's
    `PushDeliveryProvider` for the `apns` transport, for a
    `ProviderRegistry`. Built by `ApnsProvider.on_reactor`."""

    var _provider: ApnsProvider[Self.C, Self.K]
    var _reactor: Pointer[Reactor[Self.RT.Sink], Self.origin]

    def __init__(
        out self,
        var provider: ApnsProvider[Self.C, Self.K],
        ref [Self.origin] reactor: Reactor[Self.RT.Sink],
    ):
        self._provider = provider^
        self._reactor = Pointer(to=reactor)

    def serves(self, transport: DeviceTransport) -> Bool:
        """Only the `apns` transport (`ApnsProvider.serves`)."""
        return self._provider.serves(transport)

    def send_one(
        mut self, credential: DeviceCredential, id: String, kind: String
    ) raises -> DeliveryOutcome:
        """`ApnsProvider.send_one` on the borrowed reactor."""
        return self._provider.send_one[Self.RT](
            credential, id, kind, self._reactor[]
        )
