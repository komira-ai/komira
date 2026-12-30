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
# connections at once, every one driven on the reactor the caller passes, on
# the calling thread (docs/design/work_stealing_runtime.md, "A library never
# picks or starts a runtime": no thread and no runtime of its own): connection
# w reads splits w, w + n, ..., each in a transaction of its own (BEGIN ...
# READ ONLY, SET TRANSACTION SNAPSHOT '<id>', the COPY, COMMIT). Every login
# is asked of the login source before any connection is made, and every
# connection is made before any split begins. The COPYs run at once and are
# read as their data comes; each is read until it has nothing more before the
# reactor is waited on, and again after any statement that waited on it, since
# such a statement can take another COPY's readiness event. A failed split is
# kept with that split and stops every connection before its next split; when
# every connection has ended, the failure of the earliest split that failed is
# raised, else the batches are returned in split order. The coordinator's
# transaction is the caller's: it COMMITs only after this returns.
#
# `_check_partition_column` and `_describe_bounds` are the partition checks of
# a probe (DATABASE_PARTITION_UNSUPPORTED).
# =============================================================================

from arrow.record_batch import RecordBatch
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from containers.slab import Slab
from db_postgres.wire.connection import PgConnection
from db_postgres.wire.pg_config import PgSite
from db_postgres.wire.pg_copy_frame import (
    PG_COPY_BATCH,
    PG_COPY_PENDING,
    PG_COPY_READY,
)
from db_postgres.wire.pg_copy_op import PgCopyOutOp, pg_describe_columns
from db_postgres.wire.pg_copy_types import (
    PG_COL_BIGINT,
    PG_COL_INTEGER,
    PG_COL_SMALLINT,
    PgCopyColumn,
)
from db_source import DATABASE_PARTITION_UNSUPPORTED

from db_source_postgres.postgres_arrow import pg_batch_to_record_batch
from db_source_postgres.postgres_connect import (
    POSTGRES_SCAN_BATCH_ROWS,
    _Target,
    _connect_as,
    _keep_last,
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


def _describe_bounds[
    RT: Runtime
](
    mut conn: PgConnection,
    mut reactor: Reactor[RT.Sink],
    target: _Target,
    partition: PgPartition,
) raises:
    """Parse and Describe the MIN/MAX statement of the partition column, which
    reads the query as a subquery as every range's COPY does: a query that
    cannot be one is refused here, with the server's SQLSTATE and not its
    text."""
    var site = target.site()
    try:
        _ = pg_describe_columns[RT](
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


def _first_row[
    RT: Runtime
](
    mut conn: PgConnection, mut reactor: Reactor[RT.Sink], sql: String, width: Int
) raises -> List[Optional[String]]:
    """The first `width` text values of the first row `sql` answers; every
    value None when it answers no row or fewer columns."""
    var rows = conn.query[RT](reactor, sql)
    var out = List[Optional[String]]()
    for c in range(width):
        if rows.__len__() > 0 and c < rows.row(0).col_count():
            out.append(rows.row(0).get_opt_text(c))
        else:
            out.append(None)
    return out^


def _table_copies[
    RT: Runtime
](
    mut conn: PgConnection,
    mut reactor: Reactor[RT.Sink],
    target: _Target,
    names: List[String],
) raises -> List[String]:
    """The COPY of each ctid split of the table, from its kind and pages in
    `pg_class` (inside the coordinator's transaction)."""
    var row = _first_row[RT](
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


def _partition_copies[
    RT: Runtime
](
    mut conn: PgConnection,
    mut reactor: Reactor[RT.Sink],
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
        var row = _first_row[RT](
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


def _export_snapshot[
    RT: Runtime
](
    mut conn: PgConnection, mut reactor: Reactor[RT.Sink], site: PgSite
) raises -> String:
    """The id of the snapshot the coordinator's transaction exports. An answer
    that is not a snapshot id is never written into another statement."""
    var row = _first_row[RT](conn, reactor, String(PG_EXPORT_SNAPSHOT), 1)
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


struct _SplitOut(Movable):
    """What one split read: its batches, or the refusal it failed with ("" for
    none)."""

    var batches: Slab[RecordBatch]
    var error: String

    def __init__(out self):
        self.batches = Slab[RecordBatch]()
        self.error = String("")


struct _SplitConn(Movable):
    """One split connection. Its login, asked for before any connection is
    made, until it connects; then the connection while no COPY runs on it, or
    the COPY op that owns it while one does, with the op's last status. It
    reads split `split` (then `split` plus the connection count, ...);
    `stage` names the step a failure happened at."""

    var login: Optional[PgLogin]
    var conn: Optional[PgConnection]
    var op: Optional[PgCopyOutOp]
    var status: UInt8
    var split: Int
    var stage: String

    def __init__(out self, var login: PgLogin, split: Int):
        self.login = Optional[PgLogin](login^)
        self.conn = None
        self.op = None
        self.status = PG_COPY_PENDING
        self.split = split
        self.stage = String("connect")


def _begin_split[
    RT: Runtime
](
    mut c: _SplitConn,
    mut reactor: Reactor[RT.Sink],
    snapshot: String,
    copies: List[String],
    columns: List[PgCopyColumn],
) raises:
    """Begin split `c.split` on `c`'s idle connection: BEGIN ... READ ONLY and
    SET TRANSACTION SNAPSHOT, then start its COPY, which then owns the
    connection."""
    c.stage = String("begin")
    _ = c.conn.value().execute[RT](reactor, String(PG_BEGIN_READ_ONLY))
    c.stage = String("snapshot")
    _ = c.conn.value().execute[RT](reactor, pg_set_snapshot_sql(snapshot))
    c.stage = String("copy")
    c.op = PgCopyOutOp(c.conn.take(), columns.copy(), POSTGRES_SCAN_BATCH_ROWS)
    c.status = c.op.value().start[RT](reactor, copies[c.split])


def _advance[
    RT: Runtime
](
    mut c: _SplitConn,
    mut reactor: Reactor[RT.Sink],
    mut outs: Slab[_SplitOut],
    end: Int,
    snapshot: String,
    copies: List[String],
    columns: List[PgCopyColumn],
    connections: Int,
) raises -> Bool:
    """Read on `c`'s COPY until it has nothing more to read now, its batches
    going to its split's `outs`. When its split ends, COMMIT it and begin the
    connection's next split while that split is before `end` (else the
    connection closes). False when the COPY waits for data; true when the
    split ended, as it then ran statements that wait on the reactor, which
    can take a readiness event of another connection's COPY. A failed COPY
    raises the text its frame holds."""
    var polled = False
    while True:
        if c.status == PG_COPY_BATCH:
            outs[c.split].batches.append(
                pg_batch_to_record_batch(c.op.value().take_batch(), columns)
            )
            c.status = c.op.value().poll[RT](reactor)
        elif c.status == PG_COPY_PENDING:
            if polled:
                return False
            polled = True
            c.status = c.op.value().poll[RT](reactor)
        elif c.status == PG_COPY_READY:
            break
        else:
            raise Error(c.op.value().err_text())
    _keep_last(c.op.value(), columns, outs[c.split].batches)
    c.conn = c.op.value().into_connection()
    c.op = None
    c.stage = String("commit")
    _ = c.conn.value().execute[RT](reactor, String(PG_COMMIT))
    c.split += connections
    if c.split >= end:
        c.conn.value().close()
        c.conn = None
        return True
    _begin_split[RT](c, reactor, snapshot, copies, columns)
    return True


def _fail(
    mut c: _SplitConn,
    mut outs: Slab[_SplitOut],
    text: String,
    target: _Target,
    credential: String,
):
    """Keep `text`, the failure of `c` at `c.stage`, with the split it read
    (refused as `pg_remap_error` says, or as `_connect_as` named it already),
    and drop the connection and its COPY."""
    var kept = text.copy()
    if c.stage != String("connect"):
        kept = String(pg_remap_error(text, target.site(), c.stage, credential))
    outs[c.split].error = kept^
    c.op = None
    c.conn = None


def _read_splits[
    L: PgLoginSource, RT: Runtime
](
    logins: L,
    connections: Int,
    target: _Target,
    credential: String,
    snapshot: String,
    copies: List[String],
    columns: List[PgCopyColumn],
    mut reactor: Reactor[RT.Sink],
) raises -> Slab[RecordBatch]:
    """Read `copies`, the splits of one scan, on `min(len(copies),
    connections)` connections at once, each importing `snapshot`, all driven
    on the caller's `reactor` on the calling thread; the batches in split
    order. The logins are asked for first, then every connection is made,
    then each begins its first split, and every COPY is read as its data
    comes. Every COPY is read until it has nothing more before the reactor is
    waited on, and again after any statement that waited on it, so a
    readiness event a statement took is never needed. A failure keeps its
    split's refusal and stops every connection from beginning another split
    (`end`, the first split no connection begins, drops to 0); the COPYs
    that run go on to their COMMIT.

    Raises:
        The refusal of the earliest split that failed, once every connection
        has ended.
    """
    var n = pg_split_worker_count(len(copies), connections)
    var conns = Slab[_SplitConn]()
    for w in range(n):
        conns.append(_SplitConn(logins.login(credential, target.location()), w))
    var outs = Slab[_SplitOut]()
    for _ in range(len(copies)):
        outs.append(_SplitOut())
    var end = len(copies)
    for w in range(n):
        try:
            conns[w].conn = _connect_as[RT](
                conns[w].login.take(), reactor, target, credential
            )
        except e:
            _fail(conns[w], outs, String(e), target, credential)
            end = 0
            break
    for w in range(n):
        if w >= end:
            break
        try:
            _begin_split[RT](conns[w], reactor, snapshot, copies, columns)
        except e:
            _fail(conns[w], outs, String(e), target, credential)
            end = 0
    while True:
        var reading = False
        var waited = False
        for w in range(n):
            if not conns[w].op:
                continue
            reading = True
            try:
                if _advance[RT](
                    conns[w], reactor, outs, end, snapshot, copies, columns, n
                ):
                    waited = True
            except e:
                _fail(conns[w], outs, String(e), target, credential)
                end = 0
                waited = True
        if not reading:
            break
        if not waited:
            _ = reactor.poll_completions(timeout_us=Int32(-1))
    for w in range(n):
        if conns[w].conn:
            conns[w].conn.value().close()
    for i in range(len(outs)):
        if len(outs[i].error.as_bytes()) > 0:
            raise Error(outs[i].error)
    var batches = Slab[RecordBatch]()
    for i in range(len(outs)):
        batches.extend(outs[i].batches)
    return batches^
