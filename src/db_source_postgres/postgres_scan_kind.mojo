# =============================================================================
# postgres_scan_kind — the Postgres scan kinds an engine executes.
# =============================================================================
#
# `PostgresScanResolver` is the tier-2 `ScanMorselResolver` of one of the two
# kinds (`komira.postgres.table`, `komira.postgres.query`);
# `postgres_table_resolver` and `postgres_query_resolver` erase it for
# `EngineContext.register_scan_kind`. It holds a `PgLoginSource`, the handle on
# the sealed user and password; it holds no connection and no password.
#
#   learn_binding(params, credential)
#                          the PROBE (the build step). Validates the params,
#                          connects with the credential's login, and Parses and
#                          Describes `SELECT * FROM "<schema>"."<table>"` (or
#                          the query as written): no BEGIN, no COPY, no row.
#                          Returns the canonical binding that carries the
#                          columns and the credential's name.
#                          The engine's learn pass calls it with the plan
#                          binding's credential name. `build_binding(params)`
#                          is the same with no name, which the login source
#                          refuses.
#   open_scan(request)     validates the binding's params, connects with the
#                          binding's credential, opens `BEGIN ISOLATION LEVEL
#                          REPEATABLE READ READ ONLY`, describes again and
#                          compares the columns with the binding's
#                          (DATABASE_SCHEMA_CHANGED), runs one binary COPY (a
#                          table reads only the projected columns and stops at
#                          the request's row limit; a query reads as written
#                          and ignores both), converts the rows to batches,
#                          COMMITs and closes. One open is one transaction and
#                          one split, so its batches show one snapshot.
#
# The password is revealed only to `startup_and_auth`, as a String that lives
# for that call; `PgConfig.password` stays empty. A failure is raised without
# the server's text (`pg_remap_error`), and a login failure names the
# credential. The request's predicate is a hint and is not used: the engine
# keeps the whole filter above the scan.
# =============================================================================

from std.memory import ArcPointer

from arrow.record_batch import RecordBatch
from arrow.schema import Schema
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.blocking_runtime import BlockingRuntime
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
    check_schema_unchanged,
)
from morsel.scan_morsel_resolver import (
    SCAN_RESOLVER_FOREIGN_KIND,
    ErasedScanMorselResolver,
    ScanMorselResolver,
    ScanOpened,
    ScanRequest,
)
from scan_source.scan_binding import SCAN_EPOCH_NONE, ScanBinding
from scan_source.scan_kind_registry import ScanKindDescriptor
from scan_source.scan_params import ScanParams

from db_source_postgres.postgres_arrow import (
    pg_batch_to_record_batch,
    pg_columns_schema,
)
from db_source_postgres.postgres_errors import pg_remap_error, pg_sqlstate_of
from db_source_postgres.postgres_login import PgLoginSource
from db_source_postgres.postgres_scan_binding import (
    postgres_binding_from_params,
    postgres_location,
    postgres_query_descriptor,
    postgres_query_kind_id,
    postgres_table_descriptor,
    postgres_table_kind_id,
)
from db_source_postgres.postgres_sql import (
    PG_BEGIN_READ_ONLY,
    PG_COMMIT,
    pg_copy_query_sql,
    pg_copy_table_sql,
    pg_probe_table_sql,
)


comptime POSTGRES_SCAN_BATCH_ROWS = 16384
"""The rows of one batch a scan reads."""

comptime _RT = BlockingRuntime[NoopSink]
comptime _RX = Reactor[NoopSink]

# The SQLSTATEs that say a table, or the schema holding it, does not exist.
comptime _SQLSTATE_UNDEFINED_TABLE = "42P01"
comptime _SQLSTATE_INVALID_SCHEMA = "3F000"


struct _Target(Copyable, Movable):
    """Where a scan goes and what it reads: the validated params of a
    binding."""

    var query: Bool
    var host: String
    var port: UInt16
    var database: String
    var tls: PgTlsMode
    var schema: String
    var table: String
    var sql: String

    def __init__(out self, query: Bool, params: ScanParams):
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
    L: PgLoginSource
](
    logins: L,
    mut reactor: _RX,
    target: _Target,
    credential: String,
) raises -> PgConnection:
    """Connect and log in. The login is asked for first, so a credential with
    no sealed value is refused before any connection is made. The password is
    revealed into a String that lives only for the startup call."""
    var login = logins.login(credential, target.location())
    var site = target.site()
    try:
        var stream = pg_reactor_connect[_RT](
            reactor, target.host, target.port, site
        )
        var conn = PgConnection(stream^, site.copy())
        var password = String(
            StringSlice(unsafe_from_utf8=login.password.revealed_bytes())
        )
        conn.startup_and_auth[_RT](
            reactor, login.user, password, target.database
        )
        return conn^
    except e:
        raise pg_remap_error(String(e), site, String("connect"), credential)


def _describe(
    mut conn: PgConnection,
    mut reactor: _RX,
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
        var descs = pg_describe_columns[_RT](conn, reactor, target.describe_sql())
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


def _drain(
    mut op: PgCopyOutOp,
    mut reactor: _RX,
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
            status = op.poll[_RT](reactor)
        elif status == PG_COPY_BATCH:
            batches.append(pg_batch_to_record_batch(op.take_batch(), columns))
            status = op.poll[_RT](reactor)
        elif status == PG_COPY_READY:
            var last = op.take_batch()
            if last.row_count() > 0:
                batches.append(pg_batch_to_record_batch(last, columns))
            return
        else:
            raise Error(op.err_text())


struct PostgresScanResolver[L: PgLoginSource](ScanMorselResolver, Movable, Deinitable):
    """The resolver of `komira.postgres.query` when `query` is true, of
    `komira.postgres.table` otherwise, reading under the logins `L` hands
    out."""

    var _query: Bool
    var _logins: Self.L

    def __init__(out self, query: Bool, var logins: Self.L):
        self._query = query
        self._logins = logins^

    def epoch(self) -> UInt64:
        return SCAN_EPOCH_NONE

    def is_bound(self, kind_id: UInt32, handle: Int) -> Bool:
        return False

    def resolve_snapshot(self, binding: ScanBinding) raises -> UInt64:
        self._refuse_foreign(binding, String("resolve"))
        return UInt64(0)

    def descriptor(self) -> ScanKindDescriptor:
        if self._query:
            return postgres_query_descriptor()
        return postgres_table_descriptor()

    def build_binding(self, params: ScanParams) raises -> ScanBinding:
        """`learn_binding` with no credential name, which the login source
        refuses: a Postgres binding is always learned with a login."""
        return self.learn_binding(params, String(""))

    def learn_binding(
        self, params: ScanParams, credential: String
    ) raises -> ScanBinding:
        """The binding for `params` carrying the columns the server has now
        and the name `credential`: connect, Parse and Describe, close. No
        transaction is opened and no row is read.

        Raises:
            DATABASE_LOCATION_REFUSED: the params
                (`postgres_binding_from_params`).
            CREDENTIAL_UNBOUND, CREDENTIAL_KIND_MISMATCH: the login source has
                no usable login under `credential`.
            DATABASE_AUTH_FAILED, DATABASE_AUTH_METHOD_UNSUPPORTED,
            DATABASE_TLS_REQUIRED, DATABASE_TLS_VERIFY_FAILED,
            DATABASE_TRANSPORT, DATABASE_PROTOCOL_UNSUPPORTED: the connection.
            DATABASE_TABLE_NOT_FOUND, DATABASE_QUERY_NOT_ONE_RESULT,
            DATABASE_TYPE_UNSUPPORTED, DATABASE_SERVER_ERROR: the statement.
        """
        var checked = postgres_binding_from_params(
            self._kind_id(), params, Schema(), credential
        )
        var target = _Target(self._query, checked.params)
        var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        var conn = _connect(self._logins, reactor, target, credential)
        var columns = _describe(conn, reactor, target, credential)
        conn.close()
        return postgres_binding_from_params(
            self._kind_id(),
            checked.params,
            pg_columns_schema(columns),
            credential,
        )

    def open_scan(self, req: ScanRequest) raises -> ScanOpened:
        """Read the scan `req.binding` names, in one read-only transaction.

        Raises:
            SCAN_RESOLVER_FOREIGN_KIND: the binding is of another kind.
            DATABASE_LOCATION_REFUSED: the binding's params.
            DATABASE_SCHEMA_CHANGED: the server's columns now are not the
                binding's.
            CREDENTIAL_UNBOUND, CREDENTIAL_KIND_MISMATCH, DATABASE_AUTH_FAILED,
            DATABASE_AUTH_METHOD_UNSUPPORTED, DATABASE_TLS_REQUIRED,
            DATABASE_TLS_VERIFY_FAILED, DATABASE_TRANSPORT,
            DATABASE_PROTOCOL_UNSUPPORTED, DATABASE_TABLE_NOT_FOUND,
            DATABASE_QUERY_NOT_ONE_RESULT, DATABASE_TYPE_UNSUPPORTED,
            DATABASE_SERVER_ERROR, DATABASE_VALUE_UNREPRESENTABLE,
            STORAGE_MALFORMED: the connection, the statement or its values.
        """
        self._refuse_foreign(req.binding, String("open"))
        var credential = req.binding.credential.copy()
        var checked = postgres_binding_from_params(
            self._kind_id(), req.binding.params, req.binding.schema, credential
        )
        var target = _Target(self._query, checked.params)
        var rt = _RT.new(NoopSink(_placeholder=UInt8(0)))
        ref reactor = rt.reactor()
        var conn = _connect(self._logins, reactor, target, credential)
        var batches = Slab[RecordBatch]()
        var stage = String("begin")
        try:
            _ = conn.execute[_RT](reactor, String(PG_BEGIN_READ_ONLY))
            stage = String("describe")
            var now = _describe(conn, reactor, target, credential)
            check_schema_unchanged(
                req.binding.schema, pg_columns_schema(now), target.location()
            )
            stage = String("copy")
            var read = List[PgCopyColumn]()
            var copy_sql: String
            if self._query:
                read = now^
                copy_sql = pg_copy_query_sql(target.sql)
            else:
                read = _projected(now, req.projection, target.location())
                var names = List[String]()
                for i in range(len(read)):
                    names.append(read[i].name.copy())
                var limit = -1
                if req.has_limit():
                    limit = Int(req.limit)
                copy_sql = pg_copy_table_sql(
                    target.schema, target.table, names, limit
                )
            var op = PgCopyOutOp(conn^, read.copy(), POSTGRES_SCAN_BATCH_ROWS)
            var first = op.start[_RT](reactor, copy_sql)
            _drain(op, reactor, first, read, batches)
            var done = op.into_connection()
            stage = String("commit")
            _ = done.execute[_RT](reactor, String(PG_COMMIT))
            done.close()
        except e:
            raise pg_remap_error(
                String(e), target.site(), stage, credential
            )
        return ScanOpened(ArcPointer(batches^), ScanParams())

    def _kind_id(self) -> UInt32:
        if self._query:
            return postgres_query_kind_id()
        return postgres_table_kind_id()

    def _refuse_foreign(self, binding: ScanBinding, verb: String) raises:
        var d = self.descriptor()
        if binding.kind_id != d.kind_id:
            raise Error(
                String(SCAN_RESOLVER_FOREIGN_KIND)
                + String(": the resolver for '")
                + d.kind_name
                + String("' (id ")
                + String(d.kind_id)
                + String(") refuses to ")
                + verb
                + String(" a binding of kind '")
                + binding.kind_name
                + String("' (id ")
                + String(binding.kind_id)
                + String(")")
            )


def postgres_table_resolver[
    L: PgLoginSource
](var logins: L) -> ErasedScanMorselResolver:
    """The resolver of `komira.postgres.table`, erased for registration."""
    return ErasedScanMorselResolver.erase(
        PostgresScanResolver[L](False, logins^)
    )


def postgres_query_resolver[
    L: PgLoginSource
](var logins: L) -> ErasedScanMorselResolver:
    """The resolver of `komira.postgres.query`, erased for registration."""
    return ErasedScanMorselResolver.erase(
        PostgresScanResolver[L](True, logins^)
    )
