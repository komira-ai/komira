# =============================================================================
# postgres_split_read — the splits of one open, and reading several at once.
# =============================================================================
#
# docs/design/database_source.md, "One snapshot per scan" and "Parallel
# reads". Inside the coordinator's transaction:
#
#   _table_copies       asks `pg_class` for the table's kind and pages and
#                       gives the COPY of each ctid split (postgres_split.mojo)
#   _partition_copies   gives the COPY of each range of a query's partition
#                       column, reading the column's MIN and MAX first when
#                       the params give no range
#   _export_snapshot    runs `SELECT pg_export_snapshot()` and checks the id
#
# `_read_splits` then reads the splits on up to `min(splits, connections)`
# connections at once, each on a thread of its own (`fork_join`): connection w
# reads splits w, w + n, ..., each in a transaction of its own (BEGIN ... READ
# ONLY, SET TRANSACTION SNAPSHOT '<id>', the COPY, COMMIT). Every login is
# asked of the login source before any thread starts. A failed split is kept
# with that split and stops every connection before its next split; when
# every thread has ended, the failure of the earliest split that failed is
# raised, else the batches are returned in split order. The coordinator's
# transaction is the caller's: it COMMITs only after this returns.
#
# `_check_partition_column` and `_describe_bounds` are the partition checks of
# a probe (DATABASE_PARTITION_UNSUPPORTED).
# =============================================================================

from std.memory import Pointer

from arrow.record_batch import RecordBatch
from async_rt.ops.waker_sink import NoopSink
from atomic_alias import AtomicI64
from containers.slab import Slab
from db_postgres.wire.connection import PgConnection
from db_postgres.wire.pg_config import PgSite
from db_postgres.wire.pg_copy_op import pg_describe_columns
from db_postgres.wire.pg_copy_types import (
    PG_COL_BIGINT,
    PG_COL_INTEGER,
    PG_COL_SMALLINT,
    PgCopyColumn,
)
from db_source import DATABASE_PARTITION_UNSUPPORTED
from fork_join import ForkJoinBody, fork_join

from db_source_postgres.postgres_connect import (
    _RT,
    _RX,
    _Target,
    _connect_as,
    _copy_into,
)
from db_source_postgres.postgres_errors import pg_remap_error, pg_sqlstate_of
from db_source_postgres.postgres_login import PgLogin, PgLoginSource
from db_source_postgres.postgres_split import (
    PG_PAGES_PER_SPLIT,
    PgPartition,
    pg_partition_count,
    pg_split_worker_count,
    pg_table_split_count,
)
from db_source_postgres.postgres_sql import (
    PG_BEGIN_READ_ONLY,
    PG_COMMIT,
    PG_EXPORT_SNAPSHOT,
    pg_copy_partition_sql,
    pg_copy_query_sql,
    pg_copy_table_split_sql,
    pg_copy_table_sql,
    pg_is_snapshot_id,
    pg_partition_bounds_sql,
    pg_set_snapshot_sql,
    pg_table_pages_sql,
)

comptime _STORAGE_MALFORMED = "STORAGE_MALFORMED"

comptime _I128 = DType.int128

# -----------------------------------------------------------------------------
# The partition column, and the bounds of its ranges
# -----------------------------------------------------------------------------


def _check_partition_column(
    columns: List[PgCopyColumn], partition: PgPartition, site: PgSite
) raises:
    """`partition.column` is a column of the query's result of an integer type
    (smallint, integer or bigint)."""
    var fields = String("column=") + partition.column
    for i in range(len(columns)):
        if columns[i].name == partition.column:
            var kind = columns[i].kind
            if (
                kind != PG_COL_SMALLINT
                and kind != PG_COL_INTEGER
                and kind != PG_COL_BIGINT
            ):
                raise Error(
                    site.message(
                        String(DATABASE_PARTITION_UNSUPPORTED),
                        String("describe"),
                        fields,
                        reason=String(
                            "partition_on needs an integer column (smallint,"
                            " integer or bigint), and the column's type oid is "
                        )
                        + String(columns[i].oid),
                    )
                )
            return
    raise Error(
        site.message(
            String(DATABASE_PARTITION_UNSUPPORTED),
            String("describe"),
            fields,
            reason=String("partition_on names no column of the query's result"),
        )
    )


def _describe_bounds(
    mut conn: PgConnection,
    mut reactor: _RX,
    target: _Target,
    partition: PgPartition,
) raises:
    """Parse and Describe the MIN/MAX statement of the partition column, which
    reads the query as a subquery as every range's COPY does: a query that
    cannot be one is refused here, with the server's SQLSTATE and not its
    text."""
    var site = target.site()
    try:
        _ = pg_describe_columns[_RT](
            conn,
            reactor,
            pg_partition_bounds_sql(target.sql, partition.column),
        )
    except e:
        var fields = String("column=") + partition.column
        var state = pg_sqlstate_of(String(e))
        if len(state.as_bytes()) == 0:
            raise pg_remap_error(String(e), site, String("describe"), String(""))
        raise Error(
            site.message(
                String(DATABASE_PARTITION_UNSUPPORTED),
                String("describe"),
                fields + String(" sqlstate=") + state,
                reason=String(
                    "partition_on reads the query as SELECT * FROM (<query>)"
                    " AS p, and Postgres cannot prepare it so: write the query"
                    " as one SELECT"
                ),
            )
        )


def _parse_i64(text: Optional[String]) -> Optional[Int64]:
    """The int64 `text` spells in decimal (an optional `-`, then digits), or
    None for a NULL, an empty text, any other character or a value outside
    int64."""
    if not text:
        return None
    var b = text.value().as_bytes()
    var n = len(b)
    if n == 0:
        return None
    var negative = b[0] == UInt8(ord("-"))
    var start = 1 if negative else 0
    if start == n:
        return None
    var limit = Int64.MAX.cast[_I128]()
    if negative:
        limit += Scalar[_I128](1)
    var value = Scalar[_I128](0)
    for i in range(start, n):
        var c = b[i]
        if c < UInt8(ord("0")) or c > UInt8(ord("9")):
            return None
        value = value * Scalar[_I128](10) + (c - UInt8(ord("0"))).cast[_I128]()
        if value > limit:
            return None
    if negative:
        value = -value
    return value.cast[DType.int64]()


# -----------------------------------------------------------------------------
# The splits of one open
# -----------------------------------------------------------------------------


def _first_row(
    mut conn: PgConnection, mut reactor: _RX, sql: String, width: Int
) raises -> List[Optional[String]]:
    """The first `width` text values of the first row `sql` answers; every
    value None when it answers no row or fewer columns."""
    var rows = conn.query[_RT](reactor, sql)
    var out = List[Optional[String]]()
    for c in range(width):
        if rows.__len__() > 0 and c < rows.row(0).col_count():
            out.append(rows.row(0).get_opt_text(c))
        else:
            out.append(None)
    return out^


def _table_copies(
    mut conn: PgConnection,
    mut reactor: _RX,
    target: _Target,
    names: List[String],
) raises -> List[String]:
    """The COPY of each ctid split of the table, from its kind and pages in
    `pg_class` (inside the coordinator's transaction)."""
    var row = _first_row(
        conn, reactor, pg_table_pages_sql(target.schema, target.table), 2
    )
    var relkind = String("")
    if row[0]:
        relkind = row[0].value()
    var pages = _parse_i64(row[1])
    var count = 1
    if pages:
        count = pg_table_split_count(relkind, pages.value())
    var out = List[String]()
    if count == 1:
        out.append(pg_copy_table_sql(target.schema, target.table, names, -1))
        return out^
    for i in range(count):
        var end = (i + 1) * PG_PAGES_PER_SPLIT
        if i == count - 1:
            end = -1
        out.append(
            pg_copy_table_split_sql(
                target.schema, target.table, names, i * PG_PAGES_PER_SPLIT, end
            )
        )
    return out^


def _partition_copies(
    mut conn: PgConnection,
    mut reactor: _RX,
    target: _Target,
    partition: PgPartition,
) raises -> List[String]:
    """The COPY of each range of the query's partition column: between the
    params' `partition_lo` and `partition_hi`, or the column's MIN and MAX in
    the query's result (inside the coordinator's transaction). A NULL or
    non-integer bound reads the query in one range."""
    var lo = partition.lo
    var hi = partition.hi
    if not lo:
        var row = _first_row(
            conn,
            reactor,
            pg_partition_bounds_sql(target.sql, partition.column),
            2,
        )
        lo = _parse_i64(row[0])
        hi = _parse_i64(row[1])
    var out = List[String]()
    if not lo or not hi or lo.value() > hi.value():
        out.append(pg_copy_query_sql(target.sql))
        return out^
    var count = pg_partition_count(lo.value(), hi.value(), partition.num)
    for i in range(count):
        out.append(
            pg_copy_partition_sql(
                target.sql,
                partition.column,
                lo.value(),
                hi.value(),
                count,
                i,
            )
        )
    return out^


def _export_snapshot(
    mut conn: PgConnection, mut reactor: _RX, site: PgSite
) raises -> String:
    """The id of the snapshot the coordinator's transaction exports. An answer
    that is not a snapshot id is never written into another statement."""
    var row = _first_row(conn, reactor, String(PG_EXPORT_SNAPSHOT), 1)
    if not row[0] or not pg_is_snapshot_id(row[0].value()):
        raise Error(
            site.message(
                String(_STORAGE_MALFORMED),
                String("snapshot"),
                reason=String(
                    "the server's answer to pg_export_snapshot() is not a"
                    " snapshot id"
                ),
            )
        )
    return row[0].value()


struct _WorkerLogin(Movable):
    """The login one split connection connects with, asked of the login
    source on the calling thread; the connection's thread takes it."""

    var login: Optional[PgLogin]

    def __init__(out self, var login: PgLogin):
        self.login = Optional[PgLogin](login^)


struct _SplitOut(Movable):
    """What one split read: its batches, or the refusal it failed with ("" for
    none)."""

    var batches: Slab[RecordBatch]
    var error: String

    def __init__(out self):
        self.batches = Slab[RecordBatch]()
        self.error = String("")


struct _SplitReads[
    lo: MutOrigin, oo: MutOrigin, so: MutOrigin
](ForkJoinBody):
    """The body of the split connections: thread `tid` connects with login
    `tid` and reads splits tid, tid + n, ... (n the thread count), each in a
    transaction of its own that imports `snapshot` before its COPY."""

    # SAFETY: the three fields borrow `_read_splits`' locals with concrete
    # origins; that frame outlives every thread because `fork_join` joins
    # inside it. `run` mutates through an immutably borrowed `self`, which is
    # sound because thread `tid` alone touches `logins[tid]` and the `outs`
    # of the splits it reads (no two threads read one split, and both slabs
    # are filled before the threads start, so neither moves), and `stop` is
    # an atomic.
    var logins: Pointer[Slab[_WorkerLogin], Self.lo]
    var outs: Pointer[Slab[_SplitOut], Self.oo]
    var stop: Pointer[AtomicI64, Self.so]
    var target: _Target
    var credential: String
    var snapshot: String
    var copies: List[String]
    var columns: List[PgCopyColumn]
    var threads: Int

    def __init__(
        out self,
        logins: Pointer[Slab[_WorkerLogin], Self.lo],
        outs: Pointer[Slab[_SplitOut], Self.oo],
        stop: Pointer[AtomicI64, Self.so],
        target: _Target,
        credential: String,
        snapshot: String,
        copies: List[String],
        columns: List[PgCopyColumn],
        threads: Int,
    ):
        self.logins = logins
        self.outs = outs
        self.stop = stop
        self.target = target.copy()
        self.credential = credential.copy()
        self.snapshot = snapshot.copy()
        self.copies = copies.copy()
        self.columns = columns.copy()
        self.threads = threads

    def run(self, tid: Int) raises:
        """Read this thread's splits. Nothing is raised: a failure is kept in
        the `outs` of the split it happened in, and `stop` keeps every thread
        from starting another split."""
        var split = tid
        var stage = String("connect")
        try:
            self._read(tid, split, stage)
        except e:
            var text = String(e)
            if stage != String("connect"):
                text = String(
                    pg_remap_error(
                        text, self.target.site(), stage, self.credential
                    )
                )
            self.outs[][split].error = text^
            _ = self.stop[].fetch_add(Int64(1))

    def _read(self, tid: Int, mut split: Int, mut stage: String) raises:
        """Connect with login `tid` and read the splits from `split` on, one
        in `threads`, until they end or `stop` is set; `split` and `stage`
        say where a failure happened. A failure to connect is raised as
        `_connect_as` names it, any other as the client raised it."""
        var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        var login = self.logins[][tid].login.take()
        var conn = _connect_as(login, reactor, self.target, self.credential)
        while split < len(self.copies) and self.stop[].load() == Int64(0):
            stage = String("begin")
            _ = conn.execute[_RT](reactor, String(PG_BEGIN_READ_ONLY))
            stage = String("snapshot")
            _ = conn.execute[_RT](reactor, pg_set_snapshot_sql(self.snapshot))
            stage = String("copy")
            var batches = Slab[RecordBatch]()
            conn = _copy_into(
                conn^, reactor, self.copies[split], self.columns, batches
            )
            stage = String("commit")
            _ = conn.execute[_RT](reactor, String(PG_COMMIT))
            self.outs[][split].batches = batches^
            split += self.threads
        conn.close()


def _read_splits[
    L: PgLoginSource
](
    logins: L,
    connections: Int,
    target: _Target,
    credential: String,
    snapshot: String,
    copies: List[String],
    columns: List[PgCopyColumn],
) raises -> Slab[RecordBatch]:
    """Read `copies`, the splits of one scan, on `min(len(copies),
    connections)` connections at once, each importing `snapshot`; the batches
    in split order. The logins are asked for here, before any thread starts.

    Raises:
        The refusal of the earliest split that failed, after every thread
        ended.
    """
    var threads = pg_split_worker_count(len(copies), connections)
    var worker_logins = Slab[_WorkerLogin]()
    for _ in range(threads):
        worker_logins.append(
            _WorkerLogin(logins.login(credential, target.location()))
        )
    var outs = Slab[_SplitOut]()
    for _ in range(len(copies)):
        outs.append(_SplitOut())
    var stop = AtomicI64(Int64(0))
    var body = _SplitReads(
        Pointer(to=worker_logins),
        Pointer(to=outs),
        Pointer(to=stop),
        target,
        credential,
        snapshot,
        copies,
        columns,
        threads,
    )
    fork_join(body, threads)
    _ = body^
    var batches = Slab[RecordBatch]()
    for i in range(len(outs)):
        if len(outs[i].error.as_bytes()) > 0:
            raise Error(outs[i].error)
    for i in range(len(outs)):
        batches.extend(outs[i].batches)
    return batches^
