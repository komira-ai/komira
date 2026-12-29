"""`push_fcm`: the FCM provider of the push delivery seam.

  fcm_provider.mojo  `FcmProvider[C: Connector, T: GcpTokenSource,
                     RT: Runtime]`, a
                     `push_provider.PushDeliveryProvider` that serves the
                     `fcm` transport and sends each credential a wake of
                     `id` and `kind` only through gcp_fcm's `FcmClient`, on
                     the reactor its caller gives it.
                     ACCEPTED and DEAD are gcp_fcm's; TRANSIENT and
                     REFUSED are both TRANSIENT. A token that cannot be had
                     raises.
"""

from .fcm_provider import FcmProvider
