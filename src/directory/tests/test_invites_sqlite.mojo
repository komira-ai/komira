# =============================================================================
# test_invites_sqlite.mojo -- the invite calls of DirectoryStore on an
#   in-memory db_sqlite database.
# =============================================================================
#
# Each test gets a new in-memory database with the migration chain applied.
# Ids are fixed UUIDs, times fixed integers and the token bytes pinned:
# nothing reads a clock or the system's randomness.
#
#   test_invite_table_added_to_an_earlier_database
#       a database migrated by the chain without the invite step takes only
#       that step, keeps its rows and then holds invites; a second run
#       applies nothing
#   test_issue_and_redeem
#       the token is `oi_` and the hex of the drawn bytes; the row holds its
#       hash, the normalized email, the role, the inviter, pending, version 1
#       and an expiry 7 days on; preview reads it back; a redeem with the
#       invite's email answers it redeemed at version 2 with the role it was
#       issued with, for each role
#   test_token_is_stored_only_as_its_hash
#       no column holds the plaintext; the stored hash presented as a token,
#       the token's body without its prefix, the token in upper case and an
#       empty token find nothing
#   test_wrong_email_leaves_the_invite_usable
#       a redeem with another email answers None and writes nothing, and the
#       invitee then redeems with the email in other case and with spaces
#   test_second_redeem_refused
#       a second redeem, with the right email, answers None and writes
#       nothing, and the redeemed invite no longer previews
#   test_expiry_at_seven_days
#       INVITE_TTL_US is 7 days; one microsecond before the expiry the invite
#       previews; at and after it neither preview nor redeem finds it, and
#       the refused redeem leaves it pending
#   test_revoke
#       a revoke naming another organization or an unknown id answers False
#       and writes nothing; a revoke of a pending invite answers True and
#       ends it for preview and redeem; a second revoke and a revoke of a
#       redeemed invite answer False and change nothing
#   test_issue_refusals
#       an email that is empty once normalized, an id that exists and a
#       failed or short entropy draw each raise and write nothing; the
#       existing invite stays redeemable
#   test_redeem_rolled_back_leaves_the_invite_pending
#       a redeem inside a caller's transaction that rolls back leaves the
#       invite pending, and it redeems again
#   test_unknown_stored_values_are_errors
#       a stored status or role ordinal the package does not know raises on
#       preview and on redeem, naming the value; it is never read as usable
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from db import DbRows, DbValue, Migration, MigrationRunner, Uuid, from_hyphenated
from db_sqlite import SqliteDatabase
from login_tokens import TokenEntropy, hash_token

from directory import (
    DIRECTORY_MIGRATION_LEDGER,
    DirectoryStore,
    ERR_INVITE_EMAIL_EMPTY,
    ERR_INVITE_EXISTS,
    ERR_UNKNOWN_INVITE_STATUS,
    ERR_UNKNOWN_ROLE,
    INVITE_PENDING,
    INVITE_REDEEMED,
    INVITE_REVOKED,
    INVITE_TTL_US,
    Invite,
    Role,
    TIER_TEAM,
    directory_migrations,
    migrate,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime Store = DirectoryStore[SqliteDatabase]
comptime OK = "ok"
comptime T0: Int64 = 1790000000000000
comptime T1: Int64 = 1790000000500000
comptime ENTROPY_FAILED = "pinned entropy: the draw failed"
# The token from bytes 0, 1, ..., 31.
comptime TOKEN_0 = "oi_000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"


struct Pinned(TokenEntropy):
    """Bytes `start`, `start + 1`, ... (mod 256) on every draw; `fail`
    makes a draw raise, `short` makes it return one byte too few."""

    var start: Int
    var fail: Bool
    var short: Bool

    def __init__(out self, start: Int):
        self.start = start
        self.fail = False
        self.short = False

    def draw(mut self, count: Int) raises -> List[UInt8]:
        if self.fail:
            raise Error(String(ENTROPY_FAILED))
        var out = List[UInt8]()
        var n = count - 1 if self.short else count
        for i in range(n):
            out.append(UInt8((self.start + i) % 256))
        self.start += 64
        return out^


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
    var store = Store(db^)
    _ = store.create_org[Rt](reactor, _id(1), "Acme", "acme", TIER_TEAM, Optional[Uuid](), T0)
    _ = store.create_org[Rt](reactor, _id(2), "Other", "other", TIER_TEAM, Optional[Uuid](), T0)
    return store^


def _issue(mut store: Store, mut reactor: Reactor[Rt.Sink], mut entropy: Pinned, n: Int, email: String) raises -> String:
    """Invite `_id(n)` to organization 1 for `email` as a developer, issued
    by user 10 at T0; its plaintext token."""
    return store.issue_invite[Rt](reactor, entropy, _id(n), _id(1), email, Role.developer(), _id(10), T0).as_str()


def _rows(mut store: Store, mut reactor: Reactor[Rt.Sink], n: Int) raises -> DbRows:
    """Invite `_id(n)` as stored: token_hash, email, status, version,
    role_int, expires_at, created_at."""
    var p = List[DbValue]()
    p.append(DbValue.uuid(_id(n).bytes()))
    return store.database().query[Rt](
        reactor,
        String(
            "SELECT token_hash, email, status, version, role_int, expires_at, created_at"
            " FROM org_invite WHERE id = ?1"
        ),
        p^,
    )


def _state(mut store: Store, mut reactor: Reactor[Rt.Sink], n: Int) raises -> String:
    """`<status>@<version>` of invite `_id(n)`, or `none`."""
    var rows = _rows(store, reactor, n)
    if rows.__len__() == 0:
        return String("none")
    return String(rows.row(0).get_int8(2)) + "@" + String(rows.row(0).get_int8(3))


def _count(mut store: Store, mut reactor: Reactor[Rt.Sink]) raises -> Int:
    var rows = store.database().query[Rt](reactor, String("SELECT id FROM org_invite"), List[DbValue]())
    return rows.__len__()


def _pending(v: Int64) -> String:
    return String(INVITE_PENDING) + "@" + String(v)


def test_invite_table_added_to_an_earlier_database() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var earlier = List[Migration]()
    var all_steps = directory_migrations()
    for i in range(len(all_steps)):
        if all_steps[i].name != "directory_v1_org_invite":
            earlier.append(all_steps[i].copy())
    assert_equal(len(earlier), len(all_steps) - 1, "the chain holds the invite step once")
    var runner = MigrationRunner[SqliteDatabase](
        SqliteDatabase(String(":memory:")), String(DIRECTORY_MIGRATION_LEDGER)
    )
    _ = runner.run[Rt](reactor, earlier)
    var store = Store(runner^.into_db())
    _ = store.create_org[Rt](reactor, _id(1), "Acme", "acme", TIER_TEAM, Optional[Uuid](), T0)
    var upgrade = MigrationRunner[SqliteDatabase](store^.into_database(), String(DIRECTORY_MIGRATION_LEDGER))
    assert_equal(upgrade.run[Rt](reactor, directory_migrations()), 1, "only the invite step applies")
    assert_equal(upgrade.run[Rt](reactor, directory_migrations()), 0, "a second run applies nothing")
    var after = Store(upgrade^.into_db())
    assert_true(after.get_org[Rt](reactor, _id(1)).__bool__(), "the earlier rows are kept")
    var entropy = Pinned(0)
    var token = _issue(after, reactor, entropy, 100, "ann@example.com")
    assert_true(after.redeem_invite[Rt](reactor, token, "ann@example.com", T1).__bool__())


def _check_invite(invite: Invite, status: Int, version: Int64, role: Role, token: String) raises:
    assert_true(invite.id == _id(100))
    assert_true(invite.org == _id(1))
    assert_equal(invite.token_hash, hash_token(token))
    assert_equal(invite.role.name(), role.name())
    assert_equal(invite.email, "ann.lee@example.com")
    assert_equal(invite.status, status)
    assert_true(invite.invited_by == _id(10))
    assert_equal(invite.expires_at, T0 + INVITE_TTL_US)
    assert_equal(invite.created_at, T0)
    assert_equal(invite.version, version)


def test_issue_and_redeem() raises:
    var roles = List[Role]()
    roles.append(Role.viewer())
    roles.append(Role.developer())
    roles.append(Role.admin())
    for r in range(len(roles)):
        var store = _store()
        var rt = _rt()
        ref reactor = rt.reactor()
        var entropy = Pinned(0)
        var role = roles[r]
        var token = store.issue_invite[Rt](
            reactor, entropy, _id(100), _id(1), "  Ann.Lee@Example.COM ", role, _id(10), T0
        ).as_str()
        assert_equal(token, TOKEN_0, "the token is oi_ and the hex of the drawn bytes")
        var rows = _rows(store, reactor, 100)
        assert_equal(rows.row(0).get_text(0), hash_token(token), "the row holds the token's hash")
        assert_equal(rows.row(0).get_text(1), "ann.lee@example.com", "the email is stored normalized")
        assert_equal(rows.row(0).get_int8(2), Int64(INVITE_PENDING))
        assert_equal(rows.row(0).get_int8(3), Int64(1))
        assert_equal(rows.row(0).get_int8(4), Int64(role.to_int()))
        assert_equal(rows.row(0).get_int8(5), T0 + INVITE_TTL_US)
        assert_equal(rows.row(0).get_int8(6), T0)

        var seen = store.preview_invite[Rt](reactor, token, T1)
        assert_true(seen.__bool__(), "a pending invite previews")
        _check_invite(seen.value(), INVITE_PENDING, Int64(1), role, token)
        assert_true(seen.value().is_pending())

        var won = store.redeem_invite[Rt](reactor, token, "ann.lee@example.com", T1)
        assert_true(won.__bool__(), "a redeem with the invite's email wins")
        _check_invite(won.value(), INVITE_REDEEMED, Int64(2), role, token)
        assert_false(won.value().is_pending())
        assert_equal(_state(store, reactor, 100), String(INVITE_REDEEMED) + "@2")


def test_token_is_stored_only_as_its_hash() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var entropy = Pinned(0)
    var token = _issue(store, reactor, entropy, 100, "ann@example.com")
    var p = List[DbValue]()
    p.append(DbValue.text(token))
    var holding = store.database().query[Rt](
        reactor,
        String("SELECT id FROM org_invite WHERE token_hash = ?1 OR email = ?1"),
        p^,
    )
    assert_equal(holding.__len__(), 0, "no column holds the plaintext")
    var stored = hash_token(token)
    assert_true(stored != token)
    assert_false(store.preview_invite[Rt](reactor, stored, T1).__bool__(), "the stored hash is no token")
    var body = String(token[byte=3 : token.byte_length()])
    assert_false(store.preview_invite[Rt](reactor, body, T1).__bool__(), "the body without oi_ is no token")
    assert_false(store.preview_invite[Rt](reactor, token.upper(), T1).__bool__(), "the token matches exactly")
    assert_false(store.preview_invite[Rt](reactor, "", T1).__bool__())
    assert_true(store.preview_invite[Rt](reactor, token, T1).__bool__())


def test_wrong_email_leaves_the_invite_usable() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var entropy = Pinned(0)
    var token = _issue(store, reactor, entropy, 100, "invited@team.example")
    assert_false(
        store.redeem_invite[Rt](reactor, token, "attacker@other.example", T1).__bool__(),
        "another email is refused",
    )
    assert_false(store.redeem_invite[Rt](reactor, token, "", T1).__bool__(), "an empty email is refused")
    assert_equal(_state(store, reactor, 100), _pending(1), "a refused redeem writes nothing")
    assert_true(store.preview_invite[Rt](reactor, token, T1).__bool__(), "the invite still previews")
    var won = store.redeem_invite[Rt](reactor, token, " Invited@TEAM.example\n", T1)
    assert_true(won.__bool__(), "the invitee redeems, whatever the case and the spaces")
    assert_equal(_state(store, reactor, 100), String(INVITE_REDEEMED) + "@2")


def test_second_redeem_refused() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var entropy = Pinned(0)
    var token = _issue(store, reactor, entropy, 100, "ann@example.com")
    assert_true(store.redeem_invite[Rt](reactor, token, "ann@example.com", T1).__bool__())
    assert_false(
        store.redeem_invite[Rt](reactor, token, "ann@example.com", T1).__bool__(),
        "a second redeem is refused",
    )
    assert_equal(_state(store, reactor, 100), String(INVITE_REDEEMED) + "@2", "and writes nothing")
    assert_false(store.preview_invite[Rt](reactor, token, T1).__bool__(), "a redeemed invite does not preview")


def test_expiry_at_seven_days() raises:
    assert_equal(INVITE_TTL_US, Int64(604_800_000_000), "7 days of microseconds")
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var entropy = Pinned(0)
    var token = _issue(store, reactor, entropy, 100, "ann@example.com")
    var expiry = T0 + INVITE_TTL_US
    assert_true(store.preview_invite[Rt](reactor, token, expiry - 1).__bool__(), "valid until the last microsecond")
    assert_false(store.preview_invite[Rt](reactor, token, expiry).__bool__(), "expired at 7 days")
    assert_false(store.preview_invite[Rt](reactor, token, expiry + 1).__bool__())
    assert_false(
        store.redeem_invite[Rt](reactor, token, "ann@example.com", expiry).__bool__(),
        "an expired invite cannot be redeemed",
    )
    assert_equal(_state(store, reactor, 100), _pending(1), "the refused redeem leaves it pending")


def test_revoke() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var entropy = Pinned(0)
    var token = _issue(store, reactor, entropy, 100, "ann@example.com")
    assert_false(store.revoke_invite[Rt](reactor, _id(2), _id(100)), "another organization cannot revoke it")
    assert_false(store.revoke_invite[Rt](reactor, _id(1), _id(999)), "an unknown id revokes nothing")
    assert_equal(_state(store, reactor, 100), _pending(1))
    assert_true(store.preview_invite[Rt](reactor, token, T1).__bool__())

    assert_true(store.revoke_invite[Rt](reactor, _id(1), _id(100)), "a pending invite is revoked")
    assert_equal(_state(store, reactor, 100), String(INVITE_REVOKED) + "@2")
    assert_false(store.preview_invite[Rt](reactor, token, T1).__bool__(), "a revoked invite does not preview")
    assert_false(
        store.redeem_invite[Rt](reactor, token, "ann@example.com", T1).__bool__(),
        "a revoked invite cannot be redeemed",
    )
    assert_false(store.revoke_invite[Rt](reactor, _id(1), _id(100)), "a second revoke changes nothing")
    assert_equal(_state(store, reactor, 100), String(INVITE_REVOKED) + "@2")

    var used = _issue(store, reactor, entropy, 101, "bo@example.com")
    _ = store.redeem_invite[Rt](reactor, used, "bo@example.com", T1)
    assert_false(store.revoke_invite[Rt](reactor, _id(1), _id(101)), "a redeemed invite is not revoked")
    assert_equal(_state(store, reactor, 101), String(INVITE_REDEEMED) + "@2")


def _issue_error(mut store: Store, mut reactor: Reactor[Rt.Sink], mut entropy: Pinned, n: Int, email: String) -> String:
    try:
        _ = _issue(store, reactor, entropy, n, email)
    except e:
        return String(e)
    return String(OK)


def test_issue_refusals() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var entropy = Pinned(0)
    assert_equal(_issue_error(store, reactor, entropy, 100, ""), String(ERR_INVITE_EMAIL_EMPTY))
    assert_equal(_issue_error(store, reactor, entropy, 100, " \t\r\n"), String(ERR_INVITE_EMAIL_EMPTY))
    assert_equal(_count(store, reactor), 0, "an invite with no email is not written")

    entropy.fail = True
    assert_equal(_issue_error(store, reactor, entropy, 100, "ann@example.com"), String(ENTROPY_FAILED))
    entropy.fail = False
    entropy.short = True
    assert_equal(
        _issue_error(store, reactor, entropy, 100, "ann@example.com"),
        "LoginTokenError: entropy returned 31 bytes, wanted 32",
    )
    entropy.short = False
    assert_equal(_count(store, reactor), 0, "a failed draw writes nothing")

    var token = _issue(store, reactor, entropy, 100, "ann@example.com")
    assert_equal(_issue_error(store, reactor, entropy, 100, "bo@example.com"), String(ERR_INVITE_EXISTS))
    assert_equal(_count(store, reactor), 1, "an id that exists is not written again")
    assert_equal(_rows(store, reactor, 100).row(0).get_text(1), "ann@example.com", "the first invite is unchanged")
    assert_true(store.redeem_invite[Rt](reactor, token, "ann@example.com", T1).__bool__())


def test_redeem_rolled_back_leaves_the_invite_pending() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var entropy = Pinned(0)
    var token = _issue(store, reactor, entropy, 100, "ann@example.com")
    store.database().begin[Rt](reactor)
    assert_true(store.redeem_invite[Rt](reactor, token, "ann@example.com", T1).__bool__())
    store.database().rollback[Rt](reactor)
    assert_equal(_state(store, reactor, 100), _pending(1), "the rollback leaves the invite pending")
    assert_true(store.redeem_invite[Rt](reactor, token, "ann@example.com", T1).__bool__(), "and it redeems again")


def _set(mut store: Store, mut reactor: Reactor[Rt.Sink], column: StaticString, value: Int) raises:
    var p = List[DbValue]()
    p.append(DbValue.int8(Int64(value)))
    _ = store.database().execute[Rt](reactor, "UPDATE org_invite SET " + String(column) + " = ?1", p^)


def _preview_error(mut store: Store, mut reactor: Reactor[Rt.Sink], token: String) -> String:
    try:
        _ = store.preview_invite[Rt](reactor, token, T1)
    except e:
        return String(e)
    return String(OK)


def _redeem_error(mut store: Store, mut reactor: Reactor[Rt.Sink], token: String) -> String:
    try:
        _ = store.redeem_invite[Rt](reactor, token, "ann@example.com", T1)
    except e:
        return String(e)
    return String(OK)


def test_unknown_stored_values_are_errors() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var entropy = Pinned(0)
    var token = _issue(store, reactor, entropy, 100, "ann@example.com")
    _set(store, reactor, "status", 7)
    assert_equal(_preview_error(store, reactor, token), String(ERR_UNKNOWN_INVITE_STATUS) + "7")
    assert_equal(_redeem_error(store, reactor, token), String(ERR_UNKNOWN_INVITE_STATUS) + "7")
    _set(store, reactor, "status", INVITE_PENDING)
    _set(store, reactor, "role_int", 9)
    assert_equal(_preview_error(store, reactor, token), String(ERR_UNKNOWN_ROLE) + "9")
    assert_equal(_redeem_error(store, reactor, token), String(ERR_UNKNOWN_ROLE) + "9")
    assert_equal(_state(store, reactor, 100), _pending(1), "nothing was redeemed")


def main() raises:
    test_invite_table_added_to_an_earlier_database()
    test_issue_and_redeem()
    test_token_is_stored_only_as_its_hash()
    test_wrong_email_leaves_the_invite_usable()
    test_second_redeem_refused()
    test_expiry_at_seven_days()
    test_revoke()
    test_issue_refusals()
    test_redeem_rolled_back_leaves_the_invite_pending()
    test_unknown_stored_values_are_errors()
    print("PASS directory test_invites_sqlite")
