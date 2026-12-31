# =============================================================================
# komira_db_conformance/due_checks.mojo -- db's DueQueue (db/due_claim.mojo)
#   against a real backend: the claim of the next due row under a lease, and
#   its compare-and-set release.
# =============================================================================
#
# DueQueue is built from the neutral ops (query_rows and conditional_update),
# so these checks hold each backend to what a claim needs of them: a range read
# on an INT8 column, earliest first, that skips NULLs, and a guarded update
# that changes the row only at the version it was read at.
#
# Times are passed in: each check names its own `now`, so no check reads a
# clock or waits.
#
# The race (`due_claim_two_claimants_one_wins`) is played on one database by
# `_RivalFirst`: it forwards every op to the target's database, and on the
# first guarded update of a claim it lets a rival claimant run its whole claim
# first. Both claimants have read the same rows; the rival's update lands
# first, as it would from another process.
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from db import (
    Database,
    DbColVal,
    DbRow,
    DbRows,
    DbValue,
    DueClaim,
    DueQueue,
    Filter,
    LOGICAL_INT8,
    LOGICAL_TEXT,
    Order,
    PodNameMinter,
    Pred,
)

from komira_db_conformance.common import (
    Rt,
    assert_strs,
    new_rt,
    strs,
    text_col,
)
from komira_db_conformance.targets import DUE, NeutralTarget

comptime _LEASE: Int64 = 50


def _queue() -> DueQueue:
    return DueQueue(String(DUE), String("id"), String("due_at"), String("version"), strs("note"))


def _due_cols() -> List[String]:
    """conf_due's columns, in the order `_due_row` fills them."""
    return strs("id", "due_at", "version", "note")


def _due_row(id: StaticString, due_at: Optional[Int64]) -> List[DbValue]:
    """One conf_due row at version 1 with no note; `due_at` None is NULL."""
    var out = List[DbValue]()
    out.append(DbValue.text(String(id)))
    if due_at:
        out.append(DbValue.int8(due_at.value()))
    else:
        out.append(DbValue.null(LOGICAL_INT8))
    out.append(DbValue.int8(1))
    out.append(DbValue.null(LOGICAL_TEXT))
    return out^


def _at(us: Int64) -> Optional[Int64]:
    return Optional[Int64](us)


def _put[T: NeutralTarget](
    mut db: T.DB, mut reactor: Reactor[Rt.Sink], id: StaticString, due_at: Optional[Int64]
) raises:
    _ = db.put[Rt](reactor, String(DUE), _due_cols(), _due_row(id, due_at))


def _stored[T: NeutralTarget](
    mut db: T.DB, mut reactor: Reactor[Rt.Sink], id: StaticString
) raises -> DbRows:
    """Row `id` of conf_due, every column (empty when absent)."""
    return db.query_rows[Rt](
        reactor,
        String(DUE),
        _due_cols(),
        Filter.just(Pred.eq(String("id"), DbValue.text(String(id)))),
        List[Order](),
        Optional[UInt32](),
    )


def _claimed_id(c: Optional[DueClaim]) raises -> String:
    """The key a claim holds, or `<none>`."""
    if not c:
        return String("<none>")
    return c.value().key.as_text()


def check_due_claim_earliest_first[T: NeutralTarget](mut t: T) raises:
    """Successive claims take the due rows earliest due first; a row due
    later than now, and a row whose due time is NULL, are never claimed."""
    var db = t.fresh()
    var rt = new_rt()
    ref reactor = rt.reactor()
    _put[T](db, reactor, "c", _at(30))
    _put[T](db, reactor, "a", _at(10))
    _put[T](db, reactor, "later", _at(101))
    _put[T](db, reactor, "b", _at(20))
    _put[T](db, reactor, "done", Optional[Int64]())
    _put[T](db, reactor, "now", _at(100))
    var q = _queue()
    var got = List[String]()
    for _ in range(5):
        got.append(_claimed_id(q.claim_next[Rt](db, reactor, 100, _LEASE)))
    assert_strs(got, strs("a", "b", "c", "now", "<none>"), "claims at now=100, earliest due first")
    var a = _stored[T](db, reactor, "a")
    assert_strs(text_col(a, String("due_at")), strs("150"), "a claim sets the due time to now + lease")
    assert_strs(text_col(a, String("version")), strs("2"), "a claim bumps the version")
    assert_strs(text_col(_stored[T](db, reactor, "later"), String("version")), strs("1"), "a row not yet due is untouched")
    assert_strs(text_col(_stored[T](db, reactor, "done"), String("version")), strs("1"), "a NULL due row is untouched")


def check_due_claim_lease[T: NeutralTarget](mut t: T) raises:
    """A row under a live lease is not claimable; once the lease has lapsed it
    is due again and the next claim takes it, at the next version, with the
    row's own columns."""
    var db = t.fresh()
    var rt = new_rt()
    ref reactor = rt.reactor()
    _put[T](db, reactor, "r", _at(10))
    var q = _queue()
    var first = q.claim_next[Rt](db, reactor, 100, _LEASE)
    assert_equal(_claimed_id(first), String("r"), "the due row is claimed")
    assert_equal(first.value().version, Int64(2), "the claim wrote version 2")
    assert_equal(first.value().lease_until_us, Int64(150), "the lease runs to now + lease")
    assert_equal(
        _claimed_id(q.claim_next[Rt](db, reactor, 149, _LEASE)),
        String("<none>"),
        "under a live lease the row is not claimable",
    )
    var again = q.claim_next[Rt](db, reactor, 150, _LEASE)
    assert_equal(_claimed_id(again), String("r"), "at the lease's end the row is due again")
    assert_equal(again.value().version, Int64(3), "the second claim wrote version 3")
    assert_equal(again.value().lease_until_us, Int64(200), "the second lease runs from its own now")
    ref row = again.value().row
    assert_true(row.is_null(row.column_index("note")), "the claim hands back the row's columns")


def check_due_claim_two_claimants_one_wins[T: NeutralTarget](mut t: T) raises:
    """Two claimants read the same due rows; the rival's update lands first.
    Each holds a different row: the rival the earliest, the other the next. Of
    a single due row, the rival holds it and the other claims nothing."""
    var rt = new_rt()
    ref reactor = rt.reactor()
    var q = _queue()

    var two = _RivalFirst[T.DB](t.fresh(), q.copy(), 100, _LEASE)
    _put[T](two.inner, reactor, "a", _at(10))
    _put[T](two.inner, reactor, "b", _at(20))
    var mine = q.claim_next[Rt](two, reactor, 100, _LEASE)
    assert_equal(_claimed_id(two.rival), String("a"), "the rival, first to update, holds the earliest row")
    assert_equal(_claimed_id(mine), String("b"), "the other claimant lost a and holds b")
    assert_strs(text_col(_stored[T](two.inner, reactor, "a"), String("version")), strs("2"), "a was claimed once")
    assert_strs(text_col(_stored[T](two.inner, reactor, "b"), String("version")), strs("2"), "b was claimed once")

    var one = _RivalFirst[T.DB](t.fresh(), q.copy(), 100, _LEASE)
    _put[T](one.inner, reactor, "a", _at(10))
    var none = q.claim_next[Rt](one, reactor, 100, _LEASE)
    assert_equal(_claimed_id(one.rival), String("a"), "the rival holds the one row")
    assert_equal(_claimed_id(none), String("<none>"), "the loser of the one row claims nothing")
    assert_strs(text_col(_stored[T](one.inner, reactor, "a"), String("version")), strs("2"), "the row was claimed once")


def check_due_claim_stale_release[T: NeutralTarget](mut t: T) raises:
    """A claims, its lease lapses, B claims. A's release then changes nothing
    and answers False; B's release applies. A release with no next due time
    takes the row out of the queue; one with a next due time brings it back
    at that time."""
    var db = t.fresh()
    var rt = new_rt()
    ref reactor = rt.reactor()
    _put[T](db, reactor, "r", _at(10))
    var q = _queue()
    var a = q.claim_next[Rt](db, reactor, 100, _LEASE).value().copy()
    var b = q.claim_next[Rt](db, reactor, 150, _LEASE).value().copy()
    var a_ups = List[DbColVal]()
    a_ups.append(DbColVal.bind(String("note"), DbValue.text(String("from a"))))
    assert_false(q.release[Rt](db, reactor, a, a_ups, Optional[Int64]()), "the stale release answers False")
    var after_a = _stored[T](db, reactor, "r")
    assert_strs(text_col(after_a, String("note")), strs("<NULL>"), "the stale release wrote nothing")
    assert_strs(text_col(after_a, String("due_at")), strs("200"), "b's lease stands")
    assert_strs(text_col(after_a, String("version")), strs("3"), "the version is b's")

    var b_ups = List[DbColVal]()
    b_ups.append(DbColVal.bind(String("note"), DbValue.text(String("retry"))))
    assert_true(q.release[Rt](db, reactor, b, b_ups, _at(500)), "the holder's release applies")
    var after_b = _stored[T](db, reactor, "r")
    assert_strs(text_col(after_b, String("note")), strs("retry"), "the holder's update is written")
    assert_strs(text_col(after_b, String("due_at")), strs("500"), "the next due time is written")
    assert_strs(text_col(after_b, String("version")), strs("4"), "the release bumps the version")
    assert_false(q.release[Rt](db, reactor, b, List[DbColVal](), Optional[Int64]()), "a second release of one claim is stale")
    assert_equal(_claimed_id(q.claim_next[Rt](db, reactor, 499, _LEASE)), String("<none>"), "not due before its next due time")

    var c = q.claim_next[Rt](db, reactor, 500, _LEASE).value().copy()
    assert_true(q.release[Rt](db, reactor, c, List[DbColVal](), Optional[Int64]()), "the holder releases with no next due time")
    assert_strs(text_col(_stored[T](db, reactor, "r"), String("due_at")), strs("<NULL>"), "the due time is NULL")
    assert_equal(_claimed_id(q.claim_next[Rt](db, reactor, 1_000_000, _LEASE)), String("<none>"), "a released row is never due again")


# =============================================================================
# _RivalFirst -- a Database whose first guarded update lets a rival claim first.
# =============================================================================
struct _RivalFirst[D: Database](Database, Movable, Deinitable):
    """`inner`, plus a rival claimant armed to run its whole claim (`queue`,
    `now_us`, `lease_us`) on `inner` just before the first `conditional_update`
    reaches it. `rival` is what the rival claimed."""

    var inner: Self.D
    var queue: DueQueue
    var now_us: Int64
    var lease_us: Int64
    var armed: Bool
    var rival: Optional[DueClaim]

    def __init__(out self, var inner: Self.D, var queue: DueQueue, now_us: Int64, lease_us: Int64):
        self.inner = inner^
        self.queue = queue^
        self.now_us = now_us
        self.lease_us = lease_us
        self.armed = True
        self.rival = Optional[DueClaim]()

    def begin[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) raises:
        self.inner.begin[RT](reactor)

    def commit[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) raises:
        self.inner.commit[RT](reactor)

    def rollback[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) raises:
        self.inner.rollback[RT](reactor)

    def get_by_key[
        RT: Runtime
    ](
        mut self, mut reactor: Reactor[RT.Sink], table: String, cols: List[String], key_col: String, key_val: DbValue
    ) raises -> Optional[DbRow]:
        return self.inner.get_by_key[RT](reactor, table, cols, key_col, key_val)

    def put[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], table: String, cols: List[String], vals: List[DbValue]) raises -> UInt64:
        return self.inner.put[RT](reactor, table, cols, vals)

    def delete_by_key[
        RT: Runtime
    ](mut self, mut reactor: Reactor[RT.Sink], table: String, key_col: String, key_val: DbValue) raises -> UInt64:
        return self.inner.delete_by_key[RT](reactor, table, key_col, key_val)

    def query_rows[
        RT: Runtime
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
        RT: Runtime
    ](
        mut self, mut reactor: Reactor[RT.Sink], table: String, cols: List[String], filter: Filter, order: List[Order]
    ) raises -> DbRows:
        return self.inner.query_rows_locked[RT](reactor, table, cols, filter, order)

    def conditional_update[
        RT: Runtime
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
        if self.armed:
            self.armed = False
            var q = self.queue.copy()
            self.rival = q.claim_next[RT](self.inner, reactor, self.now_us, self.lease_us)
        return self.inner.conditional_update[RT](reactor, table, `guard`, updates, coalesce, bump_version_col, now_cols)

    def delete_where[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink], table: String, filter: Filter) raises -> UInt64:
        return self.inner.delete_where[RT](reactor, table, filter)

    def create_if_absent[
        RT: Runtime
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
        RT: Runtime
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
        RT: Runtime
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
            reactor, table, n, filter, order, phase_col, from_phase, to_phase, extra, per_row_mint, bump_version_col, now_cols
        )
