# =============================================================================
# auth_store/constraints.mojo -- the narrowing an API key carries, and the
#   answers of a decision on it.
# =============================================================================
#
# A key names a principal (a directory user, a person or a machine) and never
# carries authority of its own. At every call its effective authority is
#
#     what the principal's membership allows now  AND  what the key permits
#
# so a key can only narrow, never widen: a key is never more than its
# principal. Removing the principal's membership ends what every key of it
# can do on the next call, with no key written.
#
# The constraints a key carries (`KeyConstraints`):
#
#   org              always set. A call in another organization is refused.
#   scope            optional narrowing value (the caller stores, say, a
#                    sub-division's id there). Empty narrows nothing; a key
#                    with a scope is refused for a call that names another
#                    scope or none.
#   capability_mask  KEY_MASK_UNCONSTRAINED (-1) narrows nothing. Any other
#                    valid mask is non-negative with bits only below
#                    CAPABILITY_COUNT, and bit N set permits capability N. So
#                    0 permits nothing: an empty mask is never "all". A key
#                    cannot name a capability that does not exist yet, since
#                    a bit at or above CAPABILITY_COUNT is refused at mint, so
#                    a capability added later never widens an older key.
#
# `key_decision` (authority.mojo) reads the membership first and these
# constraints only once the membership has allowed.
# =============================================================================

from db import Uuid

# The one spelling of "this key narrows no capability". 0 is not it: an
# empty mask permits nothing.
comptime KEY_MASK_UNCONSTRAINED: Int64 = -1

# The number of capabilities a mask can name: bits 0 to CAPABILITY_COUNT - 1.
comptime CAPABILITY_COUNT: Int = 10


def mask_is_valid(mask: Int64) -> Bool:
    """True for KEY_MASK_UNCONSTRAINED and for a non-negative mask with no bit
    at or above CAPABILITY_COUNT. Every other negative value would be a second
    spelling of "unconstrained", and a higher bit would name a capability that
    does not exist yet."""
    if mask == KEY_MASK_UNCONSTRAINED:
        return True
    if mask < Int64(0):
        return False
    return (mask >> Int64(CAPABILITY_COUNT)) == Int64(0)


def mask_allows(mask: Int64, capability: Int) -> Bool:
    """True when `mask` leaves `capability` reachable. This never permits by
    itself: the membership must allow too. KEY_MASK_UNCONSTRAINED leaves every
    capability reachable; any other mask only the capabilities whose bit it
    sets, and none outside 0 to CAPABILITY_COUNT - 1. A mask that is not
    `mask_is_valid` (a row no mint wrote) leaves nothing reachable."""
    if mask == KEY_MASK_UNCONSTRAINED:
        return True
    if not mask_is_valid(mask):
        return False
    if capability < 0 or capability >= CAPABILITY_COUNT:
        return False
    return ((mask >> Int64(capability)) & Int64(1)) == Int64(1)


@fieldwise_init
struct KeyConstraints(Copyable, Movable):
    """The narrowing an API key carries (see the module header): the
    organization it is for, an optional scope, and a capability mask."""

    var org: Uuid
    var scope: Optional[Uuid]
    var capability_mask: Int64

    def permits(self, org: Uuid, scope: Optional[Uuid], capability: Int) -> Bool:
        """True when a call in `org`, naming `scope`, for `capability`, is
        inside these constraints. Every arm can only refuse: the mask, the
        organization, and, when the key has a scope, the call's scope."""
        if not mask_allows(self.capability_mask, capability):
            return False
        if org != self.org:
            return False
        if self.scope:
            if not scope:
                return False
            return scope.value() == self.scope.value()
        return True


struct KeyDecision(ImplicitlyCopyable, Movable):
    """What `key_decision` answered: ALLOWED, or refused because the key's
    principal is NOT_A_MEMBER of the organization, its role is below what the
    capability needs (INSUFFICIENT_ROLE), or the key's constraints exclude
    the call (KEY_CONSTRAINT)."""

    var _code: Int

    def __init__(out self, *, _code: Int):
        self._code = _code

    @staticmethod
    def allowed() -> KeyDecision:
        return KeyDecision(_code=0)

    @staticmethod
    def not_a_member() -> KeyDecision:
        return KeyDecision(_code=1)

    @staticmethod
    def insufficient_role() -> KeyDecision:
        return KeyDecision(_code=2)

    @staticmethod
    def key_constraint() -> KeyDecision:
        return KeyDecision(_code=3)

    def is_allowed(self) -> Bool:
        return self._code == 0

    def name(self) -> String:
        if self._code == 0:
            return String("allowed")
        if self._code == 1:
            return String("not_a_member")
        if self._code == 2:
            return String("insufficient_role")
        return String("key_constraint")

    def __eq__(self, other: KeyDecision) -> Bool:
        return self._code == other._code

    def __ne__(self, other: KeyDecision) -> Bool:
        return self._code != other._code
