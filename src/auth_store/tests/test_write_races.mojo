# =============================================================================
# test_write_races.mojo -- the second factor, elevation and session policy
#   stores when another call writes between a store's read and its write.
# =============================================================================
#
# One store on one SQLite connection never interleaves, so `RacingDb` plays
# the other call: it delegates every operation to a SqliteDatabase and, when
# armed, runs the other call's statements once, just before the store's next
# write to the armed table (a conditional update or an insert-if-absent).
#
#   test_two_uses_of_one_recovery_code
#       another call uses the same recovery code after the store read the
#       factor: the store raises ERR_SECOND_FACTOR_CONFLICT, and the code was
#       used once (the other call's write stands, the version moved once)
#   test_factor_writes_overtaken
#       confirm, disable and an enrolment over a pending factor each raise
#       ERR_SECOND_FACTOR_CONFLICT when another call moved the version first,
#       and leave the other call's write in place
#   test_two_first_enrolments_at_once
#       another call enrols the same (user, organization) after the store read
#       none: the store raises ERR_SECOND_FACTOR_CONFLICT and the other call's
#       secret stays
#   test_elevation_writes_overtaken
#       a first elevation racing another, an elevation over an existing one,
#       and a revoke each raise ERR_ELEVATION_CONFLICT when another call wrote
#       first, and leave the other call's write in place
#   test_session_policy_writes_overtaken
#       a first set racing another, and a set over a stored policy, each raise
#       ERR_SESSION_POLICY_CONFLICT when another call wrote first, and leave
#       the other call's write in place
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
from db_sqlite import SqliteDatabase
from totp import recovery_code_consume, recovery_codes_from_bytes, recovery_hashes_json

from auth_store import (
    ELEVATIONS,
    ERR_ELEVATION_CONFLICT,
    ERR_SECOND_FACTOR_CONFLICT,
    ERR_SESSION_POLICY_CONFLICT,
    ElevationStore,
    SECOND_FACTORS,
    SESSION_POLICIES,
    SecondFactorStore,
    SessionPolicyStore,
    migrate,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime OK = "ok"
comptime T0: Int64 = 1790000000000000
comptime T1: Int64 = 1790000060000000
comptime HOUR_US: Int64 = 3600 * 1_000_000
comptime SECRET_A = "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"
comptime SECRET_B = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"


@fieldwise_init
struct Stmt(Copyable, Movable):
    """One statement of the other call."""

    var sql: String
    var params: List[DbValue]


struct RacingDb(Database, Deinitable, Movable):
    """SQLite, plus the other call's statements, run once just before the
    store's next write to `table`."""

    var inner: SqliteDatabase
    var table: String
    var stmts: List[Stmt]

    def __init__(out self, var inner: SqliteDatabase):
        self.inner = inner^
        self.table = String()
        self.stmts = List[Stmt]()

    def arm(mut self, table: StaticString, var stmts: List[Stmt]):
        self.table = String(table)
        self.stmts = stmts^

    def _before_write[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], table: String) raises:
        if self.table.byte_length() > 0 and table == self.table:
            self.table = String()
            var stmts = self.stmts.copy()
            for i in range(len(stmts)):
                _ = self.inner.execute[RT](reactor, stmts[i].sql, stmts[i].params.copy())

    def begin[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) raises:
        self.inner.begin[RT](reactor)

    def commit[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) raises:
        self.inner.commit[RT](reactor)

    def rollback[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) raises:
        self.inner.rollback[RT](reactor)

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
        self._before_write[RT](reactor, table)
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


def _rt() raises -> Rt:
    return Rt.new(NoopSink(_placeholder=UInt8(0)))


def _id(n: Int) raises -> Uuid:
    """A fixed UUID whose last group ends in the decimal digits of `n`."""
    var tail = String(n)
    while tail.byte_length() < 12:
        tail = "0" + tail.copy()
    return from_hyphenated("019a0000-0000-7000-8000-" + tail)


def _uuid(n: Int) raises -> DbValue:
    return DbValue.uuid(_id(n).bytes())


def _racing() raises -> RacingDb:
    var rt = _rt()
    ref reactor = rt.reactor()
    return RacingDb(migrate[Rt, SqliteDatabase](SqliteDatabase(String(":memory:")), reactor))


def _codes() raises -> List[String]:
    var bytes = List[UInt8]()
    for i in range(100):
        bytes.append(UInt8(i))
    return recovery_codes_from_bytes(Span(bytes))


def _one(var stmt: Stmt) -> List[Stmt]:
    var out = List[Stmt]()
    out.append(stmt^)
    return out^


def _factor_write(sql: StaticString, user: Int, org: Int, value: DbValue) raises -> Stmt:
    """`sql` with ?1 the value, ?2 the user and ?3 the organization."""
    var p = List[DbValue]()
    p.append(value.copy())
    p.append(_uuid(user))
    p.append(_uuid(org))
    return Stmt(String(sql), p^)


def _bump_factor(user: Int, org: Int) raises -> Stmt:
    return _factor_write(
        "UPDATE user_2fa SET enabled = ?1, version = version + 1 WHERE user_id = ?2 AND org = ?3",
        user,
        org,
        DbValue.int8(Int64(1)),
    )


def _raised_factor(
    mut store: SecondFactorStore[RacingDb], mut reactor: Reactor[Rt.Sink], which: Int
) raises -> String:
    """What a confirm (0), a disable (1) or an enrolment (2) of `_id(10)` in
    `_id(20)` raised; `ok` when it wrote."""
    try:
        if which == 0:
            _ = store.confirm[Rt](reactor, _id(10), _id(20), T1)
        elif which == 1:
            _ = store.disable[Rt](reactor, _id(10), _id(20))
        else:
            _ = store.enrol[Rt](reactor, _id(10), _id(20), String(SECRET_B), recovery_hashes_json(_codes()), T1)
    except e:
        return String(e)
    return String(OK)


def test_two_uses_of_one_recovery_code() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var store = SecondFactorStore[RacingDb](_racing())
    var codes = _codes()
    var stored = recovery_hashes_json(codes)
    _ = store.enrol[Rt](reactor, _id(10), _id(20), String(SECRET_A), stored, T0)
    _ = store.confirm[Rt](reactor, _id(10), _id(20), T0)
    var after_other = String(recovery_code_consume(stored, codes[0]).value())
    store.database().arm(
        SECOND_FACTORS,
        _one(
            _factor_write(
                "UPDATE user_2fa SET recovery_hashes = ?1, version = version + 1 WHERE user_id = ?2 AND org = ?3",
                10,
                20,
                DbValue.text(after_other),
            )
        ),
    )
    var raised = String(OK)
    try:
        _ = store.consume_recovery[Rt](reactor, _id(10), _id(20), codes[0])
    except e:
        raised = String(e)
    assert_equal(raised, String(ERR_SECOND_FACTOR_CONFLICT), "the second use of the code is not accepted")
    var f = store.get[Rt](reactor, _id(10), _id(20)).value().copy()
    assert_equal(f.recovery_hashes, after_other, "the code was used once")
    assert_equal(f.version, Int64(3), "one write moved the version")
    assert_false(store.consume_recovery[Rt](reactor, _id(10), _id(20), codes[0]), "and it is refused after")


def test_factor_writes_overtaken() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var store = SecondFactorStore[RacingDb](_racing())
    _ = store.enrol[Rt](reactor, _id(10), _id(20), String(SECRET_A), recovery_hashes_json(_codes()), T0)
    for which in range(3):
        var before = store.get[Rt](reactor, _id(10), _id(20)).value().version
        # The other call disables, so an enrolment over it would otherwise be
        # allowed: its refusal is the conflict, not the enabled factor.
        store.database().arm(
            SECOND_FACTORS,
            _one(
                _factor_write(
                    "UPDATE user_2fa SET enabled = ?1, version = version + 1 WHERE user_id = ?2 AND org = ?3",
                    10,
                    20,
                    DbValue.int8(Int64(0)),
                )
            ),
        )
        assert_equal(_raised_factor(store, reactor, which), String(ERR_SECOND_FACTOR_CONFLICT))
        var f = store.get[Rt](reactor, _id(10), _id(20)).value().copy()
        assert_equal(f.version, before + 1, "only the other call's write moved the version")
        assert_equal(f.secret_b32, SECRET_A, "the overtaken write changed nothing")
        assert_false(f.is_enabled())


def test_two_first_enrolments_at_once() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var store = SecondFactorStore[RacingDb](_racing())
    var p = List[DbValue]()
    p.append(_uuid(10))
    p.append(_uuid(20))
    p.append(DbValue.text(String(SECRET_A)))
    store.database().arm(
        SECOND_FACTORS,
        _one(
            Stmt(
                String(
                    "INSERT INTO user_2fa (user_id, org, secret_b32, enabled, recovery_hashes, created_at,"
                    " confirmed_at, version) VALUES (?1, ?2, ?3, 0, '[]', 0, 0, 1)"
                ),
                p^,
            )
        ),
    )
    assert_equal(_raised_factor(store, reactor, 2), String(ERR_SECOND_FACTOR_CONFLICT))
    var f = store.get[Rt](reactor, _id(10), _id(20)).value().copy()
    assert_equal(f.secret_b32, SECRET_A, "the other call's enrolment stands")
    assert_equal(f.version, Int64(1))


def _elevation_stmt(sql: StaticString) raises -> Stmt:
    """`sql` with ?1 session `_id(1)` and ?2 organization `_id(20)`."""
    var p = List[DbValue]()
    p.append(_uuid(1))
    p.append(_uuid(20))
    return Stmt(String(sql), p^)


def _raised_elevation(
    mut store: ElevationStore[RacingDb], mut reactor: Reactor[Rt.Sink], revoke: Bool
) raises -> String:
    try:
        if revoke:
            _ = store.revoke[Rt](reactor, _id(1), _id(20))
        else:
            _ = store.elevate[Rt](reactor, _id(1), _id(20), T1, HOUR_US)
    except e:
        return String(e)
    return String(OK)


def test_elevation_writes_overtaken() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var store = ElevationStore[RacingDb](_racing())
    store.database().arm(
        ELEVATIONS,
        _one(
            _elevation_stmt(
                "INSERT INTO session_org_elevation (session_id, org, elevated_at, expires_at, version)"
                " VALUES (?1, ?2, 5, 7, 1)"
            )
        ),
    )
    assert_equal(_raised_elevation(store, reactor, False), String(ERR_ELEVATION_CONFLICT), "two first entries")
    var e = store.get[Rt](reactor, _id(1), _id(20)).value().copy()
    assert_equal(e.expires_at, Int64(7), "the other call's elevation stands")
    for step in range(2):
        var revoke = step == 1
        var before = store.get[Rt](reactor, _id(1), _id(20)).value().version
        store.database().arm(
            ELEVATIONS,
            _one(
                _elevation_stmt(
                    "UPDATE session_org_elevation SET expires_at = 9, version = version + 1"
                    " WHERE session_id = ?1 AND org = ?2"
                )
            ),
        )
        assert_equal(_raised_elevation(store, reactor, revoke), String(ERR_ELEVATION_CONFLICT))
        var after = store.get[Rt](reactor, _id(1), _id(20)).value().copy()
        assert_equal(after.expires_at, Int64(9), "the other call's write stands")
        assert_equal(after.version, before + 1)


def _raised_policy(mut store: SessionPolicyStore[RacingDb], mut reactor: Reactor[Rt.Sink]) raises -> String:
    try:
        _ = store.set[Rt](reactor, _id(20), Optional[Int64](60), Optional[Int64](), Optional[Bool](True), T1)
    except e:
        return String(e)
    return String(OK)


def test_session_policy_writes_overtaken() raises:
    var rt = _rt()
    ref reactor = rt.reactor()
    var store = SessionPolicyStore[RacingDb](_racing())
    var p = List[DbValue]()
    p.append(_uuid(20))
    store.database().arm(
        SESSION_POLICIES,
        _one(
            Stmt(
                String(
                    "INSERT INTO org_session_policy (org, idle_timeout_s, absolute_timeout_s, enforce_2fa,"
                    " updated_at, version) VALUES (?1, 900, 0, 0, 5, 1)"
                ),
                p^,
            )
        ),
    )
    assert_equal(_raised_policy(store, reactor), String(ERR_SESSION_POLICY_CONFLICT), "two first sets")
    var first = store.get[Rt](reactor, _id(20))
    assert_equal(first.idle_timeout_s, Int64(900), "the other call's policy stands")
    assert_false(first.enforce_2fa)
    var q = List[DbValue]()
    q.append(_uuid(20))
    store.database().arm(
        SESSION_POLICIES,
        _one(
            Stmt(
                String(
                    "UPDATE org_session_policy SET absolute_timeout_s = 30, version = version + 1"
                    " WHERE org = ?1"
                ),
                q^,
            )
        ),
    )
    assert_equal(_raised_policy(store, reactor), String(ERR_SESSION_POLICY_CONFLICT), "a set over a stored policy")
    var after = store.get[Rt](reactor, _id(20))
    assert_equal(after.idle_timeout_s, Int64(900), "the overtaken set changed nothing")
    assert_equal(after.absolute_timeout_s, Int64(30), "the other call's write stands")
    assert_false(after.enforce_2fa)
    assert_equal(after.version, Int64(2))
    assert_true(_raised_policy(store, reactor) == String(OK), "unarmed, the same set is stored")


def main() raises:
    test_two_uses_of_one_recovery_code()
    test_factor_writes_overtaken()
    test_two_first_enrolments_at_once()
    test_elevation_writes_overtaken()
    test_session_policy_writes_overtaken()
    print("PASS auth_store test_write_races")
