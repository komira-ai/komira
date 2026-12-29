# =============================================================================
# wns/provider.mojo -- `WnsProvider`: push_provider's seam for the `wns`
#   transport, authenticated by the app's client secret.
# =============================================================================
#
# THE TOKEN. WNS takes a bearer token that its token endpoint issues for
# the app's client id and client secret, with the `client_credentials`
# grant and the secret in the form (oauth's `ClientSecretSource`):
#
#   * an app registered in the Microsoft Store: the token endpoint
#     `WNS_LIVE_TOKEN_ENDPOINT` (`https://login.live.com/accesstoken.srf`),
#     the client id the app's Package SID (`ms-app://s-1-15-2-...`) and the
#     scope `WNS_LIVE_SCOPE` (`notify.windows.com`);
#   * an app registered in Microsoft Entra ID: its directory's v2.0 token
#     endpoint (`https://login.microsoftonline.com/<directory>/oauth2/v2.0/
#     token`), the application's client id and the scope `WNS_ENTRA_SCOPE`
#     (`https://wns.windows.com/.default`).
#
# The caller builds the source with the one that fits; this file names no
# endpoint it does not take from the source. The source serves its token
# until 60 seconds before it expires, at the time the provider's `WnsClock`
# reads.
#
# ONE SEND, IN ORDER.
#   1. A channel URI that `wns_channel_refusal` refuses is DEAD at once: no
#      token is asked for and nothing is dialled, so the token never goes
#      to a host WNS does not run (channel.mojo).
#   2. The token. When the source cannot get one, `send_one` raises
#      `wns: no access token: <oauth's error>`: no send could succeed, so
#      the whole fan-out stops, loudly. oauth's error holds no secret, token
#      or body byte. (`wake_data` failing to build the body, which `json`
#      never does for two string members, would raise too.)
#   3. The POST (request.mojo). A transport that raises (no answer: refused,
#      unreachable, past the HTTP client's deadline) is TRANSIENT; any other
#      failure of one credential is an outcome too, never a raise.
#   4. The status, through `wns_outcome`: 2xx ACCEPTED, 410 DEAD, anything
#      else TRANSIENT. A 401 also drops the source's token (`invalidate`),
#      so the next send fetches a new one: WNS answers 401 to an expired or
#      revoked token, and a token held for its full day would otherwise
#      make every send transient until then.
#
# The provider serves `wns` alone (byte for byte: `WNS` is not served).
#
# ENCAPSULATION: values in and out; the source, the transport and the clock
# are moved in. `tokens()` and `transport()` are `ref`s to what it owns, for
# a caller that inspects them. No pointer crosses this file's API.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from oauth import ClientSecretSource, TokenEndpointTransport
from push_provider import (
    DeliveryOutcome,
    DeviceCredential,
    DeviceTransport,
    PushDeliveryProvider,
)

from .channel import wns_channel_refusal, wns_outcome
from .request import WnsClock, WnsTransport, wns_raw_request


comptime WNS_LIVE_TOKEN_ENDPOINT: String = "https://login.live.com/accesstoken.srf"
comptime WNS_LIVE_SCOPE: String = "notify.windows.com"
comptime WNS_ENTRA_SCOPE: String = "https://wns.windows.com/.default"
comptime WNS_STATUS_UNAUTHORIZED: Int = 401


struct WnsProvider[
    S: TokenEndpointTransport, W: WnsTransport, K: WnsClock
](Movable, PushDeliveryProvider):
    """Delivers `wns` credentials (see the file header).

    - `S`: the transport of the app's token source.
    - `W`: the transport the wakes are POSTed over.
    - `K`: the clock the token's refresh reads."""

    var _tokens: ClientSecretSource[Self.S]
    var _wns: Self.W
    var _clock: Self.K

    def __init__(
        out self,
        var tokens: ClientSecretSource[Self.S],
        var transport: Self.W,
        var clock: Self.K,
    ):
        """A provider that gets its token from `tokens` and sends over
        `transport`, at the times `clock` reads."""
        self._tokens = tokens^
        self._wns = transport^
        self._clock = clock^

    def tokens(ref self) -> ref [self._tokens] ClientSecretSource[Self.S]:
        """The token source this provider owns."""
        return self._tokens

    def transport(ref self) -> ref [self._wns] Self.W:
        """The transport this provider owns."""
        return self._wns

    def serves(self, transport: DeviceTransport) -> Bool:
        """Whether `transport` is `wns`."""
        return transport == DeviceTransport.wns()

    def send_one[
        RT: Runtime
    ](
        mut self,
        credential: DeviceCredential,
        id: String,
        kind: String,
        mut reactor: Reactor[RT.Sink],
    ) raises -> DeliveryOutcome:
        """Wake the device of the channel URI `credential.token` with
        notification `id` of kind `kind`. `reactor` is the caller's; the
        wake's transport still sends on its own runtime, so it is not used
        yet (see the file header for the order and for what raises)."""
        if wns_channel_refusal(credential.token) != "":
            return DeliveryOutcome.dead()
        var token: String
        try:
            token = self._tokens.access_token(self._clock.now_unix_seconds())
        except e:
            raise Error(String("wns: no access token: ") + String(e))
        var request = wns_raw_request(credential.token, token, id, kind)
        var status: Int
        try:
            status = self._wns.post_wake(request)
        except:
            return DeliveryOutcome.transient()
        if status == WNS_STATUS_UNAUTHORIZED:
            self._tokens.invalidate()
        return wns_outcome(status)
