# =============================================================================
# test_guard_races.mojo -- the last-admin guard, the email check and the
#   invite redeem when another call commits in the middle of one.
# =============================================================================
#
# One store on one SQLite connection never interleaves, so `RacingDb` plays
# the other call. It delegates every operation to a SqliteDatabase and, when
# armed, runs the other call's writes at a chosen point of the store's call:
# just before the store moves the organization's version (after the store
# counted the admins), just before its membership write, just before it
# inserts a user, or just before it marks an invite redeemed (after it read
# the invite pending). They run on the same connection, inside the store's open
# transaction; to model a transaction of another connection that has already
# committed, RacingDb applies them again after the store rolls back.
#
#   test_two_admins_demote_each_other_at_once
#       admins A and B; A is demoted while B's demotion commits: one is done,
#       the other answers LAST_ADMIN, and one admin is left
#   test_two_admins_leave_at_once
#       the same with both admins leaving
#   test_demote_while_the_other_admin_is_removed
#       A's demotion races B's removal: LAST_ADMIN, A stays admin
#   test_three_admins_race_two_demotions
#       with a third admin both demotions are done: the guard counts what the
#       other call committed and does not refuse on a stale count
#   test_conflict_after_every_attempt_loses
#       when the version moves before every attempt, the call answers
#       CONFLICT after GUARD_ATTEMPTS attempts and writes nothing, for a role
#       change and for a removal
#   test_membership_removed_between_count_and_write
#       the membership disappears after the version moved: the guarded write
#       matches nothing, the call starts again and answers NOT_MEMBER, for a
#       role change and for a removal
#   test_failed_write_rolls_back
#       a membership write that fails raises its error, and neither the
#       version nor the membership changed, for a role change and for a
#       removal
#   test_two_sign_ups_with_one_email
#       another user with the same email is inserted after the store's email
#       check: the UNIQUE column refuses the store's insert, one user remains
#   test_two_redeems_of_one_invite_at_once
#       another redeem commits after the store read the invite pending: the
#       store's redeem answers None, and the invite was redeemed once
#   test_revoke_lands_before_the_redeem
#       a revoke commits after the store read the invite pending: the redeem
#       answers None and the invite stays revoked
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime
from db import (
    Database,
    DbColVal,
    DbRow,
    DbRows,
    DbValue,
    Filter,
    Order,
    PodNameMinter,
    Uuid,
    from_hyphenated,
)
from db.blocking import db_blocking_query
from db_sqlite import SqliteDatabase
from login_tokens import TokenEntropy

from directory import (
    GUARD_ATTEMPTS,
    INVITE_REDEEMED,
    INVITE_REVOKED,
    INVITES,
    DirectoryStore,
    MEMBERSHIPS,
    MemberChange,
    ORGANIZATIONS,
    Role,
    TIER_TEAM,
    USERS,
    migrate,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime T0: Int64 = 1790000000000000
comptime T1: Int64 = 1790000000500000
comptime OK = "ok"
comptime FAILED_WRITE = "racing db: the membership write failed"


@fieldwise_init
struct Stmt(Copyable, Movable):
    """One statement of the other call."""

    var sql: String
    var params: List[DbValue]


struct RacingDb(Database, Movable, Deinitable):
    """SQLite, plus the other call's statements, run `times` times just
    before the store's write to `table`, and applied again after each of the
    store's rollbacks. `fail_table` makes the store's write to that table
    raise instead."""

    var inner: SqliteDatabase
    var table: String
    var times: Int
    var stmts: List[Stmt]
    var fail_table: String
    var pending: List[Stmt]

    def __init__(out self, var inner: SqliteDatabase):
        self.inner = inner^
        self.table = String()
        self.times = 0
        self.stmts = List[Stmt]()
        self.fail_table = String()
        self.pending = List[Stmt]()

    def arm(mut self, table: StaticString, times: Int, var stmts: List[Stmt]):
        self.table = String(table)
        self.times = times
        self.stmts = stmts^

    def fail_on(mut self, table: StaticString):
        self.fail_table = String(table)

    def _run[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], stmts: List[Stmt]) raises:
        for i in range(len(stmts)):
            _ = self.inner.execute[RT](reactor, stmts[i].sql, stmts[i].params.copy())

    def _before_write[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], table: String) raises:
        if self.fail_table.byte_length() > 0 and table == self.fail_table:
            raise Error(String(FAILED_WRITE))
        if self.times > 0 and table == self.table:
            self.times -= 1
            var stmts = self.stmts.copy()
            self._run[RT](reactor, stmts)
            for i in range(len(stmts)):
                self.pending.append(stmts[i].copy())

    def begin[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) raises:
        self.inner.begin[RT](reactor)

    def commit[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) raises:
        self.inner.commit[RT](reactor)
        self.pending = List[Stmt]()

    def rollback[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) raises:
        self.inner.rollback[RT](reactor)
        var committed = self.pending.copy()
        self.pending = List[Stmt]()
        self._run[RT](reactor, committed)

    def get_by_key[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], table: String, cols: List[String], key_col: String, key_val: DbValue
    ) raises -> Optional[DbRow]:
        return self.inner.get_by_key[RT](reactor, table, cols, key_col, key_val)

    def put[
        RT: Runtime,
    ](mut self, mut reactor: Reactor[RT.Sink], table: String, cols: List[String], vals: List[DbValue]) raises -> UInt64:
        return self.inner.put[RT](reactor, table, cols, vals)

    def delete_by_key[
        RT: Runtime,
    ](mut self, mut reactor: Reactor[RT.Sink], table: String, key_col: String, key_val: DbValue) raises -> UInt64:
        return self.inner.delete_by_key[RT](reactor, table, key_col, key_val)

    def query_rows[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        cols: List[String],
        filter: Filter,
        order: List[Order],
        limit: Optional[UInt32],
    ) raises -> DbRows:
        return self.inner.query_rows[RT](reactor, table, cols, filter, order, limit)

    def query_rows_locked[
        RT: Runtime,
    ](
        mut self, mut reactor: Reactor[RT.Sink], table: String, cols: List[String], filter: Filter, order: List[Order]
    ) raises -> DbRows:
        return self.inner.query_rows_locked[RT](reactor, table, cols, filter, order)

    def conditional_update[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        `guard`: Filter,
        updates: List[DbColVal],
        coalesce: Bool,
        bump_version_col: Optional[String],
        now_cols: List[String],
    ) raises -> UInt64:
        self._before_write[RT](reactor, table)
        return self.inner.conditional_update[RT](reactor, table, `guard`, updates, coalesce, bump_version_col, now_cols)

    def delete_where[
        RT: Runtime,
    ](mut self, mut reactor: Reactor[RT.Sink], table: String, filter: Filter) raises -> UInt64:
        self._before_write[RT](reactor, table)
        return self.inner.delete_where[RT](reactor, table, filter)

    def create_if_absent[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        unique_col: String,
        unique_val: DbValue,
        cols: List[String],
        vals: List[DbValue],
    ) raises -> Bool:
        self._before_write[RT](reactor, table)
        return self.inner.create_if_absent[RT](reactor, table, unique_col, unique_val, cols, vals)

    def create_if_absent_composite[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        conflict_cols: List[String],
        cols: List[String],
        vals: List[DbValue],
    ) raises -> Bool:
        return self.inner.create_if_absent_composite[RT](reactor, table, conflict_cols, cols, vals)

    def claim_rows[
        RT: Runtime,
    ](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        n: Int,
        filter: Filter,
        order: List[Order],
        phase_col: String,
        from_phase: String,
        to_phase: String,
        extra: List[DbColVal],
        per_row_mint: PodNameMinter,
        bump_version_col: Optional[String],
        now_cols: List[String],
    ) raises -> DbRows:
        return self.inner.claim_rows[RT](
            reactor,
            table,
            n,
            filter,
            order,
            phase_col,
            from_phase,
            to_phase,
            extra,
            per_row_mint,
            bump_version_col,
            now_cols,
        )


comptime Store = DirectoryStore[RacingDb]

comptime ORG = "019a0000-0000-7000-8000-000000000001"
comptime A = "019a0000-0000-7000-8000-00000000000a"
comptime B = "019a0000-0000-7000-8000-00000000000b"
comptime C = "019a0000-0000-7000-8000-00000000000c"
comptime D = "019a0000-0000-7000-8000-00000000000d"


def _rt() raises -> Rt:
    return Rt.new(NoopSink(_placeholder=UInt8(0)))


def _u(s: StaticString) raises -> Uuid:
    return from_hyphenated(String(s))


def _uuid(s: StaticString) raises -> DbValue:
    return DbValue.uuid(_u(s).bytes())


def _store(admins: List[String], others: List[String]) raises -> Store:
    """An organization ORG whose `admins` are admins and `others`
    developers."""
    var rt = _rt()
    ref reactor = rt.reactor()
    var db = migrate[Rt, SqliteDatabase](SqliteDatabase(String(":memory:")), reactor)
    var store = Store(RacingDb(db^))
    _ = store.create_org[Rt](reactor, _u(ORG), "Acme", "acme", TIER_TEAM, Optional[Uuid](), T0)
    for i in range(len(admins)):
        _ = store.add_member[Rt](reactor, _u(ORG), from_hyphenated(admins[i]), Role.admin(), T0)
    for i in range(len(others)):
        _ = store.add_member[Rt](reactor, _u(ORG), from_hyphenated(others[i]), Role.developer(), T0)
    return store^


def _ids(*items: StaticString) -> List[String]:
    var out = List[String]()
    for s in items:
        out.append(String(s))
    return out^


def _bump() raises -> Stmt:
    """The other call's version move."""
    var p = List[DbValue]()
    p.append(_uuid(ORG))
    return Stmt(String("UPDATE organization SET version = version + 1 WHERE id = ?1"), p^)


def _demote(user: StaticString) raises -> Stmt:
    var p = List[DbValue]()
    p.append(_uuid(ORG))
    p.append(_uuid(user))
    return Stmt(String("UPDATE org_membership SET role_int = 1 WHERE org = ?1 AND user_id = ?2"), p^)


def _remove(user: StaticString) raises -> Stmt:
    var p = List[DbValue]()
    p.append(_uuid(ORG))
    p.append(_uuid(user))
    return Stmt(String("DELETE FROM org_membership WHERE org = ?1 AND user_id = ?2"), p^)


def _other_call(var first: Stmt, var second: Stmt) -> List[Stmt]:
    """A whole guarded call of the other side: its version move, then its
    membership write."""
    var out = List[Stmt]()
    out.append(first^)
    out.append(second^)
    return out^


def _members(mut store: Store, mut reactor: Reactor[Rt.Sink]) raises -> String:
    var ms = store.members_of[Rt](reactor, _u(ORG))
    var out = String()
    for i in range(len(ms)):
        if i > 0:
            out += ","
        out += _letter(ms[i].user_id) + "=" + ms[i].role.name()
    return out^


def _letter(id: Uuid) raises -> String:
    """`a` to `d` for the users A to D."""
    if id == _u(A):
        return String("a")
    if id == _u(B):
        return String("b")
    if id == _u(C):
        return String("c")
    return String("d")


def _version(mut store: Store, mut reactor: Reactor[Rt.Sink]) raises -> Int64:
    return store.get_org[Rt](reactor, _u(ORG)).value().version


def test_two_admins_demote_each_other_at_once() raises:
    var store = _store(_ids(A, B), _ids())
    var rt = _rt()
    ref reactor = rt.reactor()
    store.database().arm(ORGANIZATIONS, 1, _other_call(_bump(), _demote(B)))
    var got = store.change_role[Rt](reactor, _u(ORG), _u(A), Role.developer(), T1)
    assert_equal(got.name(), "last_admin", "B's demotion committed first, so A is the last admin")
    assert_equal(_members(store, reactor), "a=admin,b=developer")
    assert_equal(_version(store, reactor), Int64(2), "only the other call moved the version")


def test_two_admins_leave_at_once() raises:
    var store = _store(_ids(A, B), _ids())
    var rt = _rt()
    ref reactor = rt.reactor()
    store.database().arm(ORGANIZATIONS, 1, _other_call(_bump(), _remove(B)))
    var got = store.remove_member[Rt](reactor, _u(ORG), _u(A))
    assert_equal(got.name(), "last_admin")
    assert_equal(_members(store, reactor), "a=admin")


def test_demote_while_the_other_admin_is_removed() raises:
    var store = _store(_ids(A, B), _ids(D))
    var rt = _rt()
    ref reactor = rt.reactor()
    store.database().arm(ORGANIZATIONS, 1, _other_call(_bump(), _remove(B)))
    var got = store.change_role[Rt](reactor, _u(ORG), _u(A), Role.viewer(), T1)
    assert_equal(got.name(), "last_admin")
    assert_equal(_members(store, reactor), "a=admin,d=developer")


def test_three_admins_race_two_demotions() raises:
    var store = _store(_ids(A, B, C), _ids())
    var rt = _rt()
    ref reactor = rt.reactor()
    store.database().arm(ORGANIZATIONS, 1, _other_call(_bump(), _demote(B)))
    var got = store.change_role[Rt](reactor, _u(ORG), _u(A), Role.developer(), T1)
    assert_equal(got.name(), "done", "C is still an admin")
    assert_equal(_members(store, reactor), "a=developer,b=developer,c=admin")
    assert_equal(_version(store, reactor), Int64(3), "each call moved the version once")


def test_conflict_after_every_attempt_loses() raises:
    var store = _store(_ids(A, B), _ids(D))
    var rt = _rt()
    ref reactor = rt.reactor()
    var bump = List[Stmt]()
    bump.append(_bump())
    store.database().arm(ORGANIZATIONS, GUARD_ATTEMPTS, bump.copy())
    var got = store.change_role[Rt](reactor, _u(ORG), _u(D), Role.viewer(), T1)
    assert_equal(got.name(), "conflict")
    assert_equal(_members(store, reactor), "a=admin,b=admin,d=developer", "nothing was written")
    assert_equal(_version(store, reactor), Int64(1 + GUARD_ATTEMPTS), "only the other calls moved it")

    store.database().arm(ORGANIZATIONS, GUARD_ATTEMPTS, bump^)
    got = store.remove_member[Rt](reactor, _u(ORG), _u(D))
    assert_equal(got.name(), "conflict")
    assert_equal(_members(store, reactor), "a=admin,b=admin,d=developer")

    # One attempt fewer than the limit: the last attempt wins.
    var once = List[Stmt]()
    once.append(_bump())
    store.database().arm(ORGANIZATIONS, GUARD_ATTEMPTS - 1, once^)
    got = store.remove_member[Rt](reactor, _u(ORG), _u(D))
    assert_equal(got.name(), "done")
    assert_equal(_members(store, reactor), "a=admin,b=admin")


def test_membership_removed_between_count_and_write() raises:
    var store = _store(_ids(A), _ids(D))
    var rt = _rt()
    ref reactor = rt.reactor()
    var gone = List[Stmt]()
    gone.append(_remove(D))
    store.database().arm(MEMBERSHIPS, 1, gone.copy())
    var got = store.change_role[Rt](reactor, _u(ORG), _u(D), Role.viewer(), T1)
    assert_equal(got.name(), "not_member", "the guarded write matched nothing; the retry finds no member")
    assert_equal(_members(store, reactor), "a=admin")
    assert_equal(_version(store, reactor), Int64(1), "the rolled-back attempt left the version")

    _ = store.add_member[Rt](reactor, _u(ORG), _u(D), Role.developer(), T1)
    store.database().arm(MEMBERSHIPS, 1, gone^)
    got = store.remove_member[Rt](reactor, _u(ORG), _u(D))
    assert_equal(got.name(), "not_member")
    assert_equal(_members(store, reactor), "a=admin")


def test_failed_write_rolls_back() raises:
    var store = _store(_ids(A, B), _ids(D))
    var rt = _rt()
    ref reactor = rt.reactor()
    store.database().fail_on(MEMBERSHIPS)
    var got = String(OK)
    try:
        _ = store.change_role[Rt](reactor, _u(ORG), _u(D), Role.viewer(), T1)
    except e:
        got = String(e)
    assert_equal(got, String(FAILED_WRITE))
    got = String(OK)
    try:
        _ = store.remove_member[Rt](reactor, _u(ORG), _u(B))
    except e:
        got = String(e)
    assert_equal(got, String(FAILED_WRITE))
    assert_equal(_version(store, reactor), Int64(1), "the version move was rolled back")
    assert_equal(_members(store, reactor), "a=admin,b=admin,d=developer")


def test_two_sign_ups_with_one_email() raises:
    var store = _store(_ids(), _ids())
    var rt = _rt()
    ref reactor = rt.reactor()
    var p = List[DbValue]()
    p.append(_uuid(B))
    var other = List[Stmt]()
    other.append(
        Stmt(
            String(
                "INSERT INTO user_account (id, email, display_name, created_at, updated_at, version)"
                " VALUES (?1, 'same@example.com', 'First', 0, 0, 1)"
            ),
            p^,
        )
    )
    store.database().arm(USERS, 1, other^)
    var got = String(OK)
    try:
        _ = store.create_user[Rt](reactor, _u(A), "same@example.com", "Second", T1)
    except e:
        got = String(e)
    assert_true(got != String(OK), "the UNIQUE email column refuses the second insert")
    assert_false(store.get_user[Rt](reactor, _u(A)).__bool__())
    assert_equal(store.get_user_by_email[Rt](reactor, "same@example.com").value().display_name, "First")


struct Counting(TokenEntropy):
    """Bytes 0, 1, 2, ... on every draw."""

    def __init__(out self):
        pass

    def draw(mut self, count: Int) raises -> List[UInt8]:
        var out = List[UInt8]()
        for i in range(count):
            out.append(UInt8(i % 256))
        return out^


def _invite_state(mut store: Store) raises -> String:
    """`<status>@<version>` of the invite D."""
    var p = List[DbValue]()
    p.append(_uuid(D))
    var rows = db_blocking_query(
        store.database().inner, String("SELECT status, version FROM org_invite WHERE id = ?1"), p^
    )
    return String(rows.row(0).get_int8(0)) + "@" + String(rows.row(0).get_int8(1))


def _race_redeem(status: Int) raises -> String:
    """Invite D to ORG for A, redeemed by the store while another call moves
    it to `status` and its version by one: what the store's redeem answered
    (`won` or `none`), then the invite's state."""
    var store = _store(_ids(B), List[String]())
    var rt = _rt()
    ref reactor = rt.reactor()
    var entropy = Counting()
    var token = store.issue_invite[Rt](
        reactor, entropy, _u(D), _u(ORG), "a@example.com", Role.developer(), _u(B), T0
    ).as_str()
    var p = List[DbValue]()
    p.append(DbValue.int8(Int64(status)))
    p.append(_uuid(D))
    var other = List[Stmt]()
    other.append(Stmt(String("UPDATE org_invite SET status = ?1, version = version + 1 WHERE id = ?2"), p^))
    store.database().arm(INVITES, 1, other^)
    var got = store.redeem_invite[Rt](reactor, token, "a@example.com", T1)
    var answer = String("won") if got else String("none")
    return answer + " " + _invite_state(store)


def test_two_redeems_of_one_invite_at_once() raises:
    assert_equal(
        _race_redeem(INVITE_REDEEMED),
        "none " + String(INVITE_REDEEMED) + "@2",
        "the redeem that lost answers None; the invite was redeemed once",
    )


def test_revoke_lands_before_the_redeem() raises:
    assert_equal(
        _race_redeem(INVITE_REVOKED),
        "none " + String(INVITE_REVOKED) + "@2",
        "a redeem after a revoke answers None; the invite stays revoked",
    )


def main() raises:
    test_two_admins_demote_each_other_at_once()
    test_two_admins_leave_at_once()
    test_demote_while_the_other_admin_is_removed()
    test_three_admins_race_two_demotions()
    test_conflict_after_every_attempt_loses()
    test_membership_removed_between_count_and_write()
    test_failed_write_rolls_back()
    test_two_sign_ups_with_one_email()
    test_two_redeems_of_one_invite_at_once()
    test_revoke_lands_before_the_redeem()
    print("PASS directory test_guard_races")
