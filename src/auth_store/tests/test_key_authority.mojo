# =============================================================================
# test_key_authority.mojo -- what an API key may do: the principal's
#   membership, read from the directory at the call, then the key's
#   constraints.
# =============================================================================
#
# The memberships come from a `directory.DirectoryStore` and the keys from an
# `ApiKeyStore`, each on its own in-memory db_sqlite database. The caller's
# rule of which role each capability needs is the table `_needs` below:
# capability 0 needs a viewer, 1 a developer, every other an admin.
#
#   test_empty_mask_permits_nothing
#       mask 0 leaves no capability reachable, and constraints with it permit
#       nothing in their own organization
#   test_unconstrained_mask_narrows_nothing
#       mask -1 leaves every capability reachable
#   test_one_bit_permits_only_its_capability
#       a mask with one bit leaves exactly that capability reachable
#   test_capability_outside_the_count_fails_closed
#       a narrowing mask leaves no capability below 0 or at or above
#       CAPABILITY_COUNT reachable
#   test_mask_validity
#       -1, 0 and every mask below the capability count are valid; every
#       other negative value and any bit at or above the count is not, and an
#       invalid mask (a row no mint wrote) leaves nothing reachable
#   test_constraints_fence_the_org_and_the_scope
#       a call in another organization is refused; a key without a scope
#       permits any scope or none; a key with a scope permits only that scope
#       and refuses another or none
#   test_role_is_read_before_the_mask
#       a developer's key whose mask names an admin capability is refused as
#       insufficient_role, the mask cannot raise a role; a capability the
#       role reaches but the mask leaves out is refused as key_constraint; one
#       both reach is allowed
#   test_empty_mask_refuses_an_admin_everything
#       an admin's key with mask 0 is refused every capability as
#       key_constraint, while an unconstrained key of the same admin is
#       allowed each
#   test_a_principal_with_no_membership_gets_nothing
#       an unconstrained key whose principal has no membership is refused as
#       not_a_member; after a member's membership is removed, the same key
#       still resolves but is refused as not_a_member, with no key written
#   test_membership_must_be_the_key_principals_in_the_call_org
#       a membership of another user, or in another organization, is
#       not_a_member
#   test_org_constraint_fences_a_second_org_of_the_principal
#       an admin of two organizations holding a key for one is refused in
#       the other as key_constraint
#   test_decision_is_membership_and_constraints_never_more
#       over every role, needed role, capability, mask shape and scope, a key
#       is allowed exactly when the membership allows and the constraints
#       permit
#   test_machine_principal_acts_only_through_its_key
#       a service principal gets its placeholder email and kind, cannot sign
#       in with a password since it has no credential, and its key is
#       allowed what its membership reaches and nothing else
#   test_decision_names
#       the four decisions have distinct names, and only allowed is allowed
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import Uuid, from_hyphenated
from db_sqlite import SqliteDatabase
from directory import (
    PRINCIPAL_SERVICE,
    TIER_TEAM,
    DirectoryStore,
    Membership,
    Role,
)
from directory import migrate as migrate_directory
from login_tokens import TokenEntropy

from auth_store import (
    ApiKeyInfo,
    ApiKeyStore,
    CAPABILITY_COUNT,
    CredentialStore,
    KEY_MASK_UNCONSTRAINED,
    KeyConstraints,
    KeyDecision,
    key_decision,
    mask_allows,
    mask_is_valid,
    migrate,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime Keys = ApiKeyStore[SqliteDatabase]
comptime People = DirectoryStore[SqliteDatabase]
comptime T0: Int64 = 1790000000000000
comptime DAY_US: Int64 = 24 * 3600 * 1_000_000


struct _Counting(TokenEntropy):
    """Byte i of a draw is `start + i` (mod 256)."""

    var start: Int

    def __init__(out self, start: Int):
        self.start = start

    def draw(mut self, count: Int) raises -> List[UInt8]:
        var out = List[UInt8]()
        for i in range(count):
            out.append(UInt8((self.start + i) % 256))
        return out^


def _rt() raises -> Rt:
    return Rt.new(NoopSink(_placeholder=UInt8(0)))


def _id(n: Int) raises -> Uuid:
    """A fixed UUID whose last group ends in the decimal digits of `n`."""
    var tail = String(n)
    while tail.byte_length() < 12:
        tail = "0" + tail.copy()
    return from_hyphenated("019a0000-0000-7000-8000-" + tail)


def _needs(capability: Int) -> Role:
    """The caller's rule in these tests: 0 needs a viewer, 1 a developer,
    every other capability an admin."""
    if capability == 0:
        return Role.viewer()
    if capability == 1:
        return Role.developer()
    return Role.admin()


def _keys(mut reactor: Reactor[Rt.Sink]) raises -> Keys:
    return Keys(migrate[Rt, SqliteDatabase](SqliteDatabase(String(":memory:")), reactor))


def _people(mut reactor: Reactor[Rt.Sink]) raises -> People:
    var people = People(migrate_directory[Rt, SqliteDatabase](SqliteDatabase(String(":memory:")), reactor))
    for org in range(20, 23):
        _ = people.create_org[Rt](
            reactor, _id(org), "Org " + String(org), "org-" + String(org), TIER_TEAM, Optional[Uuid](), T0
        )
    return people^


def _constraints(org: Int, mask: Int64) raises -> KeyConstraints:
    return KeyConstraints(org=_id(org), scope=Optional[Uuid](), capability_mask=mask)


def _bit(capability: Int) -> Int64:
    return Int64(1) << Int64(capability)


def _live(
    mut keys: Keys, mut reactor: Reactor[Rt.Sink], start: Int, id: Int, user: Uuid, constraints: KeyConstraints
) raises -> ApiKeyInfo:
    """Mint key `_id(id)` for `user` and resolve it at T0, as a call would."""
    var entropy = _Counting(start)
    var token = keys.mint[Rt, _Counting](reactor, entropy, _id(id), user, constraints, "k", T0, DAY_US)
    return keys.resolve[Rt](reactor, token.as_str(), T0).value().copy()


def _decide(
    mut people: People, mut reactor: Reactor[Rt.Sink], key: ApiKeyInfo, org: Int, capability: Int
) raises -> String:
    """The decision on `key` for `capability` in `_id(org)`, naming no scope,
    with the membership read from the directory now."""
    var membership = people.get_membership[Rt](reactor, _id(org), key.user_id)
    return key_decision(key, membership, _needs(capability), _id(org), Optional[Uuid](), capability).name()


def test_empty_mask_permits_nothing() raises:
    var empty = _constraints(20, Int64(0))
    for c in range(CAPABILITY_COUNT):
        assert_false(mask_allows(Int64(0), c), "mask 0 leaves capability " + String(c) + " out")
        assert_false(empty.permits(_id(20), Optional[Uuid](), c), "mask 0 permits nothing, " + String(c))


def test_unconstrained_mask_narrows_nothing() raises:
    for c in range(CAPABILITY_COUNT):
        assert_true(mask_allows(KEY_MASK_UNCONSTRAINED, c), "mask -1 leaves capability " + String(c))


def test_one_bit_permits_only_its_capability() raises:
    for named in range(CAPABILITY_COUNT):
        for probe in range(CAPABILITY_COUNT):
            assert_equal(
                mask_allows(_bit(named), probe),
                probe == named,
                "bit " + String(named) + ", capability " + String(probe),
            )


def test_capability_outside_the_count_fails_closed() raises:
    var narrow = (Int64(1) << Int64(CAPABILITY_COUNT)) - 1
    var outside = List[Int]()
    outside.append(-1)
    outside.append(CAPABILITY_COUNT)
    outside.append(63)
    outside.append(64)
    for i in range(len(outside)):
        assert_false(mask_allows(narrow, outside[i]), "capability " + String(outside[i]))


def test_mask_validity() raises:
    assert_true(mask_is_valid(KEY_MASK_UNCONSTRAINED))
    for m in range(1 << CAPABILITY_COUNT):
        assert_true(mask_is_valid(Int64(m)), "mask " + String(m))
    var invalid = List[Int64]()
    invalid.append(Int64(-2))
    invalid.append(Int64(-9223372036854775807) - 1)
    invalid.append(_bit(CAPABILITY_COUNT))
    invalid.append(_bit(CAPABILITY_COUNT) | Int64(1))
    invalid.append(_bit(62))
    for i in range(len(invalid)):
        assert_false(mask_is_valid(invalid[i]), "mask " + String(invalid[i]))
        for c in range(CAPABILITY_COUNT):
            assert_false(mask_allows(invalid[i], c), "an invalid mask leaves nothing, " + String(invalid[i]))


def test_constraints_fence_the_org_and_the_scope() raises:
    var wide = _constraints(20, KEY_MASK_UNCONSTRAINED)
    assert_true(wide.permits(_id(20), Optional[Uuid](), 0))
    assert_true(wide.permits(_id(20), Optional[Uuid](_id(30)), 0), "a key with no scope permits any scope")
    assert_false(wide.permits(_id(21), Optional[Uuid](), 0), "another organization is refused")
    var scoped = KeyConstraints(org=_id(20), scope=Optional[Uuid](_id(30)), capability_mask=KEY_MASK_UNCONSTRAINED)
    assert_true(scoped.permits(_id(20), Optional[Uuid](_id(30)), 0), "its own scope")
    assert_false(scoped.permits(_id(20), Optional[Uuid](_id(31)), 0), "another scope is refused")
    assert_false(scoped.permits(_id(20), Optional[Uuid](), 0), "a call naming no scope is refused")
    assert_false(scoped.permits(_id(21), Optional[Uuid](_id(30)), 0), "its scope in another organization")


def test_role_is_read_before_the_mask() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var people = _people(reactor)
    var keys = _keys(reactor)
    _ = people.add_member[Rt](reactor, _id(20), _id(10), Role.developer(), T0)
    var admin_only = _live(keys, reactor, 0, 1, _id(10), _constraints(20, _bit(2)))
    assert_equal(
        _decide(people, reactor, admin_only, 20, 2),
        "insufficient_role",
        "a mask naming an admin capability does not make a developer an admin",
    )
    assert_equal(
        _decide(people, reactor, admin_only, 20, 1),
        "key_constraint",
        "the mask leaves out a capability the role reaches",
    )
    var developer = _live(keys, reactor, 100, 2, _id(10), _constraints(20, _bit(1)))
    assert_equal(_decide(people, reactor, developer, 20, 1), "allowed", "both the role and the mask reach it")


def test_empty_mask_refuses_an_admin_everything() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var people = _people(reactor)
    var keys = _keys(reactor)
    _ = people.add_member[Rt](reactor, _id(20), _id(10), Role.admin(), T0)
    var empty = _live(keys, reactor, 0, 1, _id(10), _constraints(20, Int64(0)))
    var wide = _live(keys, reactor, 100, 2, _id(10), _constraints(20, KEY_MASK_UNCONSTRAINED))
    for c in range(CAPABILITY_COUNT):
        assert_equal(_decide(people, reactor, empty, 20, c), "key_constraint", "mask 0, capability " + String(c))
        assert_equal(_decide(people, reactor, wide, 20, c), "allowed", "the admin holds capability " + String(c))


def test_a_principal_with_no_membership_gets_nothing() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var people = _people(reactor)
    var keys = _keys(reactor)
    var stranger = _live(keys, reactor, 0, 1, _id(11), _constraints(20, KEY_MASK_UNCONSTRAINED))
    assert_equal(_decide(people, reactor, stranger, 20, 0), "not_a_member", "the key carries no authority of its own")
    _ = people.add_member[Rt](reactor, _id(20), _id(10), Role.admin(), T0)
    _ = people.add_member[Rt](reactor, _id(20), _id(12), Role.developer(), T0)
    var bearer_entropy = _Counting(100)
    var token = keys.mint[Rt, _Counting](
        reactor, bearer_entropy, _id(2), _id(12), _constraints(20, KEY_MASK_UNCONSTRAINED), "k", T0, DAY_US
    )
    var before = keys.resolve[Rt](reactor, token.as_str(), T0).value().copy()
    assert_equal(_decide(people, reactor, before, 20, 1), "allowed")
    assert_equal(people.remove_member[Rt](reactor, _id(20), _id(12)).name(), "done")
    var after = keys.resolve[Rt](reactor, token.as_str(), T0 + 1)
    assert_true(after.__bool__(), "the key itself is untouched")
    assert_equal(after.value().version, Int64(1), "no key was written")
    assert_equal(
        _decide(people, reactor, after.value(), 20, 0),
        "not_a_member",
        "removing the membership ends what the key can do at its next call",
    )


def test_membership_must_be_the_key_principals_in_the_call_org() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var keys = _keys(reactor)
    var key = _live(keys, reactor, 0, 1, _id(10), _constraints(20, KEY_MASK_UNCONSTRAINED))
    var other_user = Membership(org=_id(20), user_id=_id(11), role=Role.admin(), created_at=T0, updated_at=T0)
    var other_org = Membership(org=_id(21), user_id=_id(10), role=Role.admin(), created_at=T0, updated_at=T0)
    assert_equal(
        key_decision(key, Optional[Membership](other_user^), Role.viewer(), _id(20), Optional[Uuid](), 0).name(),
        "not_a_member",
        "another user's membership",
    )
    assert_equal(
        key_decision(key, Optional[Membership](other_org^), Role.viewer(), _id(20), Optional[Uuid](), 0).name(),
        "not_a_member",
        "a membership in another organization",
    )


def test_org_constraint_fences_a_second_org_of_the_principal() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var people = _people(reactor)
    var keys = _keys(reactor)
    _ = people.add_member[Rt](reactor, _id(20), _id(10), Role.admin(), T0)
    _ = people.add_member[Rt](reactor, _id(21), _id(10), Role.admin(), T0)
    var for_20 = _live(keys, reactor, 0, 1, _id(10), _constraints(20, KEY_MASK_UNCONSTRAINED))
    assert_equal(_decide(people, reactor, for_20, 20, 0), "allowed", "the organization it names")
    assert_equal(_decide(people, reactor, for_20, 21, 0), "key_constraint", "not the principal's other organization")


def test_decision_is_membership_and_constraints_never_more() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var keys = _keys(reactor)
    var roles = List[Role]()
    roles.append(Role.viewer())
    roles.append(Role.developer())
    roles.append(Role.admin())
    var scopes = List[Optional[Uuid]]()
    scopes.append(Optional[Uuid]())
    scopes.append(Optional[Uuid](_id(30)))
    scopes.append(Optional[Uuid](_id(31)))
    var n = 0
    for c in range(CAPABILITY_COUNT):
        var masks = List[Int64]()
        masks.append(KEY_MASK_UNCONSTRAINED)
        masks.append(Int64(0))
        masks.append(_bit(c))
        masks.append(_bit((c + 1) % CAPABILITY_COUNT))
        for m in range(len(masks)):
            for ks in range(len(scopes)):
                var constraints = KeyConstraints(org=_id(20), scope=scopes[ks].copy(), capability_mask=masks[m])
                n += 1
                var key = _live(keys, reactor, n, n, _id(10), constraints)
                for r in range(len(roles)):
                    for needed in range(len(roles)):
                        for cs in range(len(scopes)):
                            var member = Membership(
                                org=_id(20), user_id=_id(10), role=roles[r], created_at=T0, updated_at=T0
                            )
                            var got = key_decision(
                                key, Optional[Membership](member^), roles[needed], _id(20), scopes[cs].copy(), c
                            )
                            var base = roles[r].at_least(roles[needed])
                            var within = key.constraints.permits(_id(20), scopes[cs].copy(), c)
                            assert_equal(
                                got.is_allowed(),
                                base and within,
                                "capability " + String(c) + " mask " + String(masks[m]) + " role " + String(r),
                            )
                            if not base:
                                assert_equal(got.name(), "insufficient_role", "the role is read first")


def test_machine_principal_acts_only_through_its_key() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var people = _people(reactor)
    var keys = _keys(reactor)
    var robot = people.create_principal[Rt](reactor, _id(40), PRINCIPAL_SERVICE, "deploy", _id(20), "Deploy", T0)
    assert_equal(robot.email, "svc.deploy@" + _id(20).to_hyphenated() + ".system.invalid")
    assert_false(robot.is_human())
    var credentials = CredentialStore[SqliteDatabase](
        migrate[Rt, SqliteDatabase](SqliteDatabase(String(":memory:")), reactor)
    )
    assert_false(
        credentials.authenticate[Rt](reactor, robot.email, "any password at all").__bool__(),
        "a machine principal has no credential and cannot sign in with a password",
    )
    assert_false(credentials.authenticate[Rt](reactor, robot.email, "").__bool__(), "nor with an empty one")
    var key = _live(keys, reactor, 0, 1, robot.id, _constraints(20, KEY_MASK_UNCONSTRAINED))
    assert_equal(_decide(people, reactor, key, 20, 0), "not_a_member", "before it is a member it gets nothing")
    _ = people.add_member[Rt](reactor, _id(20), robot.id, Role.developer(), T0)
    assert_equal(_decide(people, reactor, key, 20, 1), "allowed", "its membership reaches developer capabilities")
    assert_equal(_decide(people, reactor, key, 20, 2), "insufficient_role", "and no further")


def test_decision_names() raises:
    var all = List[KeyDecision]()
    all.append(KeyDecision.allowed())
    all.append(KeyDecision.not_a_member())
    all.append(KeyDecision.insufficient_role())
    all.append(KeyDecision.key_constraint())
    var names = String()
    for i in range(len(all)):
        names += all[i].name() + ","
        assert_equal(all[i].is_allowed(), i == 0)
        for j in range(len(all)):
            assert_equal(all[i] == all[j], i == j)
            assert_equal(all[i] != all[j], i != j)
    assert_equal(names, "allowed,not_a_member,insufficient_role,key_constraint,")


def main() raises:
    test_empty_mask_permits_nothing()
    test_unconstrained_mask_narrows_nothing()
    test_one_bit_permits_only_its_capability()
    test_capability_outside_the_count_fails_closed()
    test_mask_validity()
    test_constraints_fence_the_org_and_the_scope()
    test_role_is_read_before_the_mask()
    test_empty_mask_refuses_an_admin_everything()
    test_a_principal_with_no_membership_gets_nothing()
    test_membership_must_be_the_key_principals_in_the_call_org()
    test_org_constraint_fences_a_second_org_of_the_principal()
    test_decision_is_membership_and_constraints_never_more()
    test_machine_principal_acts_only_through_its_key()
    test_decision_names()
    print("PASS auth_store test_key_authority")
