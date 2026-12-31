# =============================================================================
# db/tests/test_due_claim.mojo -- DueQueue: the claim of the next due row under
#   a lease, and its compare-and-set release, as the SQL each dialect runs.
# =============================================================================
#
# `_ScriptDb[D]` is a recording `SqlDatabase`: its `query_rows` and
# `conditional_update` are the drivers' one-line delegations to the shared
# `sql_op_*` renderers (as db_sqlite and db_postgres write them), and it logs
# every raw verb those hand it (`<verb> <sql> [<params>]`). `query` answers
# the scripted candidate rows; each `execute` answers the next scripted
# rows-affected count, so a test plays the database's side of a race: an
# update that changes nothing is a row another claimant won first. `D` picks
# the dialect tokens: Postgres (`$N`) or SQLite (`?N`).
#
# The same claims run against a real SQLite database, and against the
# Firestore driver over its mock, in komira_db_conformance (due_checks.mojo).
#
# Every expected string below is written out by hand from the contract in
# due_claim.mojo's header, never computed by the code under test. A param is
# logged as `<logical type>=<text>` (`~` instead of `=` for a NULL): logical
# type 1 is TEXT, 3 is INT8 (db_value.mojo).
# =============================================================================

from std.testing import assert_equal, assert_false, assert_true

from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
from async_rt.runtime.runtime_trait import Runtime

from db import DUE_CLAIM_CANDIDATES, DueClaim, DueQueue
from db.database import SqlDatabase
from db.db_row import DbRow, DbRows
from db.db_value import DbValue, LOGICAL_INT8, LOGICAL_TEXT
from db.neutral_ops import DbColVal, Filter, Order, PodNameMinter
from db.sql_neutral_ops import sql_op_conditional_update, sql_op_query_rows


comptime D_PG = 0
comptime D_SQLITE = 1

comptime RT = BlockingRuntime[NoopSink]


def _new_rt() raises -> RT:
    return RT.new(NoopSink(_placeholder=UInt8(0)))


def _enc(params: List[DbValue]) -> String:
    var s = String()
    for i in range(len(params)):
        if i > 0:
            s += ","
        ref v = params[i]
        s += String(v.logical_type)
        if v.is_null:
            s += "~"
        else:
            s += "=" + v.as_text()
    return s^


struct _ScriptDb[D: Int](SqlDatabase):
    var log: List[String]
    var rows: List[DbRow]  # what `query` answers
    var row_cols: List[String]
    var exec_rets: List[UInt64]  # FIFO: what each `execute` answers

    def __init__(out self):
        self.log = List[String]()
        self.rows = List[DbRow]()
        self.row_cols = List[String]()
        self.exec_rets = List[UInt64]()

    def begin[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) raises:
        raise Error("_ScriptDb: a claim opens no transaction")

    def commit[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) raises:
        raise Error("_ScriptDb: a claim opens no transaction")

    def rollback[RT: Runtime](mut self, mut reactor: Reactor[RT.Sink]) raises:
        raise Error("_ScriptDb: a claim opens no transaction")

    def execute[RT: Runtime](
        mut self, mut reactor: Reactor[RT.Sink], sql: String, params: List[DbValue]
    ) raises -> UInt64:
        self.log.append("execute " + sql + " [" + _enc(params) + "]")
        if len(self.exec_rets) == 0:
            raise Error("_ScriptDb: unscripted execute")
        return self.exec_rets.pop(0)

    def query[RT: Runtime](
        mut self, mut reactor: Reactor[RT.Sink], sql: String, params: List[DbValue]
    ) raises -> DbRows:
        self.log.append("query " + sql + " [" + _enc(params) + "]")
        return DbRows(self.rows.copy(), self.row_cols.copy())

    def query_opt[RT: Runtime](
        mut self, mut reactor: Reactor[RT.Sink], sql: String, params: List[DbValue]
    ) raises -> Optional[DbRow]:
        raise Error("_ScriptDb: query_opt is not used by a claim")

    def query_one[RT: Runtime](
        mut self, mut reactor: Reactor[RT.Sink], sql: String, params: List[DbValue]
    ) raises -> DbRow:
        raise Error("_ScriptDb: query_one is not used by a claim")

    @staticmethod
    def dialect() -> String:
        comptime if Self.D == D_PG:
            return String("pg")
        else:
            return String("sqlite")

    @staticmethod
    def placeholder(i: Int) -> String:
        comptime if Self.D == D_SQLITE:
            return String("?") + String(i + 1)
        else:
            return String("$") + String(i + 1)

    @staticmethod
    def now_expr() -> String:
        return String("NOW()")

    def claim_pending[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        n: Int,
        pending: String,
        assigned: String,
        extra_set: String,
        params: List[DbValue],
        phase_col: String,
    ) raises -> DbRows:
        raise Error("_ScriptDb: claim_pending is not used by a due claim")

    def get_by_key[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        cols: List[String],
        key_col: String,
        key_val: DbValue,
    ) raises -> Optional[DbRow]:
        raise Error("_ScriptDb: get_by_key is not used by a claim")

    def put[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        cols: List[String],
        vals: List[DbValue],
    ) raises -> UInt64:
        raise Error("_ScriptDb: put is not used by a claim")

    def delete_by_key[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        key_col: String,
        key_val: DbValue,
    ) raises -> UInt64:
        raise Error("_ScriptDb: delete_by_key is not used by a claim")

    def query_rows[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        cols: List[String],
        filter: Filter,
        order: List[Order],
        limit: Optional[UInt32],
    ) raises -> DbRows:
        return sql_op_query_rows[RT, Self](
            self, reactor, table, cols, filter, order, limit
        )

    def query_rows_locked[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        cols: List[String],
        filter: Filter,
        order: List[Order],
    ) raises -> DbRows:
        raise Error("_ScriptDb: query_rows_locked is not used by a claim")

    def conditional_update[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        `guard`: Filter,
        updates: List[DbColVal],
        coalesce: Bool,
        bump_version_col: Optional[String],
        now_cols: List[String],
    ) raises -> UInt64:
        return sql_op_conditional_update[RT, Self](
            self, reactor, table, `guard`, updates, coalesce, bump_version_col, now_cols
        )

    def delete_where[RT: Runtime](
        mut self, mut reactor: Reactor[RT.Sink], table: String, filter: Filter
    ) raises -> UInt64:
        raise Error("_ScriptDb: delete_where is not used by a claim")

    def create_if_absent[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        unique_col: String,
        unique_val: DbValue,
        cols: List[String],
        vals: List[DbValue],
    ) raises -> Bool:
        raise Error("_ScriptDb: create_if_absent is not used by a claim")

    def create_if_absent_composite[RT: Runtime](
        mut self,
        mut reactor: Reactor[RT.Sink],
        table: String,
        conflict_cols: List[String],
        cols: List[String],
        vals: List[DbValue],
    ) raises -> Bool:
        raise Error("_ScriptDb: create_if_absent_composite is not used by a claim")

    def claim_rows[RT: Runtime](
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
        raise Error("_ScriptDb: claim_rows is not used by a due claim")


comptime PgDb = _ScriptDb[D_PG]
comptime SqliteDb = _ScriptDb[D_SQLITE]


# ---- the queue the tests claim from ----

comptime NOW: Int64 = 1_000_000
comptime LEASE: Int64 = 60_000_000


def _queue() -> DueQueue:
    """`outbox`: key `id`, due `due_at`, version `version`, and one further
    column, `payload`."""
    var cols = List[String]()
    cols.append("payload")
    return DueQueue("outbox", "id", "due_at", "version", cols^)


def _read_cols() -> List[String]:
    """The columns a claim of `_queue()` reads, in its order."""
    var l = List[String]()
    l.append("id")
    l.append("version")
    l.append("payload")
    return l^


def _row(id: String, version: Int64, payload: String) -> DbRow:
    var v = List[DbValue]()
    v.append(DbValue.text(id))
    v.append(DbValue.int8(version))
    v.append(DbValue.text(payload))
    return DbRow.from_values(v, _read_cols())


def _script[D: Int](mut db: _ScriptDb[D], var rows: List[DbRow]):
    db.rows = rows^
    db.row_cols = _read_cols()


def _expect_log(got: List[String], want: List[String]) raises:
    assert_equal(len(got), len(want), "the statements run")
    for i in range(len(want)):
        assert_equal(got[i], want[i])


def _claim_of(id: String, version: Int64) -> DueClaim:
    """A claim of row `id` that wrote `version` (and the lease below)."""
    return DueClaim(DbValue.text(id), version, NOW + LEASE, _row(id, version - 1, "p"))


comptime _PG_READ = "query SELECT id, version, payload FROM outbox WHERE due_at <= $1 ORDER BY due_at LIMIT $2 [3=1000000,3=8]"
comptime _SQLITE_READ = "query SELECT id, version, payload FROM outbox WHERE due_at <= ?1 ORDER BY due_at LIMIT ?2 [3=1000000,3=8]"


# =============================================================================
# The claim
# =============================================================================


def test_the_earliest_due_row_is_claimed_first_on_postgres() raises:
    """The read asks for due rows earliest first (`due_at <= now ORDER BY
    due_at`), and the claim takes the first one it is handed: its due time
    becomes now + lease and its version goes up by one, guarded on the version
    it read."""
    var rt = _new_rt()
    ref reactor = rt.reactor()
    var db = PgDb()
    var rows = List[DbRow]()
    rows.append(_row("a", 4, "first"))
    rows.append(_row("b", 1, "second"))
    _script(db, rows^)
    db.exec_rets.append(1)
    var got = _queue().claim_next[RT](db, reactor, NOW, LEASE)
    assert_true(got.__bool__(), "a due row is claimed")
    ref c = got.value()
    assert_equal(c.key.as_text(), String("a"))
    assert_equal(c.key.logical_type, LOGICAL_TEXT)
    assert_equal(c.version, Int64(5))
    assert_equal(c.lease_until_us, Int64(61_000_000))
    assert_equal(c.row.get_text(c.row.column_index("payload")), String("first"))
    assert_equal(c.row.get_int8(c.row.column_index("version")), Int64(4))
    var want = List[String]()
    want.append(_PG_READ)
    want.append(
        "execute UPDATE outbox SET due_at = $1, version = version + 1 WHERE id = $2 AND version = $3 [3=61000000,1=a,3=4]"
    )
    _expect_log(db.log, want)


def test_the_earliest_due_row_is_claimed_first_on_sqlite() raises:
    """The same claim in SQLite's placeholders."""
    var rt = _new_rt()
    ref reactor = rt.reactor()
    var db = SqliteDb()
    var rows = List[DbRow]()
    rows.append(_row("a", 4, "first"))
    _script(db, rows^)
    db.exec_rets.append(1)
    var got = _queue().claim_next[RT](db, reactor, NOW, LEASE)
    assert_true(got.__bool__(), "a due row is claimed")
    assert_equal(got.value().key.as_text(), String("a"))
    assert_equal(got.value().version, Int64(5))
    var want = List[String]()
    want.append(_SQLITE_READ)
    want.append(
        "execute UPDATE outbox SET due_at = ?1, version = version + 1 WHERE id = ?2 AND version = ?3 [3=61000000,1=a,3=4]"
    )
    _expect_log(db.log, want)


def test_no_due_row_claims_nothing() raises:
    """With no row due the claim reads once, writes nothing and answers None."""
    var rt = _new_rt()
    ref reactor = rt.reactor()
    var db = PgDb()
    _script(db, List[DbRow]())
    var got = _queue().claim_next[RT](db, reactor, NOW, LEASE)
    assert_false(got.__bool__(), "nothing is claimed")
    var want = List[String]()
    want.append(_PG_READ)
    _expect_log(db.log, want)


def test_two_claimants_of_one_row_one_wins() raises:
    """Two claimants read row `a` at version 4. The rival's update applied
    first, so this claimant's update finds the version moved and changes
    nothing: it does not hold `a`, and goes on to the next due row, `b`."""
    var rt = _new_rt()
    ref reactor = rt.reactor()
    var db = PgDb()
    var rows = List[DbRow]()
    rows.append(_row("a", 4, "first"))
    rows.append(_row("b", 1, "second"))
    _script(db, rows^)
    db.exec_rets.append(0)
    db.exec_rets.append(1)
    var got = _queue().claim_next[RT](db, reactor, NOW, LEASE)
    assert_true(got.__bool__(), "the next due row is claimed")
    assert_equal(got.value().key.as_text(), String("b"))
    assert_equal(got.value().version, Int64(2))
    assert_equal(got.value().row.get_text(2), String("second"))
    var want = List[String]()
    want.append(_PG_READ)
    want.append(
        "execute UPDATE outbox SET due_at = $1, version = version + 1 WHERE id = $2 AND version = $3 [3=61000000,1=a,3=4]"
    )
    want.append(
        "execute UPDATE outbox SET due_at = $1, version = version + 1 WHERE id = $2 AND version = $3 [3=61000000,1=b,3=1]"
    )
    _expect_log(db.log, want)


def test_a_claimant_that_loses_every_candidate_gets_none() raises:
    """When other claimants won every row the read handed back, the claim
    answers None after one update per row, and reads no more."""
    var rt = _new_rt()
    ref reactor = rt.reactor()
    var db = SqliteDb()
    var rows = List[DbRow]()
    rows.append(_row("a", 4, "first"))
    rows.append(_row("b", 1, "second"))
    _script(db, rows^)
    db.exec_rets.append(0)
    db.exec_rets.append(0)
    var got = _queue().claim_next[RT](db, reactor, NOW, LEASE)
    assert_false(got.__bool__(), "nothing is claimed")
    assert_equal(len(db.log), 3, "one read and one update per candidate")
    assert_equal(db.log[0], String(_SQLITE_READ))
    assert_equal(len(db.exec_rets), 0, "both candidates were tried")


def test_a_claim_asks_for_at_most_the_candidate_count() raises:
    """The read's LIMIT binds DUE_CLAIM_CANDIDATES."""
    assert_equal(DUE_CLAIM_CANDIDATES, 8)
    var rt = _new_rt()
    ref reactor = rt.reactor()
    var db = PgDb()
    _script(db, List[DbRow]())
    _ = _queue().claim_next[RT](db, reactor, NOW, LEASE)
    assert_true(db.log[0].endswith(" LIMIT $2 [3=1000000,3=8]"), db.log[0])


def test_a_lease_that_is_not_positive_is_refused() raises:
    """A zero or negative lease would leave the claimed row due; the claim
    refuses it by name and touches nothing."""
    var rt = _new_rt()
    ref reactor = rt.reactor()
    var db = PgDb()
    var leases = List[Int64]()
    leases.append(0)
    leases.append(-1)
    for lease in leases:
        var raised = False
        try:
            _ = _queue().claim_next[RT](db, reactor, NOW, lease)
        except e:
            raised = True
            assert_equal(
                String(e),
                "DueQueue.claim_next: the lease must be positive, got "
                + String(Int(lease))
                + " us",
            )
        assert_true(raised, "the lease was refused")
    assert_equal(len(db.log), 0, "nothing was read or written")


def test_a_lease_end_past_int64_is_refused() raises:
    """now + lease must fit an Int64; one microsecond over is refused, and the
    largest end that fits is claimed."""
    var rt = _new_rt()
    ref reactor = rt.reactor()
    var db = PgDb()
    comptime MAX = Int64(9223372036854775807)
    var raised = False
    try:
        _ = _queue().claim_next[RT](db, reactor, MAX - 9, 10)
    except e:
        raised = True
        assert_equal(
            String(e),
            "DueQueue.claim_next: now 9223372036854775798 us plus the lease 10 us does not fit an Int64",
        )
    assert_true(raised, "the overflowing lease end was refused")
    assert_equal(len(db.log), 0, "nothing was read or written")
    var rows = List[DbRow]()
    rows.append(_row("a", 1, "p"))
    _script(db, rows^)
    db.exec_rets.append(1)
    var got = _queue().claim_next[RT](db, reactor, MAX - 10, 10)
    assert_equal(got.value().lease_until_us, MAX)


def test_an_integer_key_is_guarded_as_an_integer() raises:
    """A key read back as INT8 is bound as INT8 in the guard and handed back
    as INT8 in the claim, so an integer key column compares as a number."""
    var rt = _new_rt()
    ref reactor = rt.reactor()
    var db = PgDb()
    var v = List[DbValue]()
    v.append(DbValue.int8(7))
    v.append(DbValue.int8(1))
    v.append(DbValue.text("p"))
    var rows = List[DbRow]()
    rows.append(DbRow.from_values(v, _read_cols()))
    _script(db, rows^)
    db.exec_rets.append(1)
    var got = _queue().claim_next[RT](db, reactor, NOW, LEASE)
    assert_equal(got.value().key.logical_type, LOGICAL_INT8)
    assert_equal(got.value().key.as_text(), String("7"))
    assert_equal(
        db.log[1],
        String(
            "execute UPDATE outbox SET due_at = $1, version = version + 1 WHERE id = $2 AND version = $3 [3=61000000,3=7,3=1]"
        ),
    )


def _null_row(null_col: Int) -> DbRow:
    var v = List[DbValue]()
    v.append(DbValue.null(LOGICAL_TEXT) if null_col == 0 else DbValue.text("a"))
    v.append(DbValue.null(LOGICAL_INT8) if null_col == 1 else DbValue.int8(1))
    v.append(DbValue.text("p"))
    return DbRow.from_values(v, _read_cols())


def test_a_due_row_with_a_null_key_or_version_is_refused() raises:
    """A row the guard cannot name (NULL key) or compare (NULL version) is
    refused by name, before any update."""
    var rt = _new_rt()
    ref reactor = rt.reactor()
    var want = List[String]()
    want.append("DueQueue.claim_next: a due row of outbox has a NULL id")
    want.append("DueQueue.claim_next: a due row of outbox has a NULL version")
    for col in range(2):
        var db = PgDb()
        var rows = List[DbRow]()
        rows.append(_null_row(col))
        _script(db, rows^)
        var raised = False
        try:
            _ = _queue().claim_next[RT](db, reactor, NOW, LEASE)
        except e:
            raised = True
            assert_equal(String(e), want[col])
        assert_true(raised, "the NULL column was refused")
        assert_equal(len(db.log), 1, "only the read ran")


# =============================================================================
# The release
# =============================================================================


def test_a_release_applies_its_updates_and_the_next_due_time() raises:
    """A release by the holder sets its updates and the next due time and bumps
    the version, guarded on the version its claim wrote."""
    var rt = _new_rt()
    ref reactor = rt.reactor()
    var db = PgDb()
    db.exec_rets.append(1)
    var ups = List[DbColVal]()
    ups.append(DbColVal.bind("state", DbValue.text("failed")))
    var ok = _queue().release[RT](
        db, reactor, _claim_of("a", 5), ups, Optional[Int64](Int64(6_000_000))
    )
    assert_true(ok, "the holder's release applies")
    var want = List[String]()
    want.append(
        "execute UPDATE outbox SET state = $1, due_at = $2, version = version + 1 WHERE id = $3 AND version = $4 [1=failed,3=6000000,1=a,3=5]"
    )
    _expect_log(db.log, want)


def test_a_release_with_no_next_due_time_takes_the_row_out_of_the_queue() raises:
    """With no next due time the due column is set NULL, which no claim reads."""
    var rt = _new_rt()
    ref reactor = rt.reactor()
    var db = SqliteDb()
    db.exec_rets.append(1)
    var ok = _queue().release[RT](
        db, reactor, _claim_of("a", 5), List[DbColVal](), Optional[Int64]()
    )
    assert_true(ok, "the holder's release applies")
    var want = List[String]()
    want.append(
        "execute UPDATE outbox SET due_at = ?1, version = version + 1 WHERE id = ?2 AND version = ?3 [3~,1=a,3=5]"
    )
    _expect_log(db.log, want)


def test_a_stale_release_changes_nothing() raises:
    """The claim's lease lapsed and another claimant took the row, so the row's
    version is no longer the one this claim wrote: the update changes nothing
    and the release answers False."""
    var rt = _new_rt()
    ref reactor = rt.reactor()
    var db = PgDb()
    db.exec_rets.append(0)
    var ups = List[DbColVal]()
    ups.append(DbColVal.bind("state", DbValue.text("sent")))
    var ok = _queue().release[RT](db, reactor, _claim_of("a", 5), ups, Optional[Int64]())
    assert_false(ok, "a stale release does not apply")
    assert_equal(len(db.log), 1, "one guarded update, nothing else")


def test_a_release_may_not_set_the_due_or_version_column() raises:
    """The release owns the due time and the version; an update naming either
    is refused by name and nothing is written."""
    var rt = _new_rt()
    ref reactor = rt.reactor()
    var db = PgDb()
    var want = List[String]()
    want.append(
        "DueQueue.release: updates may not set \"due_at\"; the release sets the due time and the version"
    )
    want.append(
        "DueQueue.release: updates may not set \"version\"; the release sets the due time and the version"
    )
    var cols = List[String]()
    cols.append("due_at")
    cols.append("version")
    for i in range(2):
        var ups = List[DbColVal]()
        ups.append(DbColVal.bind("state", DbValue.text("sent")))
        ups.append(DbColVal.bind(cols[i], DbValue.int8(1)))
        var raised = False
        try:
            _ = _queue().release[RT](db, reactor, _claim_of("a", 5), ups, Optional[Int64]())
        except e:
            raised = True
            assert_equal(String(e), want[i])
        assert_true(raised, "the update of " + cols[i] + " was refused")
    assert_equal(len(db.log), 0, "nothing was written")


def main() raises:
    test_the_earliest_due_row_is_claimed_first_on_postgres()
    test_the_earliest_due_row_is_claimed_first_on_sqlite()
    test_no_due_row_claims_nothing()
    test_two_claimants_of_one_row_one_wins()
    test_a_claimant_that_loses_every_candidate_gets_none()
    test_a_claim_asks_for_at_most_the_candidate_count()
    test_an_integer_key_is_guarded_as_an_integer()
    test_a_lease_that_is_not_positive_is_refused()
    test_a_lease_end_past_int64_is_refused()
    test_a_due_row_with_a_null_key_or_version_is_refused()
    test_a_release_applies_its_updates_and_the_next_due_time()
    test_a_release_with_no_next_due_time_takes_the_row_out_of_the_queue()
    test_a_stale_release_changes_nothing()
    test_a_release_may_not_set_the_due_or_version_column()
    print("PASS test_due_claim")
