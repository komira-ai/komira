# =============================================================================
# push_provider/registry.mojo -- the provider registry and its fan-out, with
#   counts that balance.
# =============================================================================
#
# `ProviderRegistry[*Providers]` owns one value of each provider type, in the
# order given. `send_via` hands a credential to the first provider whose
# `serves` accepts its transport; a credential no provider serves is DEAD,
# never dropped and never an error, so the device row is removed and its
# client registers again over a transport that is served. The walk over the
# providers is a `comptime for` over the pack: each provider is called as
# its own type, and no code here names a transport.
#
# `notify` sends one wake to every credential, in order, and answers a
# `NotifyResponse`: one outcome per credential, in the credentials' order.
# Its counts balance, accepted + dead + transient = sent, because each
# credential has exactly one outcome; and sent = 0 is its own answer, "no
# credential was given", which no answer to a non-empty list can be. A
# credential that was tried and transiently refused is never confused with
# one that was never tried.
#
# Dead credentials are named by their position in the list given, not by
# token: one token may be registered by two people, and a dead token is
# removed by token and owner, which only the caller knows.
#
# A provider that raises (no access token) stops the fan-out: `notify`
# raises that error unchanged, and the credentials after it are not tried.
#
# Both take the caller's reactor, of the runtime `RT` the program picked, and
# hand it to the provider that sends (`PushDeliveryProvider.send_one`).
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from .delivery_provider import (
    DeliveryOutcome,
    DeviceCredential,
    PushDeliveryProvider,
)


struct NotifyResponse(Copyable, Movable, Deinitable):
    """The answer of one fan-out: each credential's outcome, in the order
    the credentials were given, and the counts of each outcome.
    `accepted() + dead() + transient() == sent()` always holds, and
    `sent() == 0` means no credential was given."""

    var _outcomes: List[DeliveryOutcome]
    var _accepted: Int
    var _dead: Int
    var _transient: Int

    def __init__(out self, var outcomes: List[DeliveryOutcome]):
        """The answer whose outcomes are `outcomes`, one per credential in
        order; the counts are read from them."""
        self._accepted = 0
        self._dead = 0
        self._transient = 0
        for i in range(len(outcomes)):
            var outcome = outcomes[i]
            if outcome.is_accepted():
                self._accepted += 1
            elif outcome.is_dead():
                self._dead += 1
            else:
                self._transient += 1
        self._outcomes = outcomes^

    def sent(self) -> Int:
        """How many credentials were tried: one per credential given."""
        return len(self._outcomes)

    def accepted(self) -> Int:
        """How many sends were ACCEPTED."""
        return self._accepted

    def dead(self) -> Int:
        """How many credentials were DEAD, unserved ones included."""
        return self._dead

    def transient(self) -> Int:
        """How many sends were TRANSIENT."""
        return self._transient

    def dead_positions(self) -> List[Int]:
        """The positions, in the list given, of the DEAD credentials, in
        ascending order."""
        var out = List[Int]()
        for i in range(len(self._outcomes)):
            if self._outcomes[i].is_dead():
                out.append(i)
        return out^


struct ProviderRegistry[*Providers: PushDeliveryProvider](
    Movable, Deinitable
):
    """The configured providers, one of each type in `Providers`, in the
    order given. The first provider that serves a credential's transport
    delivers it."""

    var _providers: Tuple[*Self.Providers]

    def __init__(out self, var *providers: *Self.Providers):
        """A registry of `providers`, consulted in this order."""
        self._providers = Tuple(*providers^)

    def send_via[
        RT: Runtime
    ](
        mut self,
        credential: DeviceCredential,
        id: String,
        kind: String,
        mut reactor: Reactor[RT.Sink],
    ) raises -> DeliveryOutcome:
        """Send the wake (`id`, `kind`) to `credential` through the first
        provider that serves its transport, on the caller's `reactor`, and
        answer that provider's outcome. DEAD, with no provider called, when
        none serves it. Raises what the provider raises."""
        comptime for p in range(Self.Providers.__len__()):
            if self._providers[p].serves(credential.transport):
                return self._providers[p].send_one[RT](
                    credential, id, kind, reactor
                )
        return DeliveryOutcome.dead()

    def notify[
        RT: Runtime
    ](
        mut self,
        credentials: List[DeviceCredential],
        id: String,
        kind: String,
        mut reactor: Reactor[RT.Sink],
    ) raises -> NotifyResponse:
        """Send the wake (`id`, `kind`) to each of `credentials` in order
        (`send_via`, on the caller's `reactor`), and answer every outcome.
        An empty list calls no provider and answers `sent() == 0`. When a
        provider raises, this raises the same error and tries no later
        credential."""
        var outcomes = List[DeliveryOutcome](capacity=len(credentials))
        for i in range(len(credentials)):
            outcomes.append(
                self.send_via[RT](credentials[i], id, kind, reactor)
            )
        return NotifyResponse(outcomes^)
