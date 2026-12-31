# =============================================================================
# test_races.mojo -- the store when another call commits between its read and
#   its write, and when a write fails.
# =============================================================================
#
# One store on one SQLite connection never interleaves, so `RacingDb` plays
# the other call. It delegates every operation to a SqliteDatabase and, when
# armed, runs the other call's statements just before the store's guarded
# update of a chosen table. They run on the same connection, inside the
# store's open transaction when it has one; to model another connection's
# transaction that has already committed, RacingDb applies them again after
# the store rolls back. It can also make the store's update or insert into a
# table raise, or its commit, or make its update of a table match nothing.
#
#   test_two_polls_redeem_once
#       another poll redeems the request after the store read it authorized:
#       the store's poll answers expired_token with no tokens, and only the
#       other poll's refresh token is stored
#   test_approve_while_a_deny_commits
#       a deny commits after the approve read the request pending: the
#       approve answers conflict (409) and the request stays denied
#   test_deny_while_an_approve_commits
#       the converse: the deny answers conflict and the request stays
#       authorized by the other approver
#   test_two_approves_at_once
#       another user's approve commits first: the store's approve answers
#       unchanged and the request keeps the first approver and key
#   test_request_removed_before_the_decision
#       the request is deleted after it was read: the approve answers
#       unknown_code
#   test_decision_write_that_matches_nothing
#       an update that reports no row while the request still reads pending
#       answers conflict for an approve and for a deny, and nothing changes
#   test_refresh_token_used_between_read_and_write
#       another refresh uses the token after the store read it unused: the
#       store's refresh answers reused, the family is revoked, and the store
#       stored no new token
#   test_failed_insert_rolls_back_the_redeem
#       the refresh token insert of the redeem fails: the poll raises, the
#       request stays unredeemed, and the next poll issues the tokens
#   test_failed_insert_rolls_back_the_refresh
#       the new token's insert fails: the refresh raises, the old token stays
#       unused, and the next refresh with it succeeds
#   test_failed_write_or_commit_rolls_back_the_redeem
#       the redeem's guarded update raises, and then its commit raises: each
#       time the poll raises that error and the request stays unredeemed with
#       no refresh token; the next poll issues the tokens
#   test_failed_write_or_commit_rolls_back_the_refresh
#       the refresh's guarded update raises, and then its commit raises:
#       each time the refresh raises, the token stays unused and only it is
#       stored; the next refresh with it succeeds
#   test_failed_poll_stamp_is_ignored
#       the poll's stamp fails: the poll still answers authorization_pending
#       and the last poll stays where it was
# =============================================================================

from std.testing import assert_equal, assert_false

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
from login_tokens import TokenEntropy, hash_token

from device_login import (
    DEVICE_REQUESTS,
    REFRESH_TOKENS,
    DeviceAuthorization,
    DeviceLoginStore,
    migrate,
)

comptime Rt = BlockingRuntime[NoopSink]
comptime S: Int64 = 1_000_000
comptime T0: Int64 = 1790000000000000
comptime TA: Int64 = T0 + 10 * S
comptime TP: Int64 = T0 + 20 * S
comptime OK = "ok"
comptime FAILED_WRITE = "racing db: the write failed"


@fieldwise_init
struct Stmt(Copyable, Movable):
    """One statement of the other call."""

    var sql: String
    var params: List[DbValue]


struct RacingDb(Database, Movable, Deinitable):
    """SQLite, plus the other call's statements, run once just before the
    store's guarded update of `table`, and applied again after the store
    rolls back. `fail_update` and `fail_put` make the store's update of, or
    insert into, that table raise, and `fail_commit` its commit; `miss`
    makes its update of that table match nothing."""

    var inner: SqliteDatabase
    var table: String
    var armed: Bool
    var stmts: List[Stmt]
    var pending: List[Stmt]
    var fail_update: String
    var fail_put: String
    var fail_commit: Bool
    var miss: String

    def __init__(out self, var inner: SqliteDatabase):
        self.inner = inner^
        self.table = String()
        self.armed = False
        self.stmts = List[Stmt]()
        self.pending = List[Stmt]()
        self.fail_update = String()
        self.fail_put = String()
        self.fail_commit = False
        self.miss = String()

    def arm(mut self, table: StaticString, var stmts: List[Stmt]):
        self.table = String(table)
        self.armed = True
        self.stmts = stmts^

    def disarm(mut self):
        self.armed = False
        self.fail_update = String()
        self.fail_put = String()
        self.fail_commit = False
        self.miss = String()

    def _run[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], stmts: List[Stmt]) raises:
        for i in range(len(stmts)):
            _ = self.inner.execute[RT](reactor, stmts[i].sql, stmts[i].params.copy())

    def begin[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) raises:
        self.inner.begin[RT](reactor)

    def commit[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) raises:
        if self.fail_commit:
            raise Error(String(FAILED_WRITE))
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
        if self.fail_put.byte_length() > 0 and table == self.fail_put:
            raise Error(String(FAILED_WRITE))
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
        if self.fail_update.byte_length() > 0 and table == self.fail_update:
            raise Error(String(FAILED_WRITE))
        if self.miss.byte_length() > 0 and table == self.miss:
            return UInt64(0)
        if self.armed and table == self.table:
            self.armed = False
            var stmts = self.stmts.copy()
            self._run[RT](reactor, stmts)
            for i in range(len(stmts)):
                self.pending.append(stmts[i].copy())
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


comptime Store = DeviceLoginStore[RacingDb]


struct Script(TokenEntropy):
    """Draws of more than one byte start with the draw's number; one-byte
    draws take 0, 1, ..., 247 and round again."""

    var draws: Int
    var counter: Int

    def __init__(out self):
        self.draws = 0
        self.counter = 0

    def draw(mut self, count: Int) raises -> List[UInt8]:
        var out = List[UInt8]()
        if count == 1:
            out.append(UInt8(self.counter % 248))
            self.counter += 1
            return out^
        self.draws += 1
        out.append(UInt8(self.draws % 256))
        out.append(UInt8(self.draws // 256))
        for i in range(2, count):
            out.append(UInt8((self.draws + i) % 256))
        return out^


def _rt() raises -> Rt:
    return Rt.new(NoopSink(_placeholder=UInt8(0)))


def _id(n: Int) raises -> Uuid:
    var tail = String(n)
    while tail.byte_length() < 12:
        tail = "0" + tail.copy()
    return from_hyphenated("019a0000-0000-7000-8000-" + tail)


def _store() raises -> Store:
    var rt = _rt()
    ref reactor = rt.reactor()
    return Store(RacingDb(migrate[Rt, SqliteDatabase](SqliteDatabase(String(":memory:")), reactor)))


def _auth(mut store: Store, mut reactor: Reactor[Rt.Sink], mut e: Script) raises -> DeviceAuthorization:
    return store.authorize[Rt](reactor, e, _id(1), "", "device-1", T0)


def _stmt(sql: StaticString, *uuids: Int) raises -> List[Stmt]:
    """One statement whose parameters ?1, ?2, ... are `_id` of `uuids`."""
    var params = List[DbValue]()
    for n in uuids:
        params.append(DbValue.uuid(_id(n).bytes()))
    var out = List[Stmt]()
    out.append(Stmt(sql=String(sql), params=params^))
    return out^


def _state(mut store: Store, mut reactor: Reactor[Rt.Sink]) raises -> String:
    """`<status>/<approver n or none>/<redeemed_at - T0 or 0>` of device 1."""
    var got = store.get_request[Rt](reactor, _id(1))
    if not got:
        return String("none")
    ref r = got.value()
    var approver = String("none")
    if r.approver_user_id:
        approver = String("other")
        for n in [100, 200]:
            if r.approver_user_id.value().to_hyphenated() == _id(n).to_hyphenated():
                approver = String(n)
    var redeemed = r.redeemed_at - T0 if r.redeemed_at != 0 else Int64(0)
    return r.status_name() + "/" + approver + "/" + String(redeemed)


def _one(col: StaticString) -> List[String]:
    var out = List[String]()
    out.append(String(col))
    return out^


def _refresh_rows(mut store: Store, mut reactor: Reactor[Rt.Sink]) raises -> Int:
    var rows = store.database().query_rows[Rt](
        reactor, String(REFRESH_TOKENS), _one("token_hash"), Filter.none(), List[Order](), Optional[UInt32]()
    )
    return rows.__len__()


def _used_at(mut store: Store, mut reactor: Reactor[Rt.Sink], token: String) raises -> Int64:
    var got = store.database().get_by_key[Rt](
        reactor, String(REFRESH_TOKENS), _one("used_at"), String("token_hash"), DbValue.text(hash_token(token))
    )
    return got.value().get_int8(0)


def test_two_polls_redeem_once() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _auth(store, reactor, e)
    _ = store.approve[Rt](reactor, a.user_code, _id(100), "web-key", TA)
    var other = List[Stmt]()
    other.append(
        _stmt("UPDATE device_request SET redeemed_at = 1790000000030000 WHERE device_id = ?1", 1)[0].copy()
    )
    other.append(
        _stmt("INSERT INTO device_refresh_token VALUES ('the other poll', ?1, 1790000000030000, 0)", 1)[0].copy()
    )
    store.database().arm(DEVICE_REQUESTS, other^)
    var got = store.poll[Rt](reactor, e, a.device_code, TP)
    assert_equal(got.answer.name(), "expired_token")
    assert_false(got.tokens.__bool__())
    assert_equal(_refresh_rows(store, reactor), 1, "only the other poll's token is stored")
    assert_equal(_state(store, reactor), "authorized/100/30000", "redeemed once, by the other poll")


def test_approve_while_a_deny_commits() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _auth(store, reactor, e)
    store.database().arm(
        DEVICE_REQUESTS, _stmt("UPDATE device_request SET status = 2, decided_at = 1 WHERE device_id = ?1", 1)
    )
    var got = store.approve[Rt](reactor, a.user_code, _id(100), "web-key", TA)
    assert_equal(got.answer.name(), "conflict")
    assert_equal(got.answer.http_status(), 409)
    assert_false(got.request.__bool__())
    assert_equal(_state(store, reactor), "denied/none/0")


def test_deny_while_an_approve_commits() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _auth(store, reactor, e)
    store.database().arm(
        DEVICE_REQUESTS,
        _stmt("UPDATE device_request SET status = 1, decided_at = 1, approver_user_id = ?2 WHERE device_id = ?1", 1, 200),
    )
    var got = store.deny[Rt](reactor, a.user_code, TA)
    assert_equal(got.answer.name(), "conflict")
    assert_false(got.request.__bool__())
    assert_equal(_state(store, reactor), "authorized/200/0")


def test_two_approves_at_once() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _auth(store, reactor, e)
    store.database().arm(
        DEVICE_REQUESTS,
        _stmt(
            "UPDATE device_request SET status = 1, decided_at = 1, approver_user_id = ?2,"
            " approver_public_key = 'first' WHERE device_id = ?1",
            1,
            200,
        ),
    )
    var got = store.approve[Rt](reactor, a.user_code, _id(100), "second", TA)
    assert_equal(got.answer.name(), "unchanged")
    assert_equal(got.request.value().approver_public_key, "first", "the first approver key stays")
    assert_equal(_state(store, reactor), "authorized/200/0", "the first approver stays")


def test_request_removed_before_the_decision() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _auth(store, reactor, e)
    store.database().arm(DEVICE_REQUESTS, _stmt("DELETE FROM device_request WHERE device_id = ?1", 1))
    var got = store.approve[Rt](reactor, a.user_code, _id(100), "", TA)
    assert_equal(got.answer.name(), "unknown_code")
    assert_false(got.request.__bool__())


def test_decision_write_that_matches_nothing() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _auth(store, reactor, e)
    store.database().miss = String(DEVICE_REQUESTS)
    var approved = store.approve[Rt](reactor, a.user_code, _id(100), "", TA)
    assert_equal(approved.answer.name(), "conflict")
    assert_false(approved.request.__bool__())
    var denied = store.deny[Rt](reactor, a.user_code, TA)
    assert_equal(denied.answer.name(), "conflict")
    assert_equal(_state(store, reactor), "pending/none/0", "nothing changed")


def test_refresh_token_used_between_read_and_write() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _auth(store, reactor, e)
    _ = store.approve[Rt](reactor, a.user_code, _id(100), "", TA)
    var t = store.poll[Rt](reactor, e, a.device_code, TP).tokens.value().copy()
    var params = List[DbValue]()
    params.append(DbValue.text(hash_token(t.refresh_token)))
    var used = List[Stmt]()
    used.append(Stmt(sql=String("UPDATE device_refresh_token SET used_at = 5 WHERE token_hash = ?1"), params=params^))
    store.database().arm(REFRESH_TOKENS, used^)
    var got = store.refresh[Rt](reactor, e, t.refresh_token, TP + S)
    assert_equal(got.answer.name(), "reused")
    assert_equal(got.device_id.value().to_hyphenated(), _id(1).to_hyphenated())
    assert_false(got.tokens.__bool__())
    assert_equal(_used_at(store, reactor, t.refresh_token), Int64(5), "the other refresh used it")
    assert_equal(_refresh_rows(store, reactor), 1, "the store stored no new token")
    assert_equal(store.get_request[Rt](reactor, _id(1)).value().family_revoked_at, TP + S, "the family is revoked")


def test_failed_insert_rolls_back_the_redeem() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _auth(store, reactor, e)
    _ = store.approve[Rt](reactor, a.user_code, _id(100), "", TA)
    store.database().fail_put = String(REFRESH_TOKENS)
    var refused = String(OK)
    try:
        _ = store.poll[Rt](reactor, e, a.device_code, TP)
    except err:
        refused = String(err)
    assert_equal(refused, String(FAILED_WRITE))
    assert_equal(_state(store, reactor), "authorized/100/0", "the redeem rolled back")
    assert_equal(_refresh_rows(store, reactor), 0)
    store.database().disarm()
    var got = store.poll[Rt](reactor, e, a.device_code, TP + S)
    assert_equal(got.answer.name(), "issued")
    assert_equal(_refresh_rows(store, reactor), 1)


def test_failed_insert_rolls_back_the_refresh() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _auth(store, reactor, e)
    _ = store.approve[Rt](reactor, a.user_code, _id(100), "", TA)
    var t = store.poll[Rt](reactor, e, a.device_code, TP).tokens.value().copy()
    store.database().fail_put = String(REFRESH_TOKENS)
    var refused = String(OK)
    try:
        _ = store.refresh[Rt](reactor, e, t.refresh_token, TP + S)
    except err:
        refused = String(err)
    assert_equal(refused, String(FAILED_WRITE))
    assert_equal(_used_at(store, reactor, t.refresh_token), Int64(0), "the old token is still unused")
    store.database().disarm()
    var got = store.refresh[Rt](reactor, e, t.refresh_token, TP + 2 * S)
    assert_equal(got.answer.name(), "refreshed")
    assert_equal(_refresh_rows(store, reactor), 2)


def test_failed_write_or_commit_rolls_back_the_redeem() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _auth(store, reactor, e)
    _ = store.approve[Rt](reactor, a.user_code, _id(100), "", TA)
    for which in range(2):
        if which == 0:
            store.database().fail_update = String(DEVICE_REQUESTS)
        else:
            store.database().fail_commit = True
        var refused = String(OK)
        try:
            _ = store.poll[Rt](reactor, e, a.device_code, TP)
        except err:
            refused = String(err)
        store.database().disarm()
        assert_equal(refused, String(FAILED_WRITE), "case " + String(which))
        assert_equal(_state(store, reactor), "authorized/100/0", "the redeem rolled back")
        assert_equal(_refresh_rows(store, reactor), 0)
    var got = store.poll[Rt](reactor, e, a.device_code, TP + S)
    assert_equal(got.answer.name(), "issued")


def test_failed_write_or_commit_rolls_back_the_refresh() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _auth(store, reactor, e)
    _ = store.approve[Rt](reactor, a.user_code, _id(100), "", TA)
    var t = store.poll[Rt](reactor, e, a.device_code, TP).tokens.value().copy()
    for which in range(2):
        if which == 0:
            store.database().fail_update = String(REFRESH_TOKENS)
        else:
            store.database().fail_commit = True
        var refused = String(OK)
        try:
            _ = store.refresh[Rt](reactor, e, t.refresh_token, TP + S)
        except err:
            refused = String(err)
        store.database().disarm()
        assert_equal(refused, String(FAILED_WRITE), "case " + String(which))
        assert_equal(_used_at(store, reactor, t.refresh_token), Int64(0), "the token is still unused")
        assert_equal(_refresh_rows(store, reactor), 1, "no new token is stored")
    var got = store.refresh[Rt](reactor, e, t.refresh_token, TP + 2 * S)
    assert_equal(got.answer.name(), "refreshed")


def test_failed_poll_stamp_is_ignored() raises:
    var store = _store()
    var rt = _rt()
    ref reactor = rt.reactor()
    var e = Script()
    var a = _auth(store, reactor, e)
    store.database().fail_update = String(DEVICE_REQUESTS)
    var got = store.poll[Rt](reactor, e, a.device_code, T0 + 6 * S)
    assert_equal(got.answer.name(), "authorization_pending")
    assert_equal(store.get_request[Rt](reactor, _id(1)).value().last_polled_at, T0, "the stamp did not land")


def main() raises:
    test_two_polls_redeem_once()
    test_approve_while_a_deny_commits()
    test_deny_while_an_approve_commits()
    test_two_approves_at_once()
    test_request_removed_before_the_decision()
    test_decision_write_that_matches_nothing()
    test_refresh_token_used_between_read_and_write()
    test_failed_insert_rolls_back_the_redeem()
    test_failed_insert_rolls_back_the_refresh()
    test_failed_write_or_commit_rolls_back_the_redeem()
    test_failed_write_or_commit_rolls_back_the_refresh()
    test_failed_poll_stamp_is_ignored()
    print("PASS device_login test_races")
