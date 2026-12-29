# =============================================================================
# push_fcm/fcm_provider.mojo -- `FcmProvider`: the FCM transport of the
#   push delivery seam, over gcp_fcm's `FcmClient`.
# =============================================================================
#
# The provider serves the `fcm` transport and nothing else, and sends each
# credential's wake through gcp_fcm's `FcmClient.send_one` with an
# `FcmWake` of `id` and `kind` only: no `source`, so the message's data map
# is exactly `{id, kind}`, the whole of `wake_data`.
#
# THE ANSWER. gcp_fcm reads FCM's answer as one of four kinds; the seam has
# three outcomes:
#
#   gcp_fcm                                   DeliveryOutcome
#   ACCEPTED   2xx                            ACCEPTED
#   DEAD       HTTP 404, or FcmError          DEAD       the device row is
#              UNREGISTERED at any status                removed
#   TRANSIENT  429, 5xx, or no answer         TRANSIENT  the row is kept
#   REFUSED    any other status (400, 401,    TRANSIENT  the row is kept
#              403, ...)
#
# REFUSED is TRANSIENT because only DEAD removes a device row: a 401 is the
# sender's credentials, not the device's, and a 400 or 403 says the request
# was wrong, not that the token is gone. Nothing is retried either way.
#
# WHAT RAISES, AND WHAT IS AN OUTCOME. One credential's failure is an
# outcome, so a fan-out goes on to the next credential:
#   * a refused, throttled or failed send, and a connection that failed or
#     timed out, are outcomes (gcp_fcm's `send_one` returns them);
#   * a credential with an empty token is TRANSIENT, and nothing is sent
#     and no access token asked for (gcp_fcm refuses an empty device token
#     by raising, which would stop every later credential). The credential
#     is read first, so this holds even for an empty `id` or `kind`.
# What is the same for every credential raises, and stops the fan-out with
# gcp_fcm's error:
#   * no access token (`no access token (HTTP <status>); nothing was sent`)
#     and an empty one;
#   * an empty `id` or `kind` (`the wake id is empty`, `the wake kind is
#     empty`);
#   * a URL http_client refuses (`HttpError[URL_INVALID]`: the endpoint's
#     scheme and the connector disagree).
#
# THE REACTOR. gcp_fcm's `send_one` takes its reactor from its caller, and
# so does the provider: its caller gives it a per-core `Reactor[RT.Sink]`
# when it is built, and every send drives that reactor on the calling
# thread. The provider builds no reactor and starts no runtime. It holds the
# reactor rather than taking one per call because push_provider's
# `PushDeliveryProvider.send_one` has no reactor argument.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from gcp_core import GcpTokenSource
from gcp_fcm import FcmClient, FcmOutcome, FcmWake
from http_core.transport.io_stream import Connector
from push_provider import (
    DeliveryOutcome,
    DeviceCredential,
    DeviceTransport,
    PushDeliveryProvider,
)


def _delivery_outcome(outcome: FcmOutcome) -> DeliveryOutcome:
    """gcp_fcm's kind as the seam's outcome (module header): ACCEPTED and
    DEAD as they are, TRANSIENT and REFUSED as TRANSIENT."""
    if outcome.is_accepted():
        return DeliveryOutcome.accepted()
    if outcome.is_dead():
        return DeliveryOutcome.dead()
    return DeliveryOutcome.transient()


struct FcmProvider[C: Connector, T: GcpTokenSource, RT: Runtime](
    Movable, PushDeliveryProvider
):
    """The `fcm` transport's provider: each credential's token is an FCM
    registration token, sent a wake of `id` and `kind` through the
    `FcmClient` it owns, on the reactor its caller gave it (module header
    for the outcomes, what raises, and the reactor).

    - `C`: the client's connector (a TLS one for FCM itself).
    - `T`: the client's bearer source
      (`fcm_application_default_token_source` in production).
    - `RT`: the caller's runtime type; its `Sink` is the reactor's."""

    var _client: FcmClient[Self.C, Self.T]
    var _reactor: Reactor[Self.RT.Sink]

    def __init__(
        out self,
        var client: FcmClient[Self.C, Self.T],
        var reactor: Reactor[Self.RT.Sink],
    ):
        """A provider sending through `client` on `reactor`, both of which
        it owns."""
        self._client = client^
        self._reactor = reactor^

    def serves(self, transport: DeviceTransport) -> Bool:
        """True for `fcm` only, compared byte for byte (`FCM` is not
        served)."""
        return transport == DeviceTransport.fcm()

    def send_one(
        mut self, credential: DeviceCredential, id: String, kind: String
    ) raises -> DeliveryOutcome:
        """Wake the device whose registration token is `credential.token`
        with `{id, kind}`. The credential's transport is not read again: the
        registry routes by `serves`."""
        if credential.token.byte_length() == 0:
            return DeliveryOutcome.transient()
        var outcome = self._client.send_one[Self.RT](
            self._reactor, credential.token, FcmWake(id.copy(), kind.copy())
        )
        return _delivery_outcome(outcome)
