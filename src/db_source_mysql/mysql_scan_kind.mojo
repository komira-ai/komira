# =============================================================================
# mysql_scan_kind — the MySQL scan kinds an engine executes.
# =============================================================================
#
# `MysqlScanResolver` is the tier-2 `ScanMorselResolver` of one of the two
# kinds (`komira.mysql.table`, `komira.mysql.query`); `mysql_table_resolver`
# and `mysql_query_resolver` erase it for `EngineContext.register_scan_kind`.
# It holds a `DbLoginSource`, the handle on the sealed user and password; it
# holds no connection and no password.
#
# Every connection is one `mysql_wire.MysqlConnection` over a TCP stream the
# resolver connects and drives on the reactor its caller passes, parking the
# calling thread on it at each would-block; it starts no runtime of its own
# (docs/design/work_stealing_runtime.md, "A library never picks or starts a
# runtime"). The login is asked for first, so a
# credential with no sealed value is refused before any connection is made;
# the password is revealed only to `poll_connect`. Right after the login the
# connection runs `MY_SET_SESSION` (mysql_sql.mojo). A refusal of the wire
# client is raised as its own message, which holds no password, user name,
# server text or row.
#
#   learn_binding(params, credential, reactor)
#                          the PROBE (the build step). Validates the params,
#                          connects with the credential's login and learns the
#                          columns: a table's from `information_schema` (the
#                          table by name: not found, ambiguous, or of an engine
#                          that gives no consistent snapshot are refused; then
#                          its columns), a query's from COM_STMT_PREPARE of the
#                          text as written, which is closed and never run. No
#                          transaction, no row. Returns the canonical binding
#                          that carries the columns and the credential's name.
#                          The engine's learn pass calls it with the plan
#                          binding's credential name; `build_binding(params)`
#                          has neither a name nor a reactor and refuses.
#   open_scan(request, reactor)
#                          validates the binding's params, connects, and reads
#                          inside one transaction: `SET TRANSACTION ISOLATION
#                          LEVEL REPEATABLE READ`, `START TRANSACTION WITH
#                          CONSISTENT SNAPSHOT, READ ONLY`, then a table's
#                          metadata again (compared with the binding's columns:
#                          DATABASE_SCHEMA_CHANGED) and its SELECT of the
#                          projected columns (a FLOAT cast to DOUBLE, whose
#                          text is not rounded) with the conditions and limit
#                          the pushdown writes (mysql_pushdown.mojo); or the query
#                          as written, whose own column definitions are
#                          compared with the binding's. Then COMMIT and
#                          COM_QUIT. One open is one connection and one
#                          transaction, so its batches show one snapshot.
#
# A query read pushes nothing and reads every row, whatever the request's
# predicate and limit; a resolver made with `pushdown=False` writes no WHERE
# and no LIMIT for a table either.
# =============================================================================

from std.memory import ArcPointer

from arrow.record_batch import RecordBatch
from arrow.schema import Schema
from async_rt.ops.waker_sink import NoopSink
from async_rt.reactor.reactor import Reactor
from async_rt.runtime.tcp_stream import TcpStream
from containers.slab import Slab
from db_source import (
    DATABASE_QUERY_NOT_ONE_RESULT,
    DATABASE_SCHEMA_CHANGED,
    DATABASE_SNAPSHOT_UNAVAILABLE,
    DATABASE_TABLE_AMBIGUOUS,
    DATABASE_TABLE_NOT_FOUND,
    DATABASE_TRANSPORT,
    DB_PARAM_DATABASE,
    DB_PARAM_HOST,
    DB_PARAM_PORT,
    DB_PARAM_QUERY,
    DB_PARAM_TABLE,
    DbLoginSource,
    check_schema_unchanged,
)
from morsel.scan_morsel_resolver import (
    SCAN_RESOLVER_FOREIGN_KIND,
    ErasedScanMorselResolver,
    ScanMorselResolver,
    ScanOpened,
    ScanRequest,
)
from mysql_wire import (
    MYSQL_COLUMNS,
    MYSQL_CONNECTED,
    MYSQL_DONE,
    MYSQL_ROW,
    MYSQL_WANT_READ,
    MYSQL_WANT_WRITE,
    MysqlColumn,
    MysqlConnection,
    MysqlLocation,
    MysqlTextRow,
)
from host_resolve import resolve_host_be
from scan_source.scan_binding import SCAN_EPOCH_NONE, ScanBinding
from scan_source.scan_kind_registry import ScanKindDescriptor
from scan_source.scan_params import ScanParams

from db_source_mysql.mysql_pushdown import (
    mysql_pushed_conditions,
    mysql_pushed_limit,
)
from db_source_mysql.mysql_scan_binding import (
    mysql_binding_from_params,
    mysql_location,
    mysql_query_descriptor,
    mysql_query_kind_id,
    mysql_table_descriptor,
    mysql_table_kind_id,
)
from db_source_mysql.mysql_sql import (
    MY_COMMIT,
    MY_ISOLATION,
    MY_SET_SESSION,
    MY_SNAPSHOT,
    _select_item,
    _select_sql,
    my_columns_sql,
    my_tables_sql,
)
from db_source_mysql.mysql_types import (
    MY_COL_FLOAT32,
    MysqlColumnInfo,
    mysql_column_from_definition,
    mysql_column_from_information_schema,
    mysql_columns_schema,
)
from db_source_mysql.mysql_values import MysqlRowReader


comptime MYSQL_SCAN_BATCH_ROWS = 16384
"""The rows of one batch a scan reads."""

comptime _RX = Reactor[NoopSink]

comptime _INNODB = "innodb"
comptime _MAX_ENGINE_NAME = 64


struct _Target(Copyable, Movable):
    """Where a scan goes and what it reads: the validated params of a
    binding."""

    var query: Bool
    var host: String
    var port: UInt16
    var database: String
    var table: String
    var sql: String

    def __init__(out self, query: Bool, params: ScanParams):
        self.query = query
        self.host = params.get_str(String(DB_PARAM_HOST))
        self.port = UInt16(params.get_i64(String(DB_PARAM_PORT)))
        self.database = params.get_str(String(DB_PARAM_DATABASE))
        self.table = params.get_str(String(DB_PARAM_TABLE))
        self.sql = params.get_str(String(DB_PARAM_QUERY))

    def server(self) -> String:
        """`mysql://<host>:<port>/<database>`."""
        return mysql_location(self.host, Int64(self.port), self.database)

    def location(self) -> String:
        """The server's location, plus ` table=<table>` for a table."""
        if self.query:
            return self.server()
        return self.server() + String(" table=") + self.table


def _park(mut reactor: _RX, fd: Int32, want: UInt8) raises:
    """Park the calling thread on `fd` until it is ready for the direction the
    connection waits on, then return so the caller polls again."""
    var op_id = reactor.alloc_op_id()
    if want == MYSQL_WANT_WRITE:
        reactor.register_write(fd, op_id, UInt16(0))
    else:
        reactor.register_read(fd, op_id, UInt16(0))
    _ = reactor.poll_completions(timeout_us=Int32(-1))
    reactor.deregister(op_id)


def _dial(mut reactor: _RX, target: _Target) raises -> TcpStream:
    """The TCP connection to the target's server, or DATABASE_TRANSPORT."""
    try:
        var ip_be = resolve_host_be(target.host, port=target.port)
        return TcpStream.connect(reactor, ip_be, target.port)
    except:
        raise Error(
            String(DATABASE_TRANSPORT)
            + String(": connect ")
            + target.server()
        )


def _poll(mut conn: MysqlConnection, mut reactor: _RX) raises -> UInt8:
    """Poll `conn` until it reaches an event, parking on the reactor for each
    wait."""
    while True:
        var status = UInt8(0)
        try:
            status = conn.poll()
        except e:
            raise Error(String(e))
        if status == MYSQL_WANT_READ or status == MYSQL_WANT_WRITE:
            _park(reactor, conn.fd(), status)
        else:
            return status


def _start(mut conn: MysqlConnection, sql: String) raises:
    try:
        conn.start_query(sql)
    except e:
        raise Error(String(e))


def _execute(mut conn: MysqlConnection, mut reactor: _RX, sql: String) raises:
    """Run a statement that answers OK."""
    _start(conn, sql)
    while _poll(conn, reactor) != MYSQL_DONE:
        pass


def _fetch(
    mut conn: MysqlConnection, mut reactor: _RX, sql: String
) raises -> List[MysqlTextRow]:
    """Run a statement and keep every row of its (small) answer."""
    _start(conn, sql)
    var rows = List[MysqlTextRow]()
    while True:
        var status = _poll(conn, reactor)
        if status == MYSQL_ROW:
            rows.append(conn.take_row())
        elif status == MYSQL_DONE:
            return rows^


def _connect[
    L: DbLoginSource
](
    logins: L,
    mut reactor: _RX,
    target: _Target,
    credential: String,
    trust_pem: Optional[String],
) raises -> MysqlConnection:
    """Connect and log in, then set the session. The login is asked for first,
    so a credential with no sealed value is refused before any connection is
    made. The password is revealed only to `poll_connect`."""
    var login = logins.login(credential, target.location())
    var stream = _dial(reactor, target)
    var conn = MysqlConnection(
        stream^,
        MysqlLocation(target.host.copy(), target.port, target.database.copy()),
        login.user.copy(),
        credential.copy(),
        trust_pem.copy(),
    )
    var password = login.password.revealed_bytes()
    while True:
        var status = UInt8(0)
        try:
            status = conn.poll_connect(password)
        except e:
            raise Error(String(e))
        if status == MYSQL_CONNECTED:
            break
        _park(reactor, conn.fd(), status)
    _execute(conn, reactor, String(MY_SET_SESSION))
    return conn^


def _quit(mut conn: MysqlConnection, mut reactor: _RX):
    """Tell the server the session is over. The read has what it came for, so
    a server that is already gone is not a failure."""
    try:
        conn.start_quit()
    except:
        return
    try:
        _ = _poll(conn, reactor)
    except:
        pass


def _number(row: MysqlTextRow, i: Int) -> Int:
    """The integer in value `i` of `row`, or -1 for a NULL or other text."""
    if row.is_null(i):
        return -1
    var v = row.value(i)
    if len(v) == 0 or len(v) > 9:
        return -1
    var out = 0
    for k in range(len(v)):
        if v[k] < UInt8(ord("0")) or v[k] > UInt8(ord("9")):
            return -1
        out = out * 10 + Int(v[k]) - ord("0")
    return out


def _engine_label(engine: String) -> String:
    """The engine's name for a message: 1 to 64 ASCII letters, digits or `_`
    as sent, `other` for any other text."""
    var b = engine.as_bytes()
    if len(b) < 1 or len(b) > _MAX_ENGINE_NAME:
        return String("other")
    for i in range(len(b)):
        var c = b[i]
        var letter = (c >= UInt8(ord("a")) and c <= UInt8(ord("z"))) or (
            c >= UInt8(ord("A")) and c <= UInt8(ord("Z"))
        )
        var digit = c >= UInt8(ord("0")) and c <= UInt8(ord("9"))
        if not (letter or digit or c == UInt8(ord("_"))):
            return String("other")
    return engine.copy()


def _is_innodb(engine: String) -> Bool:
    return engine.lower() == String(_INNODB)


def _find_table(
    mut conn: MysqlConnection, mut reactor: _RX, target: _Target
) raises -> String:
    """The name the server has for the target's table: refused when there is
    none, when there is more than one, or when its storage engine gives no
    consistent snapshot (a view, whose engine is NULL, is read)."""
    var rows = _fetch(conn, reactor, my_tables_sql(target.table))
    var at = String(": describe ") + target.location()
    if len(rows) == 0:
        raise Error(String(DATABASE_TABLE_NOT_FOUND) + at)
    if len(rows) > 1:
        raise Error(
            String(DATABASE_TABLE_AMBIGUOUS)
            + at
            + String(": the database has more than one table of this name")
        )
    if not rows[0].is_null(2) and not _is_innodb(rows[0].text(2)):
        raise Error(
            String(DATABASE_SNAPSHOT_UNAVAILABLE)
            + at
            + String(" engine=")
            + _engine_label(rows[0].text(2))
            + String(
                ": a table of this storage engine gives no consistent snapshot,"
                " which a read needs; komira reads InnoDB tables and views"
            )
        )
    return rows[0].text(0)


def _describe_table(
    mut conn: MysqlConnection,
    mut reactor: _RX,
    target: _Target,
    name: String,
) raises -> List[MysqlColumnInfo]:
    """The columns of the table `name`, from `information_schema`."""
    var where = target.location()
    var rows = _fetch(conn, reactor, my_columns_sql(name))
    if len(rows) == 0:
        raise Error(String(DATABASE_TABLE_NOT_FOUND) + String(": describe ") + where)
    var columns = List[MysqlColumnInfo]()
    for i in range(len(rows)):
        var collation = String("")
        if not rows[i].is_null(5):
            collation = rows[i].text(5)
        columns.append(
            mysql_column_from_information_schema(
                where,
                rows[i].text(0),
                rows[i].text(1),
                rows[i].text(2),
                _number(rows[i], 3),
                _number(rows[i], 4),
                collation^,
            )
        )
    return columns^


def _describe_query(
    mut conn: MysqlConnection, mut reactor: _RX, target: _Target
) raises -> List[MysqlColumnInfo]:
    """The columns of the target's query, from COM_STMT_PREPARE: the statement
    is closed, never run."""
    try:
        conn.start_prepare(target.sql)
    except e:
        raise Error(String(e))
    _ = _poll(conn, reactor)
    var definitions = conn.columns()
    if len(definitions) == 0:
        raise Error(
            String(DATABASE_QUERY_NOT_ONE_RESULT)
            + String(": describe ")
            + target.location()
            + String(": the statement returns no columns")
        )
    return _from_definitions(definitions, target.location())


def _from_definitions(
    definitions: List[MysqlColumn], where: String
) raises -> List[MysqlColumnInfo]:
    var columns = List[MysqlColumnInfo]()
    for i in range(len(definitions)):
        columns.append(mysql_column_from_definition(where, definitions[i]))
    return columns^


def _describe(
    mut conn: MysqlConnection, mut reactor: _RX, target: _Target
) raises -> List[MysqlColumnInfo]:
    if target.query:
        return _describe_query(conn, reactor, target)
    return _describe_table(conn, reactor, target, _find_table(conn, reactor, target))


def _projected(
    columns: List[MysqlColumnInfo],
    projection: Optional[List[String]],
    location: String,
) raises -> List[MysqlColumnInfo]:
    """The columns a table scan reads: `projection` in its order, or every
    column when there is none. A projected name the table does not have is
    refused as a dropped column."""
    var out = List[MysqlColumnInfo]()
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


def _read(
    mut conn: MysqlConnection,
    mut reactor: _RX,
    target: _Target,
    sql: String,
    var columns: List[MysqlColumnInfo],
    learned: Schema,
    mut batches: Slab[RecordBatch],
) raises:
    """Run `sql` and append its rows as batches. For a table `columns` are the
    ones its SELECT names; for a query they are replaced by the column
    definitions the server answers with, which are compared with `learned`."""
    _start(conn, sql)
    var reader = MysqlRowReader(target.location(), columns.copy())
    var answered = False
    while True:
        var status = _poll(conn, reactor)
        if status == MYSQL_COLUMNS:
            answered = True
            if target.query:
                var now = _from_definitions(conn.columns(), target.location())
                check_schema_unchanged(
                    learned, mysql_columns_schema(now), target.location()
                )
                reader = MysqlRowReader(target.location(), now^)
        elif status == MYSQL_ROW:
            reader.append(conn.take_row())
            if reader.rows() >= MYSQL_SCAN_BATCH_ROWS:
                batches.append(reader.take())
        else:
            break
    if not answered:
        raise Error(
            String(DATABASE_QUERY_NOT_ONE_RESULT)
            + String(": read ")
            + target.location()
            + String(": the statement returns no columns")
        )
    if reader.rows() > 0:
        batches.append(reader.take())


struct MysqlScanResolver[L: DbLoginSource](ScanMorselResolver, Movable, Deinitable):
    """The resolver of `komira.mysql.query` when `query` is true, of
    `komira.mysql.table` otherwise, reading under the logins `L` hands out.
    `trust_pem`, when given, is the only set of roots the server's certificate
    may chain to (otherwise the system's roots); `pushdown` false writes no
    WHERE and no LIMIT."""

    var _query: Bool
    var _logins: Self.L
    var _trust_pem: Optional[String]
    var _pushdown: Bool

    def __init__(
        out self,
        query: Bool,
        var logins: Self.L,
        var trust_pem: Optional[String] = None,
        pushdown: Bool = True,
    ):
        self._query = query
        self._logins = logins^
        self._trust_pem = trust_pem^
        self._pushdown = pushdown

    def epoch(self) -> UInt64:
        return SCAN_EPOCH_NONE

    def is_bound(self, kind_id: UInt32, handle: Int) -> Bool:
        return False

    def resolve_snapshot(self, binding: ScanBinding) raises -> UInt64:
        self._refuse_foreign(binding, String("resolve"))
        return UInt64(0)

    def descriptor(self) -> ScanKindDescriptor:
        if self._query:
            return mysql_query_descriptor()
        return mysql_table_descriptor()

    def build_binding(self, params: ScanParams) raises -> ScanBinding:
        """Refuses: a MySQL binding is learned with a credential's login, on
        the caller's reactor (`learn_binding`), and this call has neither.
        The params are checked first, then the login source is asked for the
        login of no name, which it refuses with its own message; nothing
        connects.

        Raises:
            DATABASE_LOCATION_REFUSED, DATABASE_PARTITION_UNSUPPORTED: the
                params (`mysql_binding_from_params`).
            The login source's refusal of the name "".
            CREDENTIAL_UNBOUND: a login source that gave a login for no
                name.
        """
        var checked = mysql_binding_from_params(
            self._kind_id(), params, Schema(), String("")
        )
        var target = _Target(self._query, checked.params)
        _ = self._logins.login(String(""), target.location())
        raise Error(
            String("CREDENTIAL_UNBOUND: build ")
            + target.location()
            + String(": a MySQL binding is learned with a credential's")
            + String(" login on the caller's reactor (learn_binding)")
        )

    def learn_binding(
        self,
        params: ScanParams,
        credential: String,
        mut reactor: Reactor[NoopSink],
    ) raises -> ScanBinding:
        """The binding for `params` carrying the columns the server has now
        and the name `credential`: connect, learn the columns, quit, on the
        caller's `reactor`. No transaction is opened and no row is read.

        Raises:
            DATABASE_LOCATION_REFUSED, DATABASE_PARTITION_UNSUPPORTED: the
                params (`mysql_binding_from_params`).
            CREDENTIAL_UNBOUND, CREDENTIAL_KIND_MISMATCH: the login source
                has no usable login under `credential`.
            DATABASE_AUTH_FAILED, DATABASE_AUTH_METHOD_UNSUPPORTED,
            DATABASE_TLS_REQUIRED, DATABASE_TLS_VERIFY_FAILED,
            DATABASE_TRANSPORT, DATABASE_PROTOCOL_UNSUPPORTED: the
                connection.
            DATABASE_TABLE_NOT_FOUND, DATABASE_TABLE_AMBIGUOUS,
            DATABASE_SNAPSHOT_UNAVAILABLE, DATABASE_QUERY_NOT_ONE_RESULT,
            DATABASE_TYPE_UNSUPPORTED, DATABASE_SERVER_ERROR: the table or
                the statement.
        """
        var checked = mysql_binding_from_params(
            self._kind_id(), params, Schema(), credential
        )
        var target = _Target(self._query, checked.params)
        var conn = _connect(
            self._logins, reactor, target, credential, self._trust_pem
        )
        var columns = _describe(conn, reactor, target)
        _quit(conn, reactor)
        return mysql_binding_from_params(
            self._kind_id(),
            checked.params,
            mysql_columns_schema(columns),
            credential,
        )

    def open_scan(
        self, req: ScanRequest, mut reactor: Reactor[NoopSink]
    ) raises -> ScanOpened:
        """Read the scan `req.binding` names, in one transaction, on the
        caller's `reactor`. A limit of 0, the reader's probe of the columns,
        reads nothing and opens no connection: the binding already holds the columns `learn_binding`
        learned, and a query is never run for rows it would not return.

        Raises:
            SCAN_RESOLVER_FOREIGN_KIND: the binding is of another kind.
            DATABASE_LOCATION_REFUSED: the binding's params.
            DATABASE_SCHEMA_CHANGED: the server's columns now are not the
                binding's.
            CREDENTIAL_UNBOUND, CREDENTIAL_KIND_MISMATCH, DATABASE_AUTH_FAILED,
            DATABASE_AUTH_METHOD_UNSUPPORTED, DATABASE_TLS_REQUIRED,
            DATABASE_TLS_VERIFY_FAILED, DATABASE_TRANSPORT,
            DATABASE_PROTOCOL_UNSUPPORTED, DATABASE_TABLE_NOT_FOUND,
            DATABASE_TABLE_AMBIGUOUS, DATABASE_SNAPSHOT_UNAVAILABLE,
            DATABASE_QUERY_NOT_ONE_RESULT, DATABASE_TYPE_UNSUPPORTED,
            DATABASE_SERVER_ERROR, DATABASE_VALUE_UNREPRESENTABLE,
            STORAGE_MALFORMED: the connection, the statement or its values.
        """
        self._refuse_foreign(req.binding, String("open"))
        var credential = req.binding.credential.copy()
        var checked = mysql_binding_from_params(
            self._kind_id(), req.binding.params, req.binding.schema, credential
        )
        var batches = Slab[RecordBatch]()
        if req.has_limit() and req.limit == Int64(0):
            return ScanOpened(ArcPointer(batches^), ScanParams())
        var target = _Target(self._query, checked.params)
        var conn = _connect(
            self._logins, reactor, target, credential, self._trust_pem
        )
        _execute(conn, reactor, String(MY_ISOLATION))
        _execute(conn, reactor, String(MY_SNAPSHOT))
        if self._query:
            _read(
                conn,
                reactor,
                target,
                target.sql,
                List[MysqlColumnInfo](),
                req.binding.schema,
                batches,
            )
        else:
            var name = _find_table(conn, reactor, target)
            var now = _describe_table(conn, reactor, target, name)
            check_schema_unchanged(
                req.binding.schema, mysql_columns_schema(now), target.location()
            )
            var read = _projected(now, req.projection, target.location())
            var items = List[String]()
            for i in range(len(read)):
                items.append(
                    _select_item(read[i].name, read[i].kind == MY_COL_FLOAT32)
                )
            var conditions = List[String]()
            var limit = -1
            if self._pushdown:
                if req.predicate:
                    conditions = mysql_pushed_conditions(
                        now, req.predicate.value()
                    )
                limit = mysql_pushed_limit(Bool(req.predicate), req.limit)
            _read(
                conn,
                reactor,
                target,
                _select_sql(name, items, conditions, limit),
                read^,
                req.binding.schema,
                batches,
            )
        _execute(conn, reactor, String(MY_COMMIT))
        _quit(conn, reactor)
        return ScanOpened(ArcPointer(batches^), ScanParams())

    def _kind_id(self) -> UInt32:
        if self._query:
            return mysql_query_kind_id()
        return mysql_table_kind_id()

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


def mysql_table_resolver[
    L: DbLoginSource
](var logins: L) -> ErasedScanMorselResolver:
    """The resolver of `komira.mysql.table`, erased for registration: system
    roots, pushdown on."""
    return ErasedScanMorselResolver.erase(MysqlScanResolver[L](False, logins^))


def mysql_query_resolver[
    L: DbLoginSource
](var logins: L) -> ErasedScanMorselResolver:
    """The resolver of `komira.mysql.query`, erased for registration: system
    roots, pushdown on."""
    return ErasedScanMorselResolver.erase(MysqlScanResolver[L](True, logins^))
