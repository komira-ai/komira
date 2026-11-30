# =============================================================================
# auth_store/authority.mojo -- what an API key may do now: its principal's
#   membership, then the key's constraints.
# =============================================================================
#
# `key_decision` reads the membership first and the key's constraints
# (constraints.mojo) only once the membership has allowed. So a mask that
# names a capability the principal's role does not reach changes nothing: the
# call was refused already, as INSUFFICIENT_ROLE. A key whose principal is no
# longer a member is NOT_A_MEMBER whatever the key says. Which role each
# capability needs is the caller's rule, passed in as `needed`; the membership
# is read by the caller for each call, from the directory, so a change to it
# takes effect on the next call with no key written.
# =============================================================================

from db import Uuid
from directory import Membership, Role

from auth_store.constraints import KeyDecision
from auth_store.rows import ApiKeyInfo


def key_decision(
    key: ApiKeyInfo,
    membership: Optional[Membership],
    needed: Role,
    org: Uuid,
    scope: Optional[Uuid],
    capability: Int,
) -> KeyDecision:
    """May the principal of `key` use `capability` in `org`, naming `scope`,
    now? `membership` is the principal's membership in `org` as read for this
    call (`DirectoryStore.get_membership(org, key.user_id)`), and `needed` the
    role the caller's rules require for `capability`.

    In order: no membership, or one that is not the key principal's in `org`,
    is NOT_A_MEMBER; a role below `needed` is INSUFFICIENT_ROLE; only then are
    the key's constraints read, and a call outside them is KEY_CONSTRAINT.
    Anything else is ALLOWED. `key` is what `ApiKeyStore.resolve` answered for
    this call: a key that is live now."""
    if not membership:
        return KeyDecision.not_a_member()
    ref member = membership.value()
    if member.user_id != key.user_id or member.org != org:
        return KeyDecision.not_a_member()
    if not member.role.at_least(needed):
        return KeyDecision.insufficient_role()
    if not key.constraints.permits(org, scope, capability):
        return KeyDecision.key_constraint()
    return KeyDecision.allowed()
