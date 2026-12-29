# =============================================================================
# push_provider/delivery_provider.mojo -- the push delivery seam: the
#   transport tag, the device credential, the outcome of one send, the
#   provider trait and the wake's data.
# =============================================================================
#
# A push is a wake, never a message: it tells one device that the
# notification `id`, of kind `kind`, exists, and the device fetches the
# notification itself with its person's token. So the seam a provider
# implements, `send_one(credential, id, kind, reactor)`, has no parameter
# that could carry a title, a body or anything else a notification says, and
# `wake_data(id, kind)` is the whole data a wake carries: exactly the two
# members `id` and `kind`.
#
# Each transport (FCM, APNs, Web Push, WNS) signals a dead credential its own
# way, so each provider maps its transport's answer to the common
# `DeliveryOutcome`: ACCEPTED, DEAD (the credential will never work again, so
# its owner's device row is removed) or TRANSIENT (anything else: it is kept).
# A per-credential failure is an outcome and never raises; a failure that
# stops every send (the provider cannot get its own access token) raises.
#
# A provider does not pick the runtime its sends run on
# (docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime"): `send_one` takes the caller's reactor, of the runtime `RT` the
# program picked, and a synchronous caller passes the reactor of the
# `BlockingRuntime` its program built.
#
# `DeviceTransport` is a text tag, not a closed enum: a device row stores it
# as text, so a transport no provider serves yet is still a value the
# registry can be handed, and it reports that credential DEAD
# (registry.mojo).
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from json import JsonValue


comptime _OUTCOME_ACCEPTED: Int = 0
comptime _OUTCOME_DEAD: Int = 1
comptime _OUTCOME_TRANSIENT: Int = 2


struct DeviceTransport(Copyable, Movable, Equatable, Writable):
    """The transport a device credential is delivered over, by name:
    `fcm`, `apns`, `webpush` or `wns` are the known ones. Any other name is
    a value too (a stored row may carry a transport added later); no
    provider serves it, so the registry reports its credential DEAD."""

    var _name: String

    def __init__(out self, name: String):
        """The transport called `name`, as stored (compared byte for byte:
        `FCM` is not `fcm`)."""
        self._name = name.copy()

    @staticmethod
    def fcm() -> DeviceTransport:
        """Firebase Cloud Messaging: the credential is a registration token."""
        return DeviceTransport(String("fcm"))

    @staticmethod
    def apns() -> DeviceTransport:
        """Apple Push Notification service: the credential is a device token."""
        return DeviceTransport(String("apns"))

    @staticmethod
    def webpush() -> DeviceTransport:
        """Web Push: the credential is the subscription's endpoint URL."""
        return DeviceTransport(String("webpush"))

    @staticmethod
    def wns() -> DeviceTransport:
        """Windows Push Notification Services: the credential is a channel
        URI."""
        return DeviceTransport(String("wns"))

    def name(self) -> String:
        """The transport's name, as stored."""
        return self._name.copy()

    def is_known(self) -> Bool:
        """Whether this is one of `fcm`, `apns`, `webpush` and `wns`."""
        return (
            self._name == "fcm"
            or self._name == "apns"
            or self._name == "webpush"
            or self._name == "wns"
        )

    def __eq__(self, other: Self) -> Bool:
        return self._name == other._name

    def __ne__(self, other: Self) -> Bool:
        return self._name != other._name

    def write_to[W: Writer, //](self, mut writer: W):
        writer.write(self._name)


@fieldwise_init
struct DeviceCredential(Copyable, Movable, Deinitable):
    """One device's credential, tagged with its transport.

    - `transport`: which provider delivers it (`PushDeliveryProvider.serves`).
    - `token`: the transport's own opaque credential: an FCM registration
      token, an APNs device token, a Web Push endpoint URL or a WNS channel
      URI. It is a credential, so this type is not `Writable`: it cannot be
      printed or logged by accident.
    - `webpush_p256dh`, `webpush_auth`: a Web Push subscription's keys;
      empty for every other transport."""

    var transport: DeviceTransport
    var token: String
    var webpush_p256dh: String
    var webpush_auth: String

    @staticmethod
    def fcm(var token: String) -> DeviceCredential:
        """An FCM registration token, with no Web Push keys."""
        return DeviceCredential(
            DeviceTransport.fcm(), token^, String(""), String("")
        )


struct DeliveryOutcome(ImplicitlyCopyable, Movable, Equatable, Writable):
    """What one send did: exactly one of ACCEPTED (the transport took the
    wake), DEAD (the credential is permanently invalid: its device row is
    removed by credential and owner) and TRANSIENT (anything else: the
    credential is kept, and nothing is retried)."""

    var _code: Int

    def __init__(out self, *, _code: Int):
        self._code = _code

    @staticmethod
    def accepted() -> DeliveryOutcome:
        """The transport accepted the wake."""
        return DeliveryOutcome(_code=_OUTCOME_ACCEPTED)

    @staticmethod
    def dead() -> DeliveryOutcome:
        """The credential is permanently invalid."""
        return DeliveryOutcome(_code=_OUTCOME_DEAD)

    @staticmethod
    def transient() -> DeliveryOutcome:
        """The wake was not delivered and the credential is not shown dead."""
        return DeliveryOutcome(_code=_OUTCOME_TRANSIENT)

    def is_accepted(self) -> Bool:
        return self._code == _OUTCOME_ACCEPTED

    def is_dead(self) -> Bool:
        return self._code == _OUTCOME_DEAD

    def is_transient(self) -> Bool:
        return self._code == _OUTCOME_TRANSIENT

    def name(self) -> String:
        """`accepted`, `dead` or `transient`."""
        if self._code == _OUTCOME_ACCEPTED:
            return String("accepted")
        if self._code == _OUTCOME_DEAD:
            return String("dead")
        return String("transient")

    def __eq__(self, other: Self) -> Bool:
        return self._code == other._code

    def __ne__(self, other: Self) -> Bool:
        return self._code != other._code

    def write_to[W: Writer, //](self, mut writer: W):
        writer.write(self.name())


trait PushDeliveryProvider(Movable, Deinitable):
    """One transport's sender: the seam the registry routes each credential
    through. A new transport is a new conformer, never a branch where the
    credentials are fanned out."""

    def serves(self, transport: DeviceTransport) -> Bool:
        """Whether this provider delivers credentials of `transport`. The
        registry hands a credential to the first provider that serves its
        transport."""
        ...

    def send_one[
        RT: Runtime
    ](
        mut self,
        credential: DeviceCredential,
        id: String,
        kind: String,
        mut reactor: Reactor[RT.Sink],
    ) raises -> DeliveryOutcome:
        """Wake the device of `credential`: notification `id`, of kind
        `kind`, and nothing else (`wake_data`). The transport's answer is
        mapped to a `DeliveryOutcome`; a failure of this one credential
        (refused, unreachable, past its deadline) is an outcome and does not
        raise. Raises only when no send could succeed, such as when the
        provider cannot get its own access token, and then the whole fan-out
        stops with that error.

        `reactor` is the caller's, of the runtime `RT` its program picked: a
        provider sends on it and starts no runtime of its own. The providers
        that are rows of `tools/build/lint/runtime_choice_known.tsv` still
        start one, until they move."""
        ...


def wake_data(id: String, kind: String) raises -> JsonValue:
    """The whole data of a wake: the JSON object `{"id": id, "kind": kind}`,
    exactly those two members in that order, each value a JSON string. A
    provider whose transport carries a payload (Web Push, APNs, WNS) sends
    this; there is no field for content. The values are passed as given,
    empty ones included: the device still wakes and reads its inbox. Raises
    only if `json` refuses to add a member to a new object."""
    var data = JsonValue.empty_object()
    data.set_member(String("id"), JsonValue.from_string(id.copy()))
    data.set_member(String("kind"), JsonValue.from_string(kind.copy()))
    return data^
