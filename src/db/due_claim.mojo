# =============================================================================
# db/due_claim.mojo -- claim the next due row of a table, ordered by a time
#   column, under a lease, and release it by a compare-and-set.
# =============================================================================
#
# A queue table (an outbox, a retry list) holds one row per piece of work and
# three columns this file reads and writes:
#
#   key      the row's primary key, guarded with the logical type the read
#            hands back (TEXT, INT8 or UUID on the SQL drivers; TEXT or INT8
#            on the Firestore driver);
#   due      INT8 microseconds since the Unix epoch: the row is due when
#            `due <= now`. NULL means "not queued": no claim ever sees it, so
#            a row whose work is finished leaves the queue by having its due
#            column set to NULL;
#   version  INT8, bumped by one on every write this file makes. It is the
#            compare-and-set token: a claim returns the version it wrote, and
#            only a release carrying that version applies.
#
# THE CLAIM (`DueQueue.claim_next`) reads up to `DUE_CLAIM_CANDIDATES` due rows,
# earliest due first, then tries them in that order with one conditional update
# each: `SET due = now + lease, version = version + 1 WHERE key = k AND version
# = v`. The first update that changes a row wins it; an update that changes
# nothing lost that row to another claimant (or to a release), and the next
# candidate is tried. So of two claimants that read one row, exactly one wins
# it: the database applies one of the two updates, and the other finds the
# version moved.
#
# THE LEASE IS THE DUE COLUMN. A claim pushes the row's due time to the end of
# its lease, so a row under a live lease is not due and no claim sees it; once
# the lease has lapsed the row is due again and the next claim takes it, with
# no reaper. A claimant that crashed costs its row one lease.
#
# THE RELEASE (`DueQueue.release`) is `SET <updates>, due = <next due or NULL>,
# version = version + 1 WHERE key = k AND version = <the claim's version>`. A
# claimant whose lease lapsed and whose row was claimed again holds a stale
# version: its release changes nothing and answers False, and the new holder's
# claim stands.
#
# Times are the caller's: `now_us` is passed in (an injected clock), never read
# here, so the same rows answer the same way in every test.
#
# Every operation is one of `Database`'s neutral structured ops, so the claim
# runs unchanged on every backend: the SQL drivers (SQLite, Postgres) render
# them through sql_neutral_ops.mojo, and a document backend runs them natively.
# The shapes are kept inside what every backend evaluates: the read is one
# range predicate on the due column ordered by that column (no composite index
# on Firestore), and each guard is two equalities, the key and the version.
#
# Encapsulation: String / DbValue / DbColVal in, `DueClaim` / Bool out; no
# pointer crosses the surface.
# =============================================================================

from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime

from db.database import Database
from db.db_row import DbRow
from db.db_value import DbValue, LOGICAL_INT8
from db.neutral_ops import DbColVal, Filter, Order, Pred


comptime DUE_CLAIM_CANDIDATES: Int = 8
"""How many due rows one claim reads and tries, earliest first. A claimant that
loses every one of them to other claimants answers None; its next call reads
again. It bounds one call to one read and at most this many updates."""

comptime _INT64_MAX: Int64 = 9223372036854775807


struct DueClaim(Copyable, Movable):
    """A row a claimant holds until `lease_until_us`.

    `key` is the row's primary key, `version` the version the claim wrote (the
    token `DueQueue.release` must carry), `lease_until_us` the due time the
    claim wrote (now + lease). `row` is the row as the claim read it: the key,
    the version before the claim, then the queue's `cols` in their order (so
    `row.column_index(name)` finds each)."""

    var key: DbValue
    var version: Int64
    var lease_until_us: Int64
    var row: DbRow

    def __init__(
        out self,
        var key: DbValue,
        version: Int64,
        lease_until_us: Int64,
        var row: DbRow,
    ):
        self.key = key^
        self.version = version
        self.lease_until_us = lease_until_us
        self.row = row^


struct DueQueue(Copyable, Movable):
    """A table read as a queue: rows ordered by the INT8 microsecond column
    `due_col`, claimed under a lease and released by a compare-and-set on the
    INT8 column `version_col` (see the file header). `cols` are the further
    columns a claim reads and hands back in `DueClaim.row`."""

    var table: String
    var key_col: String
    var due_col: String
    var version_col: String
    var cols: List[String]

    def __init__(
        out self,
        var table: String,
        var key_col: String,
        var due_col: String,
        var version_col: String,
        var cols: List[String],
    ):
        self.table = table^
        self.key_col = key_col^
        self.due_col = due_col^
        self.version_col = version_col^
        self.cols = cols^

    def claim_next[
        RT: Runtime, DB: Database
    ](
        self,
        mut db: DB,
        mut reactor: Reactor[RT.Sink],
        now_us: Int64,
        lease_us: Int64,
    ) raises -> Optional[DueClaim]:
        """Claim the row with the earliest due time at or before `now_us` for
        `lease_us` microseconds: its due time becomes `now_us + lease_us` and
        its version goes up by one. None when no row is due, or when other
        claimants won every candidate read (see `DUE_CLAIM_CANDIDATES`).

        Raises when `lease_us` is not positive (a claim that leaves the row due
        would let the next claimant take it at once) or `now_us + lease_us`
        does not fit an Int64, and when a candidate's key or version is NULL
        (the table is not a queue this file can guard)."""
        if lease_us <= 0:
            raise Error(
                String("DueQueue.claim_next: the lease must be positive, got ")
                + String(Int(lease_us))
                + String(" us")
            )
        if now_us > _INT64_MAX - lease_us:
            raise Error(
                String("DueQueue.claim_next: now ")
                + String(Int(now_us))
                + String(" us plus the lease ")
                + String(Int(lease_us))
                + String(" us does not fit an Int64")
            )
        var lease_until = now_us + lease_us
        var read_cols = List[String]()
        read_cols.append(self.key_col)
        read_cols.append(self.version_col)
        for i in range(len(self.cols)):
            read_cols.append(self.cols[i])
        var order = List[Order]()
        order.append(Order.asc(self.due_col))
        var due = db.query_rows[RT](
            reactor,
            self.table,
            read_cols,
            Filter.just(Pred.le(self.due_col, DbValue.int8(now_us))),
            order,
            Optional[UInt32](UInt32(DUE_CLAIM_CANDIDATES)),
        )
        for i in range(due.__len__()):
            ref r = due.row(i)
            var key = self._key_of(r)
            var read_version = self._version_of(r)
            var sets = List[DbColVal]()
            sets.append(DbColVal.bind(self.due_col, DbValue.int8(lease_until)))
            var won = db.conditional_update[RT](
                reactor,
                self.table,
                self._guard(key, read_version),
                sets,
                False,
                Optional[String](self.version_col),
                List[String](),
            )
            if won > 0:
                return Optional[DueClaim](
                    DueClaim(key^, read_version + 1, lease_until, r.copy())
                )
        return Optional[DueClaim]()

    def release[
        RT: Runtime, DB: Database
    ](
        self,
        mut db: DB,
        mut reactor: Reactor[RT.Sink],
        claim: DueClaim,
        updates: List[DbColVal],
        next_due_us: Optional[Int64],
    ) raises -> Bool:
        """End `claim`: apply `updates`, set the due time to `next_due_us`
        (None: NULL, the row leaves the queue), and bump the version, all only
        if the row still carries the claim's version. True when the release
        applied; False when it changed nothing because the row was claimed or
        released again since (a stale claim) or is gone.

        Raises when `updates` sets the due or version column itself (this
        call owns both)."""
        for i in range(len(updates)):
            if updates[i].col == self.due_col or updates[i].col == self.version_col:
                raise Error(
                    String("DueQueue.release: updates may not set \"")
                    + updates[i].col
                    + String("\"; the release sets the due time and the version")
                )
        var sets = List[DbColVal]()
        for i in range(len(updates)):
            sets.append(updates[i].copy())
        if next_due_us:
            sets.append(DbColVal.bind(self.due_col, DbValue.int8(next_due_us.value())))
        else:
            sets.append(DbColVal.bind(self.due_col, DbValue.null(LOGICAL_INT8)))
        var applied = db.conditional_update[RT](
            reactor,
            self.table,
            self._guard(claim.key, claim.version),
            sets,
            False,
            Optional[String](self.version_col),
            List[String](),
        )
        return applied > 0

    def _guard(self, key: DbValue, version: Int64) -> Filter:
        """`key_col = key AND version_col = version`: the row, at the version
        the caller read or wrote."""
        var preds = List[Pred]()
        preds.append(Pred.eq(self.key_col, key.copy()))
        preds.append(Pred.eq(self.version_col, DbValue.int8(version)))
        return Filter.all_of(preds^)

    def _key_of(self, r: DbRow) raises -> DbValue:
        """Column 0 of a claim's read, the key, as the value the guard binds."""
        if r.is_null(0):
            raise Error(
                String("DueQueue.claim_next: a due row of ")
                + self.table
                + String(" has a NULL ")
                + self.key_col
            )
        return DbValue(r.logical_type(0), False, r.get_text(0))

    def _version_of(self, r: DbRow) raises -> Int64:
        """Column 1 of a claim's read, the version."""
        if r.is_null(1):
            raise Error(
                String("DueQueue.claim_next: a due row of ")
                + self.table
                + String(" has a NULL ")
                + self.version_col
            )
        return r.get_int8(1)
