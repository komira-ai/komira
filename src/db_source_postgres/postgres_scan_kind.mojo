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
# It starts no runtime and no thread (docs/design/work_stealing_runtime.md, "A
# library never picks or starts a runtime"): `learn_binding` and `open_scan`
# drive every connection on the reactor their caller passes, a reactor of the
# runtime `RT` the caller drives (an engine's, `sdk_exec`'s
# `EngineDatabaseRuntime`), on the calling thread.
#
#   learn_binding(params, credential, reactor)
#                          the PROBE (the build step). Validates the params,
#                          connects with the credential's login, and Parses and
#                          Describes `SELECT * FROM "<schema>"."<table>"` (or
#                          the query as written): no BEGIN, no COPY, no row.
#                          Returns the canonical binding that carries the
#                          columns and the credential's name.
#                          The engine's learn pass calls it with the plan
#                          binding's credential name. `build_binding(params)`
#                          checks the params and asks the login source for
#                          the login of no name, which it refuses; it has no
#                          reactor and connects to nothing.
#                          A query with partition params also has its
#                          column checked (an integer column of the result)
#                          and `SELECT MIN, MAX ... FROM (<query>) AS p`
#                          described, so a query that cannot be read as a
#                          subquery is refused here
#                          (DATABASE_PARTITION_UNSUPPORTED).
#   open_scan(request, reactor)
#                          validates the binding's params, connects with the
#                          binding's credential (the COORDINATOR), opens
#                          `BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY`,
#                          describes again and compares the columns with the
#                          binding's (DATABASE_SCHEMA_CHANGED), and plans the
#                          splits (postgres_split.mojo): a table without a row
#                          limit asks `pg_class` for its kind and pages and is
#                          cut into ctid ranges; a query with partition params
#                          and no row limit is cut into ranges of its column
#                          (the column's MIN and MAX read first when the params
#                          give no range); anything else is one split.
#                          ONE SPLIT is read on the coordinator: one binary
#                          COPY (a table reads only the projected columns and
#                          stops at the request's row limit; a query reads as
#                          written and ignores both), then COMMIT.
#                          SEVERAL: the coordinator runs `SELECT
#                          pg_export_snapshot()` and stays open; up to
#                          `min(splits, connections)` connections, all on the
#                          caller's reactor, read the splits at once, each in
#                          turn (connection w reads splits w, w + n, ...), each
#                          in a transaction of its own that runs `BEGIN ...
#                          READ ONLY` and `SET TRANSACTION SNAPSHOT '<id>'`
#                          before its COPY and COMMITs after it; the
#                          coordinator COMMITs only after the last split
#                          ended. A failed split stops the connections before
#                          their next split; the coordinator then closes
#                          without a COMMIT and the open raises the failure of
#                          the earliest split that failed. The batches are
#                          returned in split order. Every split reads the one
#                          snapshot the coordinator exported, so the batches
#                          show the database at one moment.
#
# `connections` (the resolver's, at most POSTGRES_SCAN_MAX_CONNECTIONS) bounds
# the connections that read splits; the coordinator is one more. Every login
# is asked of the login source before any split connection is made. The
# password is revealed only to `startup_and_auth`, as a String that lives for
# that call; `PgConfig.password` stays empty. A failure is
# raised without the server's text (`pg_remap_error`), and a login failure
# names the credential. The request's predicate is a hint and is not used:
# the engine keeps the whole filter above the scan.
# =============================================================================

from std.memory import ArcPointer

from arrow.record_batch import RecordBatch
from arrow.schema import Schema
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.runtime_trait import Runtime
from containers.slab import Slab
from db_postgres.wire.pg_copy_types import PgCopyColumn
from db_source import check_schema_unchanged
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

from db_source_postgres.postgres_arrow import pg_columns_schema
from db_source_postgres.postgres_connect import (
    _Target,
    _connect,
    _copy_into,
    _describe,
    _projected,
    _rt_reactor,
)
from db_source_postgres.postgres_errors import pg_remap_error
from db_source_postgres.postgres_login import PgLoginSource
from db_source_postgres.postgres_scan_binding import (
    postgres_binding_from_params,
    postgres_query_descriptor,
    postgres_query_kind_id,
    postgres_table_descriptor,
    postgres_table_kind_id,
)
from db_source_postgres.postgres_split import (
    POSTGRES_SCAN_MAX_CONNECTIONS,
    pg_split_worker_count,
)
from db_source_postgres.postgres_split_read import (
    _check_partition_column,
    _describe_bounds,
    _export_snapshot,
    _partition_copies,
    _read_splits,
    _table_copies,
)
from db_source_postgres.postgres_sql import (
    PG_BEGIN_READ_ONLY,
    PG_COMMIT,
    pg_copy_query_sql,
    pg_copy_table_sql,
)


struct PostgresScanResolver[L: PgLoginSource, RT: Runtime](
    ScanMorselResolver, Movable, Deinitable
):
    """The resolver of `komira.postgres.query` when `query` is true, of
    `komira.postgres.table` otherwise, reading under the logins `L` hands
    out, its splits on at most `connections` connections at once (clamped to
    1 to `POSTGRES_SCAN_MAX_CONNECTIONS`), on the reactor of `RT`, the
    runtime its caller drives, which the caller passes to each call."""

    var _query: Bool
    var _logins: Self.L
    var _connections: Int

    def __init__(
        out self,
        query: Bool,
        var logins: Self.L,
        connections: Int = POSTGRES_SCAN_MAX_CONNECTIONS,
    ):
        self._query = query
        self._logins = logins^
        self._connections = pg_split_worker_count(
            POSTGRES_SCAN_MAX_CONNECTIONS, connections
        )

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
        """Refuses: a Postgres binding is learned with a credential's login,
        on the caller's reactor (`learn_binding`), and this call has neither.
        The params are checked first, then the login source is asked for the
        login of no name, which it refuses with its own message; nothing
        connects.

        Raises:
            DATABASE_LOCATION_REFUSED: the params
                (`postgres_binding_from_params`).
            The login source's refusal of the name "".
            CREDENTIAL_UNBOUND: a login source that gave a login for no
                name.
        """
        var checked = postgres_binding_from_params(
            self._kind_id(), params, Schema(), String("")
        )
        var target = _Target(self._query, checked.params)
        _ = self._logins.login(String(""), target.location())
        raise Error(
            String("CREDENTIAL_UNBOUND: build ")
            + target.location()
            + String(": a Postgres binding is learned with a credential's")
            + String(" login on the caller's reactor (learn_binding)")
        )

    def learn_binding(
        self,
        params: ScanParams,
        credential: String,
        mut reactor: Reactor[NoopSink],
    ) raises -> ScanBinding:
        """The binding for `params` carrying the columns the server has now
        and the name `credential`: connect, Parse and Describe, close, on the
        caller's `reactor`. No transaction is opened and no row is read. A
        query with partition params also has its column checked and the
        MIN/MAX statement of its ranges described.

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
            DATABASE_PARTITION_UNSUPPORTED: the partition column is not an
                integer column of the result, or the query cannot be read as
                a subquery.
        """
        var checked = postgres_binding_from_params(
            self._kind_id(), params, Schema(), credential
        )
        var target = _Target(self._query, checked.params)
        ref rx = _rt_reactor[Self.RT](reactor)
        var conn = _connect[Self.L, Self.RT](
            self._logins, rx, target, credential
        )
        var columns = _describe[Self.RT](conn, rx, target, credential)
        if target.partition:
            _check_partition_column(
                columns, target.partition.value(), target.site()
            )
            _describe_bounds[Self.RT](
                conn, rx, target, target.partition.value()
            )
        conn.close()
        return postgres_binding_from_params(
            self._kind_id(),
            checked.params,
            pg_columns_schema(columns),
            credential,
        )

    def open_scan(
        self, req: ScanRequest, mut reactor: Reactor[NoopSink]
    ) raises -> ScanOpened:
        """Read the scan `req.binding` names under one snapshot: in the
        coordinator's read-only transaction when it is one split, or in
        splits that each import the snapshot the coordinator exported (the
        module header). Every connection is driven on the caller's
        `reactor`.

        Raises:
            SCAN_RESOLVER_FOREIGN_KIND: the binding is of another kind.
            DATABASE_LOCATION_REFUSED: the binding's params.
            DATABASE_SCHEMA_CHANGED: the server's columns now are not the
                binding's.
            DATABASE_PARTITION_UNSUPPORTED: the partition column is not an
                integer column of the result.
            CREDENTIAL_UNBOUND, CREDENTIAL_KIND_MISMATCH, DATABASE_AUTH_FAILED,
            DATABASE_AUTH_METHOD_UNSUPPORTED, DATABASE_TLS_REQUIRED,
            DATABASE_TLS_VERIFY_FAILED, DATABASE_TRANSPORT,
            DATABASE_PROTOCOL_UNSUPPORTED, DATABASE_TABLE_NOT_FOUND,
            DATABASE_QUERY_NOT_ONE_RESULT, DATABASE_TYPE_UNSUPPORTED,
            DATABASE_SERVER_ERROR, DATABASE_VALUE_UNREPRESENTABLE,
            STORAGE_MALFORMED: the connection, a statement or its values, on
                the coordinator or on any split (a snapshot the server refuses
                to import is DATABASE_SERVER_ERROR at the step `snapshot`).
        """
        self._refuse_foreign(req.binding, String("open"))
        var credential = req.binding.credential.copy()
        var checked = postgres_binding_from_params(
            self._kind_id(), req.binding.params, req.binding.schema, credential
        )
        var target = _Target(self._query, checked.params)
        ref rx = _rt_reactor[Self.RT](reactor)
        var conn = _connect[Self.L, Self.RT](
            self._logins, rx, target, credential
        )
        var batches = Slab[RecordBatch]()
        var read = List[PgCopyColumn]()
        var copies = List[String]()
        var snapshot = String("")
        var stage = String("begin")
        try:
            _ = conn.execute[Self.RT](rx, String(PG_BEGIN_READ_ONLY))
            stage = String("describe")
            var now = _describe[Self.RT](conn, rx, target, credential)
            check_schema_unchanged(
                req.binding.schema, pg_columns_schema(now), target.location()
            )
            if target.partition:
                _check_partition_column(
                    now, target.partition.value(), target.site()
                )
            stage = String("split")
            if self._query:
                read = now^
                if target.partition and not req.has_limit():
                    copies = _partition_copies[Self.RT](
                        conn, rx, target, target.partition.value()
                    )
                else:
                    copies.append(pg_copy_query_sql(target.sql))
            else:
                read = _projected(now, req.projection, target.location())
                var names = List[String]()
                for i in range(len(read)):
                    names.append(read[i].name.copy())
                if req.has_limit():
                    copies.append(
                        pg_copy_table_sql(
                            target.schema, target.table, names, Int(req.limit)
                        )
                    )
                else:
                    copies = _table_copies[Self.RT](conn, rx, target, names)
            if len(copies) == 1:
                stage = String("copy")
                conn = _copy_into[Self.RT](conn^, rx, copies[0], read, batches)
                stage = String("commit")
                _ = conn.execute[Self.RT](rx, String(PG_COMMIT))
                conn.close()
                return ScanOpened(ArcPointer(batches^), ScanParams())
            stage = String("snapshot")
            snapshot = _export_snapshot[Self.RT](conn, rx, target.site())
        except e:
            raise pg_remap_error(
                String(e), target.site(), stage, credential
            )
        # Several splits: each imports the snapshot, which stays importable
        # while the coordinator's transaction is open. A failed split is
        # raised as the split named it, and the coordinator then closes with
        # no COMMIT.
        batches = _read_splits[Self.L, Self.RT](
            self._logins,
            self._connections,
            target,
            credential,
            snapshot,
            copies,
            read,
            rx,
        )
        try:
            _ = conn.execute[Self.RT](rx, String(PG_COMMIT))
            conn.close()
        except e:
            raise pg_remap_error(
                String(e), target.site(), String("commit"), credential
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
    L: PgLoginSource, RT: Runtime
](
    var logins: L, connections: Int = POSTGRES_SCAN_MAX_CONNECTIONS
) -> ErasedScanMorselResolver:
    """The resolver of `komira.postgres.table`, erased for registration,
    reading a table's splits on at most `connections` connections at once, on
    the reactor of `RT` its caller passes."""
    return ErasedScanMorselResolver.erase(
        PostgresScanResolver[L, RT](False, logins^, connections)
    )


def postgres_query_resolver[
    L: PgLoginSource, RT: Runtime
](
    var logins: L, connections: Int = POSTGRES_SCAN_MAX_CONNECTIONS
) -> ErasedScanMorselResolver:
    """The resolver of `komira.postgres.query`, erased for registration,
    reading a query's ranges on at most `connections` connections at once,
    on the reactor of `RT` its caller passes."""
    return ErasedScanMorselResolver.erase(
        PostgresScanResolver[L, RT](True, logins^, connections)
    )
