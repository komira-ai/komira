# =============================================================================
# test_store_sqlite.mojo -- DirectoryStore on an in-memory db_sqlite database.
# =============================================================================
#
# Each test gets a new in-memory database with the migration chain applied.
# Ids are fixed UUIDs and times fixed integers: nothing reads a clock.
#
#   test_migration_chain_applies_once
#       the chain applies every step on an empty database, a second run
#       applies none, and the tables it creates are exactly directory_tables()
#   test_user_create_and_read_back
#       a user reads back by id and by email with every field; an unknown id
#       or email gives None; a display-name change stamps updated_at, moves
#       the version and keeps the email; it is False for an unknown id
#   test_user_email_unique
#       a second user with the same email is refused with ERR_EMAIL_TAKEN and
#       not written; an email differing only in case is another user (emails
#       match exactly as stored); an id that exists is refused with
#       ERR_USER_EXISTS and the stored user is unchanged
#   test_organization_create_and_read_back
#       an organization reads back with its tier and owner, and with no owner;
#       an unknown tier is refused before anything is written; an id that
#       exists is refused; a slug another organization holds is refused by
#       the database; an unknown stored tier raises on read
#   test_membership_create_and_read_back
#       a membership reads back with its role from the organization's and the
#       user's side, each listed in id order; adding an existing member
#       answers False and leaves the role as it was
#   test_non_member_gets_nothing
#       a user with no membership gets None, is not listed, and a role change
#       or removal answers NOT_MEMBER without writing; so does an
#       organization that does not exist
#   test_organization_isolation
#       an admin of one organization has no membership, role or listing in
#       another, and cannot be changed or removed there
#   test_removal_is_idempotent
#       a removal removes the membership and keeps the user; a second removal
#       answers NOT_MEMBER and changes nothing
#   test_role_change
#       a promotion and a demotion of a non-last admin are done and stamp
#       updated_at; a change to the role already held is done and writes
#       nothing; each write moves the organization's version by one
#   test_last_admin_cannot_leave_be_demoted_or_removed
#       the only admin's demotion to developer or viewer, removal and leaving
#       answer LAST_ADMIN and write nothing, whoever the owner column names;
#       with a second admin each is done; a non-admin leaves freely
#   test_unknown_stored_role_is_an_error
#       a membership row with an unknown role ordinal raises ERR_UNKNOWN_ROLE
#       on read, and the guard raises rather than count it
#   test_member_change_names
#       the four MemberChange outcomes have distinct names
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbValue, MigrationRunner, Uuid, from_hyphenated
from db.blocking import db_blocking_execute, db_blocking_query
from db_sqlite import SqliteDatabase

from directory import (
    DIRECTORY_MIGRATION_LEDGER,
    DirectoryStore,
    ERR_EMAIL_TAKEN,
    ERR_ORG_EXISTS,
    ERR_UNKNOWN_ROLE,
    ERR_UNKNOWN_TIER,
    ERR_USER_EXISTS,
    MemberChange,
    Membership,
    Role,
    TIER_ENTERPRISE,
    TIER_INDIVIDUAL,
    TIER_TEAM,
    directory_migrations,
    directory_tables,
    migrate,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime Store = DirectoryStore[SqliteDatabase]
comptime OK = "ok"
comptime T0: Int64 = 1790000000000000
comptime T1: Int64 = 1790000000500000


def _rt() raises -> Rt:
    return Rt.new(NoopSink(_placeholder=UInt8(0)))


def _id(n: Int) raises -> Uuid:
    """A fixed UUID whose last group ends in the decimal digits of `n`."""
    var tail = String(n)
    while tail.byte_length() < 12:
        tail = "0" + tail.copy()
    return from_hyphenated("019a0000-0000-7000-8000-" + tail)


def _store() raises -> Store:
    var rt = _rt()
    ref reactor = rt.reactor()
    var db = migrate[Rt, SqliteDatabase](SqliteDatabase(String(":memory:")), reactor)
    return Store(db^)


def _org(mut store: Store, mut reactor: Reactor[Rt.Sink], n: Int) raises:
    _ = store.create_org[Rt](reactor, _id(n), "Org " + String(n), "org-" + String(n), TIER_TEAM, Optional[Uuid](), T0)


def _version(mut store: Store, mut reactor: Reactor[Rt.Sink], org: Uuid) raises -> Int64:
    return store.get_org[Rt](reactor, org).value().version


def _role(mut store: Store, mut reactor: Reactor[Rt.Sink], org: Uuid, user: Uuid) raises -> String:
    """The member's role name, or `none`."""
    var m = store.get_membership[Rt](reactor, org, user)
    if not m:
        return String("none")
    return m.value().role.name()


def _users(members: List[Membership]) -> String:
    var out = String()
    for i in range(len(members)):
        if i > 0:
            out += ","
        out += members[i].user_id.to_hyphenated() + "=" + members[i].role.name()
    return out^


def _orgs(members: List[Membership]) -> String:
    var out = String()
    for i in range(len(members)):
        if i > 0:
            out += ","
        out += members[i].org.to_hyphenated()
    return out^


def test_migration_chain_applies_once() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var runner = MigrationRunner[SqliteDatabase](
        SqliteDatabase(String(":memory:")), String(DIRECTORY_MIGRATION_LEDGER)
    )
    var steps = directory_migrations()
    assert_equal(runner.run[Rt](reactor, steps), len(steps), "every step applies on an empty database")
    assert_equal(runner.run[Rt](reactor, steps), 0, "a second run applies nothing")
    assert_equal(runner.current_version[Rt](reactor), len(steps))
    var rows = db_blocking_query(
        runner.db(),
        String(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"
            " AND name != '_komira_directory_migrations' ORDER BY name"
        ),
        List[DbValue](),
    )
    var created = String()
    for i in range(rows.__len__()):
        created += rows.row(i).get_text(0) + "\n"
    var declared = directory_tables()
    var listed = String()
    for i in range(len(declared)):
        listed += declared[i] + "\n"
    assert_equal(created, listed, "the chain creates exactly directory_tables()")
    # A migrated database handed back by `migrate` takes a second `migrate`
    # without error and keeps its rows.
    var db = runner^.into_db()
    var store = Store(migrate[Rt, SqliteDatabase](db^, reactor))
    _org(store, reactor, 1)
    var again = Store(migrate[Rt, SqliteDatabase](store^.into_database(), reactor))
    assert_true(again.get_org[Rt](reactor, _id(1)).__bool__(), "a re-run keeps the rows")


def test_user_create_and_read_back() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var made = store.create_user[Rt](reactor, _id(10), "Ann@Example.com", "Ann", T0)
    assert_equal(made.version, Int64(1))
    var got = store.get_user[Rt](reactor, _id(10)).value().copy()
    assert_true(got.id == _id(10))
    assert_equal(got.email, "Ann@Example.com", "the email is stored exactly as given")
    assert_equal(got.display_name, "Ann")
    assert_equal(got.created_at, T0)
    assert_equal(got.updated_at, T0)
    assert_equal(got.version, Int64(1))
    var by_email = store.get_user_by_email[Rt](reactor, "Ann@Example.com").value().copy()
    assert_true(by_email.id == _id(10))
    assert_false(store.get_user[Rt](reactor, _id(11)).__bool__(), "an unknown id is None")
    assert_false(store.get_user_by_email[Rt](reactor, "nobody@example.com").__bool__())

    assert_true(store.update_display_name[Rt](reactor, _id(10), "Ann B", T1))
    var renamed = store.get_user[Rt](reactor, _id(10)).value().copy()
    assert_equal(renamed.display_name, "Ann B")
    assert_equal(renamed.email, "Ann@Example.com", "a rename keeps the email")
    assert_equal(renamed.created_at, T0)
    assert_equal(renamed.updated_at, T1)
    assert_equal(renamed.version, Int64(2))
    assert_false(store.update_display_name[Rt](reactor, _id(11), "Ghost", T1), "an unknown id is False")
    assert_false(store.get_user[Rt](reactor, _id(11)).__bool__(), "and writes no user")


def test_user_email_unique() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _ = store.create_user[Rt](reactor, _id(10), "ann@example.com", "Ann", T0)
    var got = String(OK)
    try:
        _ = store.create_user[Rt](reactor, _id(11), "ann@example.com", "Impostor", T1)
    except e:
        got = String(e)
    assert_equal(got, String(ERR_EMAIL_TAKEN))
    assert_false(store.get_user[Rt](reactor, _id(11)).__bool__(), "the refused user is not written")

    # Emails match exactly as stored: a different case is a different email.
    _ = store.create_user[Rt](reactor, _id(12), "ANN@example.com", "Other Ann", T1)
    assert_equal(store.get_user_by_email[Rt](reactor, "ANN@example.com").value().display_name, "Other Ann")
    assert_equal(store.get_user_by_email[Rt](reactor, "ann@example.com").value().display_name, "Ann")

    got = String(OK)
    try:
        _ = store.create_user[Rt](reactor, _id(10), "fresh@example.com", "Reuse", T1)
    except e:
        got = String(e)
    assert_equal(got, String(ERR_USER_EXISTS))
    var kept = store.get_user[Rt](reactor, _id(10)).value().copy()
    assert_equal(kept.email, "ann@example.com", "the stored user is unchanged")
    assert_equal(kept.display_name, "Ann")
    assert_false(store.get_user_by_email[Rt](reactor, "fresh@example.com").__bool__())


def test_organization_create_and_read_back() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var made = store.create_org[Rt](reactor, _id(1), "Acme", "acme-0190abcd", TIER_TEAM, Optional[Uuid](_id(10)), T0)
    assert_equal(made.version, Int64(1))
    var got = store.get_org[Rt](reactor, _id(1)).value().copy()
    assert_true(got.id == _id(1))
    assert_equal(got.name, "Acme")
    assert_equal(got.slug, "acme-0190abcd")
    assert_equal(got.tier, TIER_TEAM)
    assert_true(got.owner_user_id.value() == _id(10))
    assert_equal(got.created_at, T0)
    assert_equal(got.updated_at, T0)
    assert_equal(got.version, Int64(1))

    _ = store.create_org[Rt](reactor, _id(2), "Solo", "u-solo", TIER_INDIVIDUAL, Optional[Uuid](), T0)
    var solo = store.get_org[Rt](reactor, _id(2)).value().copy()
    assert_false(solo.owner_user_id.__bool__(), "no owner reads back as none")
    assert_equal(solo.tier, TIER_INDIVIDUAL)
    _ = store.create_org[Rt](reactor, _id(3), "Big", "big", TIER_ENTERPRISE, Optional[Uuid](), T0)
    assert_equal(store.get_org[Rt](reactor, _id(3)).value().tier, TIER_ENTERPRISE)
    assert_false(store.get_org[Rt](reactor, _id(9)).__bool__(), "an unknown id is None")

    var refused = String(OK)
    try:
        _ = store.create_org[Rt](reactor, _id(4), "Odd", "odd", 3, Optional[Uuid](), T0)
    except e:
        refused = String(e)
    assert_equal(refused, String(ERR_UNKNOWN_TIER) + "3")
    assert_false(store.get_org[Rt](reactor, _id(4)).__bool__(), "the refused organization is not written")

    refused = String(OK)
    try:
        _ = store.create_org[Rt](reactor, _id(1), "Again", "again", TIER_TEAM, Optional[Uuid](), T1)
    except e:
        refused = String(e)
    assert_equal(refused, String(ERR_ORG_EXISTS))
    assert_equal(store.get_org[Rt](reactor, _id(1)).value().name, "Acme", "the stored organization is unchanged")

    refused = String(OK)
    try:
        _ = store.create_org[Rt](reactor, _id(5), "Copy", "acme-0190abcd", TIER_TEAM, Optional[Uuid](), T1)
    except e:
        refused = String(e)
    assert_true(refused != String(OK), "a slug another organization holds is refused")
    assert_false(store.get_org[Rt](reactor, _id(5)).__bool__())

    var params = List[DbValue]()
    params.append(DbValue.uuid(_id(6).bytes()))
    _ = db_blocking_execute(
        store.database(),
        String(
            "INSERT INTO organization (id, name, slug, tier, owner_user_id, created_at, updated_at, version)"
            " VALUES (?1, 'Bad', 'bad', 9, NULL, 0, 0, 1)"
        ),
        params^,
    )
    refused = String(OK)
    try:
        _ = store.get_org[Rt](reactor, _id(6))
    except e:
        refused = String(e)
    assert_equal(refused, String(ERR_UNKNOWN_TIER) + "9", "an unknown stored tier is a data error")


def test_membership_create_and_read_back() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _org(store, reactor, 1)
    _org(store, reactor, 2)
    assert_true(store.add_member[Rt](reactor, _id(1), _id(12), Role.viewer(), T0))
    assert_true(store.add_member[Rt](reactor, _id(1), _id(10), Role.admin(), T0))
    assert_true(store.add_member[Rt](reactor, _id(1), _id(11), Role.developer(), T0))
    assert_true(store.add_member[Rt](reactor, _id(2), _id(10), Role.viewer(), T0))

    var m = store.get_membership[Rt](reactor, _id(1), _id(10)).value().copy()
    assert_true(m.org == _id(1))
    assert_true(m.user_id == _id(10))
    assert_true(m.role == Role.admin())
    assert_equal(m.created_at, T0)
    assert_equal(m.updated_at, T0)
    assert_equal(
        _users(store.members_of[Rt](reactor, _id(1))),
        _id(10).to_hyphenated() + "=admin," + _id(11).to_hyphenated() + "=developer," + _id(12).to_hyphenated() + "=viewer",
        "an organization's members, by user id",
    )
    assert_equal(
        _orgs(store.memberships_of_user[Rt](reactor, _id(10))),
        _id(1).to_hyphenated() + "," + _id(2).to_hyphenated(),
        "a user's memberships, by organization id",
    )

    # Adding someone who is already a member never changes their role.
    assert_false(store.add_member[Rt](reactor, _id(1), _id(10), Role.viewer(), T1))
    var kept = store.get_membership[Rt](reactor, _id(1), _id(10)).value().copy()
    assert_true(kept.role == Role.admin(), "a second add does not demote")
    assert_equal(kept.updated_at, T0)


def test_non_member_gets_nothing() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _org(store, reactor, 1)
    _ = store.add_member[Rt](reactor, _id(1), _id(10), Role.admin(), T0)
    var before = _version(store, reactor, _id(1))
    assert_false(store.get_membership[Rt](reactor, _id(1), _id(20)).__bool__(), "a non-member gets None")
    assert_equal(len(store.memberships_of_user[Rt](reactor, _id(20))), 0)
    assert_true(store.change_role[Rt](reactor, _id(1), _id(20), Role.admin(), T1) == MemberChange.not_member())
    assert_false(store.get_membership[Rt](reactor, _id(1), _id(20)).__bool__(), "a role change does not add a member")
    assert_true(store.remove_member[Rt](reactor, _id(1), _id(20)) == MemberChange.not_member())
    assert_equal(_version(store, reactor, _id(1)), before, "nothing was written")
    assert_equal(_users(store.members_of[Rt](reactor, _id(1))), _id(10).to_hyphenated() + "=admin")

    # An organization that does not exist has no members to change.
    assert_equal(len(store.members_of[Rt](reactor, _id(9))), 0)
    assert_true(store.change_role[Rt](reactor, _id(9), _id(10), Role.viewer(), T1) == MemberChange.not_member())
    assert_true(store.remove_member[Rt](reactor, _id(9), _id(10)) == MemberChange.not_member())


def test_organization_isolation() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _org(store, reactor, 1)
    _org(store, reactor, 2)
    _ = store.add_member[Rt](reactor, _id(1), _id(10), Role.admin(), T0)
    _ = store.add_member[Rt](reactor, _id(2), _id(20), Role.admin(), T0)
    _ = store.add_member[Rt](reactor, _id(2), _id(21), Role.viewer(), T0)
    assert_equal(_role(store, reactor, _id(2), _id(10)), "none", "an admin of org 1 has no role in org 2")
    assert_equal(_orgs(store.memberships_of_user[Rt](reactor, _id(10))), _id(1).to_hyphenated())
    assert_equal(
        _users(store.members_of[Rt](reactor, _id(2))),
        _id(20).to_hyphenated() + "=admin," + _id(21).to_hyphenated() + "=viewer",
    )
    assert_true(store.change_role[Rt](reactor, _id(2), _id(10), Role.admin(), T1) == MemberChange.not_member())
    assert_true(store.remove_member[Rt](reactor, _id(2), _id(10)) == MemberChange.not_member())
    # The member of org 2 is changed in org 2 only.
    assert_true(store.change_role[Rt](reactor, _id(2), _id(21), Role.developer(), T1) == MemberChange.done())
    assert_equal(_role(store, reactor, _id(2), _id(21)), "developer")
    assert_equal(_role(store, reactor, _id(1), _id(21)), "none")
    assert_equal(_version(store, reactor, _id(1)), Int64(1), "org 1 was not touched")


def test_removal_is_idempotent() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _org(store, reactor, 1)
    _ = store.create_user[Rt](reactor, _id(11), "dev@example.com", "Dev", T0)
    _ = store.add_member[Rt](reactor, _id(1), _id(10), Role.admin(), T0)
    _ = store.add_member[Rt](reactor, _id(1), _id(11), Role.developer(), T0)
    assert_true(store.remove_member[Rt](reactor, _id(1), _id(11)) == MemberChange.done())
    assert_equal(_role(store, reactor, _id(1), _id(11)), "none")
    assert_true(store.get_user[Rt](reactor, _id(11)).__bool__(), "the user is kept")
    var after_first = _version(store, reactor, _id(1))
    assert_true(store.remove_member[Rt](reactor, _id(1), _id(11)) == MemberChange.not_member())
    assert_equal(_version(store, reactor, _id(1)), after_first, "a second removal writes nothing")
    assert_equal(_users(store.members_of[Rt](reactor, _id(1))), _id(10).to_hyphenated() + "=admin")


def test_role_change() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _org(store, reactor, 1)
    _ = store.add_member[Rt](reactor, _id(1), _id(10), Role.admin(), T0)
    _ = store.add_member[Rt](reactor, _id(1), _id(11), Role.viewer(), T0)
    assert_true(store.change_role[Rt](reactor, _id(1), _id(11), Role.admin(), T1) == MemberChange.done())
    var promoted = store.get_membership[Rt](reactor, _id(1), _id(11)).value().copy()
    assert_true(promoted.role == Role.admin())
    assert_equal(promoted.created_at, T0)
    assert_equal(promoted.updated_at, T1)
    assert_equal(_version(store, reactor, _id(1)), Int64(2))

    # Two admins: either one may be demoted.
    assert_true(store.change_role[Rt](reactor, _id(1), _id(10), Role.developer(), T1) == MemberChange.done())
    assert_equal(_role(store, reactor, _id(1), _id(10)), "developer")
    assert_equal(_version(store, reactor, _id(1)), Int64(3))

    # The role already held: done, nothing written (even for the last admin).
    assert_true(store.change_role[Rt](reactor, _id(1), _id(11), Role.admin(), T1 + 1) == MemberChange.done())
    assert_equal(store.get_membership[Rt](reactor, _id(1), _id(11)).value().updated_at, T1)
    assert_equal(_version(store, reactor, _id(1)), Int64(3))


def test_last_admin_cannot_leave_be_demoted_or_removed() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    # The owner column names someone else: it is not counted as an admin.
    _ = store.create_org[Rt](reactor, _id(1), "Acme", "acme", TIER_TEAM, Optional[Uuid](_id(11)), T0)
    _ = store.add_member[Rt](reactor, _id(1), _id(10), Role.admin(), T0)
    _ = store.add_member[Rt](reactor, _id(1), _id(11), Role.developer(), T0)
    assert_true(store.change_role[Rt](reactor, _id(1), _id(10), Role.developer(), T1) == MemberChange.last_admin())
    assert_true(store.change_role[Rt](reactor, _id(1), _id(10), Role.viewer(), T1) == MemberChange.last_admin())
    assert_true(store.remove_member[Rt](reactor, _id(1), _id(10)) == MemberChange.last_admin(), "removed or leaving")
    assert_equal(_role(store, reactor, _id(1), _id(10)), "admin")
    assert_equal(store.get_membership[Rt](reactor, _id(1), _id(10)).value().updated_at, T0)
    assert_equal(_version(store, reactor, _id(1)), Int64(1), "a refusal writes nothing")

    # A non-admin leaves freely, even with one admin.
    assert_true(store.remove_member[Rt](reactor, _id(1), _id(11)) == MemberChange.done())

    # With a second admin, the first may be demoted, and then the second may
    # not leave; promoted back, either may leave.
    _ = store.add_member[Rt](reactor, _id(1), _id(12), Role.admin(), T0)
    assert_true(store.change_role[Rt](reactor, _id(1), _id(10), Role.viewer(), T1) == MemberChange.done())
    assert_true(store.remove_member[Rt](reactor, _id(1), _id(12)) == MemberChange.last_admin())
    assert_true(store.change_role[Rt](reactor, _id(1), _id(10), Role.admin(), T1) == MemberChange.done())
    assert_true(store.remove_member[Rt](reactor, _id(1), _id(12)) == MemberChange.done())
    assert_equal(_users(store.members_of[Rt](reactor, _id(1))), _id(10).to_hyphenated() + "=admin")


def test_unknown_stored_role_is_an_error() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    _org(store, reactor, 1)
    _ = store.add_member[Rt](reactor, _id(1), _id(10), Role.admin(), T0)
    var params = List[DbValue]()
    params.append(DbValue.uuid(_id(1).bytes()))
    params.append(DbValue.uuid(_id(11).bytes()))
    _ = db_blocking_execute(
        store.database(),
        String(
            "INSERT INTO org_membership (org, user_id, role_int, created_at, updated_at) VALUES (?1, ?2, 7, 0, 0)"
        ),
        params^,
    )
    var got = String(OK)
    try:
        _ = store.get_membership[Rt](reactor, _id(1), _id(11))
    except e:
        got = String(e)
    assert_equal(got, String(ERR_UNKNOWN_ROLE) + "7")
    got = String(OK)
    try:
        _ = store.remove_member[Rt](reactor, _id(1), _id(10))
    except e:
        got = String(e)
    assert_equal(got, String(ERR_UNKNOWN_ROLE) + "7", "the guard refuses to count an unknown role")
    assert_equal(_version(store, reactor, _id(1)), Int64(1))


def test_member_change_names() raises:
    assert_equal(String(MemberChange.done()), "done")
    assert_equal(MemberChange.not_member().name(), "not_member")
    assert_equal(MemberChange.last_admin().name(), "last_admin")
    assert_equal(MemberChange.conflict().name(), "conflict")
    assert_true(MemberChange.done() != MemberChange.conflict())
    assert_false(MemberChange.last_admin() != MemberChange.last_admin())


def main() raises:
    test_migration_chain_applies_once()
    test_user_create_and_read_back()
    test_user_email_unique()
    test_organization_create_and_read_back()
    test_membership_create_and_read_back()
    test_non_member_gets_nothing()
    test_organization_isolation()
    test_removal_is_idempotent()
    test_role_change()
    test_last_admin_cannot_leave_be_demoted_or_removed()
    test_unknown_stored_role_is_an_error()
    test_member_change_names()
    print("PASS directory test_store_sqlite")
