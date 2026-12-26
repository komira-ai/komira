# =============================================================================
# komira_test_fake_postgres/script.mojo -- what the fake does, and what it saw
# =============================================================================
#
# `FakePgScript` says who may log in and how, whether the server speaks TLS,
# how many connections it serves (up to that many at the same time), and the
# answers for the statements a test expects: `FakePgParse` for a Parse (a
# RowDescription, an ErrorResponse or NoData), `FakePgCopy` for a simple Query
# that is a COPY (typed rows, or an ErrorResponse) and `FakePgQuery` for any
# other simple Query (text rows, an ErrorResponse, or a bare CommandComplete),
# and `FakePgCopyIn` for a simple Query that is a `COPY ... FROM STDIN (FORMAT
# binary)` (the tuples it receives are logged; a scripted row, or a refusal,
# ends it with an ErrorResponse). A statement the script does not hold is answered with ErrorResponse 42601
# and recorded.
#
# `FakePgLog` is what each connection sent: the startup user and database,
# every SQL text, and whether TLS and the login went through. Its entries are
# in one global order, the order the fake received them, so `position` can say
# which of two connections sent a statement first. It also holds every tuple a
# COPY in received and the number of CopyFail messages.
# =============================================================================

from .values import FakePgRow

# How the server asks for a login.
comptime FAKE_PG_AUTH_SCRAM: UInt8 = 0  # SCRAM-SHA-256, verified
comptime FAKE_PG_AUTH_MD5: UInt8 = 1  # an MD5 password request
comptime FAKE_PG_AUTH_CLEARTEXT: UInt8 = 2  # a cleartext password request

# The kinds of a Parse answer.
comptime FAKE_PG_PARSE_COLUMNS: UInt8 = 0
comptime FAKE_PG_PARSE_ERROR: UInt8 = 1
comptime FAKE_PG_PARSE_NO_DATA: UInt8 = 2
comptime FAKE_PG_PARSE_HANG_UP: UInt8 = 3

# The type modifier Postgres reports for a type without one.
comptime FAKE_PG_NO_TYPMOD: Int32 = -1


struct FakePgColumn(Copyable, Movable):
    """One column of a RowDescription: its name, type oid and type modifier
    (`FAKE_PG_NO_TYPMOD` for none)."""

    var name: String
    var type_oid: UInt32
    var type_modifier: Int32

    def __init__(
        out self,
        var name: String,
        type_oid: UInt32,
        type_modifier: Int32 = FAKE_PG_NO_TYPMOD,
    ):
        self.name = name^
        self.type_oid = type_oid
        self.type_modifier = type_modifier


struct FakePgParse(Copyable, Movable):
    """The answer to a Parse whose SQL is exactly `sql`."""

    var sql: String
    var kind: UInt8
    var columns: List[FakePgColumn]
    var sqlstate: String

    def __init__(
        out self,
        var sql: String,
        kind: UInt8,
        var columns: List[FakePgColumn],
        var sqlstate: String,
    ):
        self.sql = sql^
        self.kind = kind
        self.columns = columns^
        self.sqlstate = sqlstate^

    @staticmethod
    def with_columns(var sql: String, var columns: List[FakePgColumn]) -> FakePgParse:
        """ParseComplete, then a RowDescription of `columns`."""
        return FakePgParse(sql^, FAKE_PG_PARSE_COLUMNS, columns^, String(""))

    @staticmethod
    def error(var sql: String, var sqlstate: String) -> FakePgParse:
        """An ErrorResponse with `sqlstate` at Parse, as Postgres answers a
        missing relation."""
        return FakePgParse(sql^, FAKE_PG_PARSE_ERROR, List[FakePgColumn](), sqlstate^)

    @staticmethod
    def no_data(var sql: String) -> FakePgParse:
        """ParseComplete, then NoData (a statement that returns no rows)."""
        return FakePgParse(
            sql^, FAKE_PG_PARSE_NO_DATA, List[FakePgColumn](), String("")
        )

    @staticmethod
    def hang_up(var sql: String) -> FakePgParse:
        """No answer: the fake closes the connection, as a server that went
        away mid-statement does."""
        return FakePgParse(
            sql^, FAKE_PG_PARSE_HANG_UP, List[FakePgColumn](), String("")
        )


struct FakePgCopy(Copyable, Movable):
    """The answer to a simple Query that is exactly `sql`: a binary COPY of
    the scripted rows, or an ErrorResponse when `sqlstate` is not empty."""

    var sql: String
    var column_count: Int
    var tuples: List[UInt8]
    var row_count: Int
    var sqlstate: String

    def __init__(
        out self, var sql: String, column_count: Int, var sqlstate: String = ""
    ):
        self.sql = sql^
        self.column_count = column_count
        # Each tuple, behind its Int32 length: one CopyData of the answer.
        self.tuples = List[UInt8]()
        self.row_count = 0
        self.sqlstate = sqlstate^

    @staticmethod
    def error(var sql: String, var sqlstate: String) -> FakePgCopy:
        """An ErrorResponse with `sqlstate` instead of a COPY (25006 for a
        write in a read-only transaction)."""
        return FakePgCopy(sql^, 0, sqlstate^)

    def add_row(mut self, row: FakePgRow):
        """Append one tuple; the row's value count should equal
        `column_count`."""
        var t = row.tuple_bytes()
        var n = len(t)
        self.tuples.append(UInt8((n >> 24) & 0xFF))
        self.tuples.append(UInt8((n >> 16) & 0xFF))
        self.tuples.append(UInt8((n >> 8) & 0xFF))
        self.tuples.append(UInt8(n & 0xFF))
        for b in t:
            self.tuples.append(b)
        self.row_count += 1


struct FakePgCopyIn(Copyable, Movable):
    """A `COPY ... FROM STDIN (FORMAT binary)` the fake serves when a simple
    Query is exactly `sql`: CopyInResponse of `columns` binary columns, then
    the CopyData stream is checked and its tuples logged. `fail_at` and
    `refuse` script an ErrorResponse."""

    var sql: String
    var columns: Int
    var fail_row: Int  # the tuple, from 1, that ends the COPY; 0 for none
    var sqlstate: String
    var constraint: String
    var column: String
    var refused: Bool

    def __init__(out self, var sql: String, columns: Int):
        self.sql = sql^
        self.columns = columns
        self.fail_row = 0
        self.sqlstate = String("")
        self.constraint = String("")
        self.column = String("")
        self.refused = False

    @staticmethod
    def fail_at(
        var sql: String,
        columns: Int,
        row: Int,
        var sqlstate: String,
        var constraint: String = "",
        var column: String = "",
    ) -> FakePgCopyIn:
        """Once the `row`th tuple (from 1) has been read: ErrorResponse
        (`sqlstate`, with the constraint and column fields when they are not
        empty) and ReadyForQuery; every later CopyData, CopyDone or CopyFail
        of that COPY is dropped. Tuples before `row` are logged, tuple `row`
        is not."""
        var c = FakePgCopyIn(sql^, columns)
        c.fail_row = row
        c.sqlstate = sqlstate^
        c.constraint = constraint^
        c.column = column^
        return c^

    @staticmethod
    def refuse(var sql: String, var sqlstate: String) -> FakePgCopyIn:
        """An ErrorResponse with `sqlstate` instead of CopyInResponse."""
        var c = FakePgCopyIn(sql^, 0)
        c.refused = True
        c.sqlstate = sqlstate^
        return c^


# The kinds of a FakePgQuery answer.
comptime FAKE_PG_QUERY_ROWS: UInt8 = 0
comptime FAKE_PG_QUERY_ERROR: UInt8 = 1
comptime FAKE_PG_QUERY_COMMAND: UInt8 = 2


struct FakePgQuery(Copyable, Movable):
    """The answer to a simple Query whose text is exactly `sql`: text rows
    (a RowDescription of `names`, each column type oid 25, then one DataRow
    per row and CommandComplete `SELECT <rows>`), an ErrorResponse, or a bare
    CommandComplete."""

    var sql: String
    var kind: UInt8
    var names: List[String]
    var width: Int
    # Every row's values one after another, `width` to a row.
    var values: List[Optional[String]]
    var row_count: Int
    var text: String  # the SQLSTATE of an error, the tag of a command

    def __init__(out self, var sql: String, var names: List[String]):
        self.sql = sql^
        self.kind = FAKE_PG_QUERY_ROWS
        self.width = len(names)
        self.names = names^
        self.values = List[Optional[String]]()
        self.row_count = 0
        self.text = String("")

    def add_row(mut self, var values: List[Optional[String]]):
        """Append one row; `None` is NULL. `len(values)` should equal the
        number of names."""
        for v in values:
            self.values.append(v)
        self.row_count += 1

    @staticmethod
    def error(var sql: String, var sqlstate: String) -> FakePgQuery:
        """An ErrorResponse with `sqlstate`; the transaction becomes failed."""
        var q = FakePgQuery(sql^, List[String]())
        q.kind = FAKE_PG_QUERY_ERROR
        q.text = sqlstate^
        return q^

    @staticmethod
    def command(var sql: String, var tag: String) -> FakePgQuery:
        """No rows: CommandComplete `tag` (`SET` for SET TRANSACTION
        SNAPSHOT)."""
        var q = FakePgQuery(sql^, List[String]())
        q.kind = FAKE_PG_QUERY_COMMAND
        q.text = tag^
        return q^


struct FakePgScript(Movable):
    """What the fake does. `password` is verified by SCRAM-SHA-256 (a fixed
    salt, 4096 iterations) when `auth` is `FAKE_PG_AUTH_SCRAM`; `tls_accept`
    answers SSLRequest `S` (TLS with http_core's throwaway certificate) or
    `N`; `connections` is how many connections are served (up to that many at the
    same time, each on its own thread);
    `begin_sqlstate` and `commit_sqlstate`, when not empty, answer BEGIN and
    COMMIT with an ErrorResponse of that SQLSTATE; `commit_connection`, when
    not -1, limits the refused COMMIT to that connection (numbered as the
    log numbers them); `refuse_login_connection`, when not -1, answers that
    connection's right password with FATAL 28P01 as a wrong one;
    `commit_hang_up` logs a COMMIT and closes the connection with no answer."""

    var user: String
    var password: String
    var database: String
    var auth: UInt8
    var begin_sqlstate: String
    var commit_sqlstate: String
    var commit_connection: Int
    var refuse_login_connection: Int
    var commit_hang_up: Bool
    var tls_accept: Bool
    var connections: Int
    var parses: List[FakePgParse]
    var copies: List[FakePgCopy]
    var queries: List[FakePgQuery]
    var copy_ins: List[FakePgCopyIn]

    def __init__(
        out self,
        var user: String,
        var password: String,
        var database: String,
        auth: UInt8 = FAKE_PG_AUTH_SCRAM,
        tls_accept: Bool = True,
        connections: Int = 1,
        var begin_sqlstate: String = "",
        var commit_sqlstate: String = "",
        commit_connection: Int = -1,
        refuse_login_connection: Int = -1,
        commit_hang_up: Bool = False,
    ):
        self.user = user^
        self.password = password^
        self.database = database^
        self.auth = auth
        self.begin_sqlstate = begin_sqlstate^
        self.commit_sqlstate = commit_sqlstate^
        self.commit_connection = commit_connection
        self.refuse_login_connection = refuse_login_connection
        self.commit_hang_up = commit_hang_up
        self.tls_accept = tls_accept
        self.connections = connections
        self.parses = List[FakePgParse]()
        self.copies = List[FakePgCopy]()
        self.queries = List[FakePgQuery]()
        self.copy_ins = List[FakePgCopyIn]()

    def add_parse(mut self, var parse: FakePgParse):
        self.parses.append(parse^)

    def add_copy(mut self, var copy: FakePgCopy):
        self.copies.append(copy^)

    def add_query(mut self, var query: FakePgQuery):
        self.queries.append(query^)

    def add_copy_in(mut self, var copy_in: FakePgCopyIn):
        self.copy_ins.append(copy_in^)


# The kinds of a log entry.
comptime _LOG_USER: UInt8 = 0
comptime _LOG_DATABASE: UInt8 = 1
comptime _LOG_SQL: UInt8 = 2
comptime _LOG_TLS: UInt8 = 3
comptime _LOG_READY: UInt8 = 4


struct _LogEntry(Copyable, Movable):
    var connection: Int
    var kind: UInt8
    var text: String

    def __init__(out self, connection: Int, kind: UInt8, var text: String):
        self.connection = connection
        self.kind = kind
        self.text = text^


struct _CopiedRow(Copyable, Movable):
    var connection: Int
    var tuple: List[UInt8]

    def __init__(out self, connection: Int, var tuple: List[UInt8]):
        self.connection = connection
        self.tuple = tuple^


struct FakePgLog(Movable):
    """What each connection sent, in the order the fake received it (one
    global order across connections). Connections are numbered from 0 in the
    order they were accepted."""

    var _entries: List[_LogEntry]
    var _rows: List[_CopiedRow]
    var _copy_fails: List[Int]
    var _connections: Int

    def __init__(out self):
        self._entries = List[_LogEntry]()
        self._rows = List[_CopiedRow]()
        self._copy_fails = List[Int]()
        self._connections = 0

    def connections(self) -> Int:
        """How many connections were accepted."""
        return self._connections

    def open_connection(mut self) -> Int:
        """Number the next connection (the fake calls this on accept)."""
        self._connections += 1
        return self._connections - 1

    def record_user(mut self, connection: Int, var user: String):
        self._entries.append(_LogEntry(connection, _LOG_USER, user^))

    def record_database(mut self, connection: Int, var database: String):
        self._entries.append(_LogEntry(connection, _LOG_DATABASE, database^))

    def record_sql(mut self, connection: Int, var sql: String):
        self._entries.append(_LogEntry(connection, _LOG_SQL, sql^))

    def record_tls(mut self, connection: Int):
        self._entries.append(_LogEntry(connection, _LOG_TLS, String("")))

    def record_ready(mut self, connection: Int):
        self._entries.append(_LogEntry(connection, _LOG_READY, String("")))

    def record_copied_row(mut self, connection: Int, var tuple: List[UInt8]):
        self._rows.append(_CopiedRow(connection, tuple^))

    def record_copy_fail(mut self, connection: Int):
        self._copy_fails.append(connection)

    def _text(self, connection: Int, kind: UInt8) -> String:
        for e in self._entries:
            if e.connection == connection and e.kind == kind:
                return e.text
        return String("")

    def _has(self, connection: Int, kind: UInt8) -> Bool:
        for e in self._entries:
            if e.connection == connection and e.kind == kind:
                return True
        return False

    def user(self, connection: Int) -> String:
        """The user of connection `connection`'s StartupMessage, "" when it
        sent none."""
        return self._text(connection, _LOG_USER)

    def database(self, connection: Int) -> String:
        """The database of its StartupMessage, "" when it sent none."""
        return self._text(connection, _LOG_DATABASE)

    def tls(self, connection: Int) -> Bool:
        """Whether its TLS handshake finished."""
        return self._has(connection, _LOG_TLS)

    def ready(self, connection: Int) -> Bool:
        """Whether the server sent it ReadyForQuery after the login."""
        return self._has(connection, _LOG_READY)

    def statements(self, connection: Int) -> List[String]:
        """Every SQL text it sent (Parse and simple Query), in order."""
        var out = List[String]()
        for e in self._entries:
            if e.connection == connection and e.kind == _LOG_SQL:
                out.append(e.text)
        return out^

    def position(self, connection: Int, sql: String) -> Int:
        """The index, among every SQL text any connection sent in the order
        the fake received them, of the first text `sql` that `connection`
        sent; -1 when it sent none."""
        var at = 0
        for e in self._entries:
            if e.kind == _LOG_SQL:
                if e.connection == connection and e.text == sql:
                    return at
                at += 1
        return -1

    def connection_of(self, sql: String) -> Int:
        """The first connection that sent the SQL text `sql`; -1 when none
        did."""
        for e in self._entries:
            if e.kind == _LOG_SQL and e.text == sql:
                return e.connection
        return -1

    def copied_rows(self, connection: Int) -> List[List[UInt8]]:
        """Every tuple the connection's COPYs sent, in order, each as
        `FakePgRow.tuple_bytes` spells it (the Int16 field count, then the
        fields)."""
        var out = List[List[UInt8]]()
        for r in self._rows:
            if r.connection == connection:
                out.append(r.tuple.copy())
        return out^

    def copy_fails(self, connection: Int) -> Int:
        """How many CopyFail messages the connection sent during a COPY."""
        var n = 0
        for c in self._copy_fails:
            if c == connection:
                n += 1
        return n
