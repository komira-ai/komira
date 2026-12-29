# =============================================================================
# postgres_connect — one connection of a Postgres scan: where it goes, how it
# logs in, and the statements every split shares.
# =============================================================================
#
# Every call drives its I/O on the reactor its caller passes, of the runtime
# `RT` the caller drives (docs/design/work_stealing_runtime.md, "A library
# never picks or starts a runtime"); none starts a runtime. `_rt_reactor`
# names the `Reactor[NoopSink]` a scan kind is handed as `RT`'s reactor.
#
# `_Target` is a binding's validated params: the server, the table or query,
# and the partition of a query. `_connect` asks the login source for the
# credential's login and connects; `_connect_as` connects with a login asked
# for already (a split connection's, asked before any connection). Both log in
# with SCRAM-SHA-256 over TLS and reveal the password only to the startup
# exchange, and raise a failure without the server's text (`pg_remap_error`).
# `_describe` reads the columns of the target's statement (Parse and Describe,
# nothing runs), `_projected` the columns a table scan reads, and `_copy_into`
# runs one binary COPY into batches of `POSTGRES_SCAN_BATCH_ROWS` rows.
# =============================================================================

from arrow.record_batch import RecordBatch
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from containers.slab import Slab
from db_postgres.wire.connection import PgConnection
from db_postgres.wire.pg_config import PgSite, PgTlsMode
from db_postgres.wire.pg_copy_frame import (
    PG_COPY_BATCH,
    PG_COPY_PENDING,
    PG_COPY_READY,
)
from db_postgres.wire.pg_copy_op import PgCopyOutOp, pg_describe_columns
from db_postgres.wire.pg_copy_types import PgCopyColumn, pg_copy_columns
from db_postgres.wire.pg_tls import pg_reactor_connect
from db_source import (
    DATABASE_QUERY_NOT_ONE_RESULT,
    DATABASE_SCHEMA_CHANGED,
    DATABASE_TABLE_NOT_FOUND,
    DB_PARAM_DATABASE,
    DB_PARAM_HOST,
    DB_PARAM_PORT,
    DB_PARAM_QUERY,
    DB_PARAM_SCHEMA,
    DB_PARAM_TABLE,
    DB_PARAM_TLS,
)
from scan_source.scan_params import ScanParams

from db_source_postgres.postgres_arrow import pg_batch_to_record_batch
from db_source_postgres.postgres_errors import pg_remap_error, pg_sqlstate_of
from db_source_postgres.postgres_login import PgLogin, PgLoginSource
from db_source_postgres.postgres_scan_binding import (
    POSTGRES_QUERY_KIND_NAME,
    _partition_from_params,
    postgres_location,
)
from db_source_postgres.postgres_split import PgPartition
from db_source_postgres.postgres_sql import pg_probe_table_sql


comptime POSTGRES_SCAN_BATCH_ROWS = 16384
"""The rows of one batch a scan reads."""


def _rt_reactor[
    RT: Runtime
](ref reactor: Reactor[NoopSink]) -> ref [reactor] Reactor[RT.Sink]:
    """`reactor`, the caller's, as the reactor of `RT`, the runtime the caller
    drives: the scan kind contract hands a `Reactor[NoopSink]`, and a runtime
    whose sink is another fails to compile here."""
    comptime assert (RT.Sink == NoopSink), (
        "db_source_postgres: the caller's runtime drives a Reactor[NoopSink]"
    )
    return rebind[Reactor[RT.Sink]](reactor)


# The SQLSTATEs that say a table, or the schema holding it, does not exist.
comptime _SQLSTATE_UNDEFINED_TABLE = "42P01"
comptime _SQLSTATE_INVALID_SCHEMA = "3F000"


struct _Target(Copyable, Movable):
    """Where a scan goes and what it reads: the validated params of a
    binding, and the partition of a query's (None for a table, and for a
    query with no partition params)."""

    var query: Bool
    var host: String
    var port: UInt16
    var database: String
    var tls: PgTlsMode
    var schema: String
    var table: String
    var sql: String
    var partition: Optional[PgPartition]

    def __init__(out self, query: Bool, params: ScanParams) raises:
        self.query = query
        self.host = params.get_str(String(DB_PARAM_HOST))
        self.port = UInt16(params.get_i64(String(DB_PARAM_PORT)))
        self.database = params.get_str(String(DB_PARAM_DATABASE))
        if params.get_str(String(DB_PARAM_TLS)) == String("require"):
            self.tls = PgTlsMode.require()
        else:
            self.tls = PgTlsMode.verify_full()
        self.schema = params.get_str(String(DB_PARAM_SCHEMA))
        self.table = params.get_str(String(DB_PARAM_TABLE))
        self.sql = params.get_str(String(DB_PARAM_QUERY))
        self.partition = None
        if query:
            self.partition = _partition_from_params(
                String(POSTGRES_QUERY_KIND_NAME), params
            )

    def site(self) -> PgSite:
        return PgSite.of(self.host, self.port, self.database, self.tls)

    def location(self) -> String:
        """`postgres://<host>:<port>/<database>`, plus ` table=<schema>.<table>`
        for a table."""
        var loc = postgres_location(
            self.host, Int64(self.port), self.database
        )
        if self.query:
            return loc^
        return loc + String(" table=") + self.schema + String(".") + self.table

    def describe_sql(self) -> String:
        if self.query:
            return self.sql.copy()
        return pg_probe_table_sql(self.schema, self.table)


def _connect[
    L: PgLoginSource, RT: Runtime
](
    logins: L,
    mut reactor: Reactor[RT.Sink],
    target: _Target,
    credential: String,
) raises -> PgConnection:
    """Connect and log in. The login is asked for first, so a credential with
    no sealed value is refused before any connection is made."""
    var login = logins.login(credential, target.location())
    return _connect_as[RT](login, reactor, target, credential)


def _connect_as[
    RT: Runtime
](
    login: PgLogin,
    mut reactor: Reactor[RT.Sink],
    target: _Target,
    credential: String,
) raises -> PgConnection:
    """Connect and log in with `login`. The password is revealed into a
    String that lives only for the startup call."""
    var site = target.site()
    try:
        var stream = pg_reactor_connect[RT](
            reactor, target.host, target.port, site
        )
        var conn = PgConnection(stream^, site.copy())
        var password = String(
            StringSlice(unsafe_from_utf8=login.password.revealed_bytes())
        )
        conn.startup_and_auth[RT](
            reactor, login.user, password, target.database
        )
        return conn^
    except e:
        raise pg_remap_error(String(e), site, String("connect"), credential)


def _describe[
    RT: Runtime
](
    mut conn: PgConnection,
    mut reactor: Reactor[RT.Sink],
    target: _Target,
    credential: String,
) raises -> List[PgCopyColumn]:
    """The columns of the target's statement, from Parse and Describe: nothing
    runs. A table the server does not have is DATABASE_TABLE_NOT_FOUND; a
    statement with no columns is DATABASE_QUERY_NOT_ONE_RESULT; a column of a
    type komira does not read is DATABASE_TYPE_UNSUPPORTED."""
    var site = target.site()
    var described = List[PgCopyColumn]()
    try:
        var descs = pg_describe_columns[RT](conn, reactor, target.describe_sql())
        if len(descs) == 0:
            raise Error(
                site.message(
                    String(DATABASE_QUERY_NOT_ONE_RESULT),
                    String("describe"),
                    reason=String("the statement returns no columns"),
                )
            )
        described = pg_copy_columns(descs, site)
    except e:
        var text = String(e)
        var state = pg_sqlstate_of(text)
        if not target.query and (
            state == String(_SQLSTATE_UNDEFINED_TABLE)
            or state == String(_SQLSTATE_INVALID_SCHEMA)
        ):
            raise Error(
                site.message(
                    String(DATABASE_TABLE_NOT_FOUND),
                    String("describe"),
                    String("table=") + target.schema + String(".") + target.table,
                )
            )
        raise pg_remap_error(text, site, String("describe"), credential)
    return described^


def _projected(
    columns: List[PgCopyColumn],
    projection: Optional[List[String]],
    location: String,
) raises -> List[PgCopyColumn]:
    """The columns a table scan reads: `projection` in its order, or every
    column when there is none. A projected name the table does not have is
    refused as a dropped column."""
    var out = List[PgCopyColumn]()
    if not projection or len(projection.value()) == 0:
        for i in range(len(columns)):
            out.append(columns[i].copy())
        return out^
    ref names = projection.value()
    for n in range(len(names)):
        var found = False
        for i in range(len(columns)):
            if columns[i].name == names[n]:
                out.append(columns[i].copy())
                found = True
                break
        if not found:
            raise Error(
                String(DATABASE_SCHEMA_CHANGED)
                + String(": read ")
                + location
                + String(" column=")
                + names[n]
                + String(": the column is no longer there")
            )
    return out^


def _keep_last(
    mut op: PgCopyOutOp,
    columns: List[PgCopyColumn],
    mut batches: Slab[RecordBatch],
) raises:
    """After PG_COPY_READY: append the rows `op` holds still, if any."""
    var last = op.take_batch()
    if last.row_count() > 0:
        batches.append(pg_batch_to_record_batch(last, columns))


def _drain[
    RT: Runtime
](
    mut op: PgCopyOutOp,
    mut reactor: Reactor[RT.Sink],
    first: UInt8,
    columns: List[PgCopyColumn],
    mut batches: Slab[RecordBatch],
) raises:
    """Drive `op` from its first status to the end of the COPY, appending each
    batch of rows. A failed COPY raises the text the frame holds."""
    var status = first
    while True:
        if status == PG_COPY_PENDING:
            _ = reactor.poll_completions(timeout_us=Int32(-1))
            status = op.poll[RT](reactor)
        elif status == PG_COPY_BATCH:
            batches.append(pg_batch_to_record_batch(op.take_batch(), columns))
            status = op.poll[RT](reactor)
        elif status == PG_COPY_READY:
            _keep_last(op, columns, batches)
            return
        else:
            raise Error(op.err_text())


def _copy_into[
    RT: Runtime
](
    var conn: PgConnection,
    mut reactor: Reactor[RT.Sink],
    sql: String,
    columns: List[PgCopyColumn],
    mut batches: Slab[RecordBatch],
) raises -> PgConnection:
    """Run the binary COPY `sql` of `columns` on `conn`, appending its rows to
    `batches` as batches of `POSTGRES_SCAN_BATCH_ROWS`, and hand the
    connection back."""
    var op = PgCopyOutOp(conn^, columns.copy(), POSTGRES_SCAN_BATCH_ROWS)
    var first = op.start[RT](reactor, sql)
    _drain[RT](op, reactor, first, columns, batches)
    return op.into_connection()
