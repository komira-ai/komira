# =============================================================================
# sqlite_scan_kind — the SQLite scan kinds an engine executes.
# =============================================================================
#
# `SqliteScanResolver` is the tier-2 `ScanMorselResolver` of one of the two
# kinds (`komira.sqlite.table`, `komira.sqlite.query`); `sqlite_table_resolver`
# and `sqlite_query_resolver` erase it for `EngineContext.register_scan_kind`.
#
#   build_binding(params)  validates the params, opens the file read-only with a
#                          row limit of 0 (the statement is prepared and never
#                          stepped) to learn the columns, and returns the
#                          canonical binding that carries them.
#   open_scan(request)     validates the binding's params, opens the reader (a
#                          table scan reads only the projected columns; a query
#                          scan reads every column, in the ranges of its
#                          partition params when it has them; the request's row
#                          limit stops the read), compares the database's
#                          columns now with the binding's, and drains the
#                          statement into batches. One open is one statement,
#                          or one read transaction over the ranges' statements,
#                          so its batches show the database at one moment.
#
# A build with partition params also checks the column and the query
# (DATABASE_PARTITION_UNSUPPORTED) when it learns the columns.
#
# The request's predicate is a hint and is not used: the engine keeps the whole
# filter above the scan. The resolver holds no state but its busy timeout (the
# milliseconds a locked database is waited for before DATABASE_BUSY).
# =============================================================================

from std.memory import ArcPointer

from arrow.record_batch import RecordBatch
from arrow.schema import Schema
from containers.slab import Slab
from db_source import (
    DB_PARAM_PATH,
    DB_PARAM_QUERY,
    DB_PARAM_TABLE,
    check_schema_unchanged,
    db_args_from_params,
    db_hex_decode,
)
from db_sqlite import SqliteArg, SqliteTableReader
from morsel.scan_morsel_resolver import (
    SCAN_RESOLVER_FOREIGN_KIND,
    ErasedScanMorselResolver,
    ScanMorselResolver,
    ScanOpened,
    ScanRequest,
)
from scan_source.scan_binding import SCAN_EPOCH_NONE, ScanBinding
from scan_source.scan_kind_registry import ScanKindDescriptor
from scan_source.scan_params import (
    PARAM_BOOL,
    PARAM_BYTES,
    PARAM_F64,
    PARAM_I64,
    ParamValue,
    ScanParams,
)

from db_source_sqlite.sqlite_scan_binding import (
    SQLITE_QUERY_KIND_NAME,
    _partition_from_params,
    sqlite_binding_from_params,
    sqlite_query_descriptor,
    sqlite_query_kind_id,
    sqlite_table_descriptor,
    sqlite_table_kind_id,
)


comptime SQLITE_BUSY_TIMEOUT_MS = 5000
"""The busy timeout the product resolvers are registered with."""

comptime SQLITE_SCAN_BATCH_ROWS = 16384
"""The rows of one batch a scan reads."""


def _sqlite_args(args: List[ParamValue]) raises -> List[SqliteArg]:
    """The bound values of a validated query binding: int64 and bool as an
    integer (a bool is 0 or 1), float64 as a real, bytes decoded from their
    hex as a blob, and a string as text."""
    var out = List[SqliteArg]()
    for i in range(len(args)):
        var tag = args[i].tag
        if tag == PARAM_I64 or tag == PARAM_BOOL:
            out.append(SqliteArg.integer(args[i].as_i64()))
        elif tag == PARAM_F64:
            out.append(SqliteArg.real(args[i].as_f64()))
        elif tag == PARAM_BYTES:
            out.append(SqliteArg.blob(db_hex_decode(args[i].as_str())))
        else:
            out.append(SqliteArg.text(args[i].as_str()))
    return out^


def _open_reader(
    query: Bool,
    params: ScanParams,
    var columns: Optional[List[String]],
    limit: Int,
    busy_timeout_ms: Int,
) raises -> SqliteTableReader:
    var path = params.get_str(String(DB_PARAM_PATH))
    if query:
        return SqliteTableReader(
            path,
            query=params.get_str(String(DB_PARAM_QUERY)),
            args=_sqlite_args(db_args_from_params(params)),
            partition=_partition_from_params(
                String(SQLITE_QUERY_KIND_NAME), params
            ),
            limit=limit,
            batch_rows=SQLITE_SCAN_BATCH_ROWS,
            busy_timeout_ms=busy_timeout_ms,
        )
    return SqliteTableReader(
        path,
        table=params.get_str(String(DB_PARAM_TABLE)),
        columns=columns^,
        limit=limit,
        batch_rows=SQLITE_SCAN_BATCH_ROWS,
        busy_timeout_ms=busy_timeout_ms,
    )


def _location(query: Bool, params: ScanParams) -> String:
    var loc = String("sqlite:") + params.get_str(String(DB_PARAM_PATH))
    if query:
        return loc^
    return loc + String(" table=") + params.get_str(String(DB_PARAM_TABLE))


struct SqliteScanResolver(ScanMorselResolver, Movable, Deinitable):
    """The resolver of `komira.sqlite.query` when `query` is true, of
    `komira.sqlite.table` otherwise."""

    var _query: Bool
    var _busy_timeout_ms: Int

    def __init__(out self, query: Bool, busy_timeout_ms: Int):
        self._query = query
        self._busy_timeout_ms = busy_timeout_ms

    def epoch(self) -> UInt64:
        return SCAN_EPOCH_NONE

    def is_bound(self, kind_id: UInt32, handle: Int) -> Bool:
        return False

    def resolve_snapshot(self, binding: ScanBinding) raises -> UInt64:
        self._refuse_foreign(binding, String("resolve"))
        return UInt64(0)

    def descriptor(self) -> ScanKindDescriptor:
        if self._query:
            return sqlite_query_descriptor()
        return sqlite_table_descriptor()

    def build_binding(self, params: ScanParams) raises -> ScanBinding:
        """The binding for `params` carrying the columns the file has now. The
        statement is prepared and never stepped.

        Raises:
            DATABASE_LOCATION_REFUSED: the params (`sqlite_binding_from_params`).
            STORAGE_NOT_FOUND, STORAGE_ACCESS_DENIED,
            DATABASE_FILE_NOT_A_DATABASE, DATABASE_BUSY,
            DATABASE_TABLE_NOT_FOUND, DATABASE_QUERY_NOT_ONE_RESULT,
            DATABASE_SERVER_ERROR: the file or the statement.
            DATABASE_PARTITION_UNSUPPORTED: the partition column is not an
                integer column of the result, or the query cannot be read
                as a subquery.
        """
        var checked = sqlite_binding_from_params(
            self._kind_id(), params, Schema()
        )
        var reader = _open_reader(
            self._query,
            checked.params,
            None,
            0,
            self._busy_timeout_ms,
        )
        return sqlite_binding_from_params(
            self._kind_id(), checked.params, reader.schema()
        )

    def open_scan(self, req: ScanRequest) raises -> ScanOpened:
        """Read the scan `req.binding` names.

        Raises:
            SCAN_RESOLVER_FOREIGN_KIND: the binding is of another kind.
            DATABASE_LOCATION_REFUSED: the binding's params.
            DATABASE_SCHEMA_CHANGED: the database's columns now are not the
                binding's.
            STORAGE_NOT_FOUND, STORAGE_ACCESS_DENIED,
            DATABASE_FILE_NOT_A_DATABASE, DATABASE_BUSY,
            DATABASE_TABLE_NOT_FOUND, DATABASE_QUERY_NOT_ONE_RESULT,
            DATABASE_SERVER_ERROR, DATABASE_VALUE_TYPE_MISMATCH,
            DATABASE_VALUE_UNREPRESENTABLE: the file or its values.
        """
        self._refuse_foreign(req.binding, String("open"))
        var checked = sqlite_binding_from_params(
            self._kind_id(), req.binding.params, req.binding.schema
        )
        var columns: Optional[List[String]] = None
        if not self._query and Bool(req.projection):
            if len(req.projection.value()) > 0:
                columns = Optional(req.projection.value().copy())
        var limit = -1
        if req.has_limit():
            limit = Int(req.limit)
        var reader = _open_reader(
            self._query,
            checked.params,
            columns^,
            limit,
            self._busy_timeout_ms,
        )
        check_schema_unchanged(
            req.binding.schema,
            reader.source_schema(),
            _location(self._query, checked.params),
        )
        var batches = Slab[RecordBatch]()
        while True:
            var batch = reader.next_batch()
            if not batch:
                break
            batches.append(batch.take())
        return ScanOpened(ArcPointer(batches^), ScanParams())

    def _kind_id(self) -> UInt32:
        if self._query:
            return sqlite_query_kind_id()
        return sqlite_table_kind_id()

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


def sqlite_table_resolver(busy_timeout_ms: Int) -> ErasedScanMorselResolver:
    """The product resolver of `komira.sqlite.table`, erased for registration."""
    return ErasedScanMorselResolver.erase(
        SqliteScanResolver(False, busy_timeout_ms)
    )


def sqlite_query_resolver(busy_timeout_ms: Int) -> ErasedScanMorselResolver:
    """The product resolver of `komira.sqlite.query`, erased for registration."""
    return ErasedScanMorselResolver.erase(
        SqliteScanResolver(True, busy_timeout_ms)
    )
