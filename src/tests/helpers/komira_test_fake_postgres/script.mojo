# =============================================================================
# komira_test_fake_postgres/script.mojo -- what the fake does, and what it saw
# =============================================================================
#
# `FakePgScript` says who may log in and how, whether the server speaks TLS,
# how many connections it serves one after the other, and the answers for the
# statements a test expects: `FakePgParse` for a Parse (a RowDescription, an
# ErrorResponse or NoData) and `FakePgCopy` for a simple Query that is a COPY
# (typed rows, or an ErrorResponse). A statement the script does not hold is
# answered with ErrorResponse 42601 and recorded.
#
# `FakePgLog` is what each connection sent, in order: the startup user and
# database, every SQL text, and whether TLS and the login went through.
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


struct FakePgScript(Movable):
    """What the fake does. `password` is verified by SCRAM-SHA-256 (a fixed
    salt, 4096 iterations) when `auth` is `FAKE_PG_AUTH_SCRAM`; `tls_accept`
    answers SSLRequest `S` (TLS with http_core's throwaway certificate) or
    `N`; `connections` is how many connections are served in sequence;
    `begin_sqlstate` and `commit_sqlstate`, when not empty, answer BEGIN and
    COMMIT with an ErrorResponse of that SQLSTATE."""

    var user: String
    var password: String
    var database: String
    var auth: UInt8
    var begin_sqlstate: String
    var commit_sqlstate: String
    var tls_accept: Bool
    var connections: Int
    var parses: List[FakePgParse]
    var copies: List[FakePgCopy]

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
    ):
        self.user = user^
        self.password = password^
        self.database = database^
        self.auth = auth
        self.begin_sqlstate = begin_sqlstate^
        self.commit_sqlstate = commit_sqlstate^
        self.tls_accept = tls_accept
        self.connections = connections
        self.parses = List[FakePgParse]()
        self.copies = List[FakePgCopy]()

    def add_parse(mut self, var parse: FakePgParse):
        self.parses.append(parse^)

    def add_copy(mut self, var copy: FakePgCopy):
        self.copies.append(copy^)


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


struct FakePgLog(Movable):
    """What each connection sent, in order. Connections are numbered from 0 in
    the order they were accepted."""

    var _entries: List[_LogEntry]
    var _connections: Int

    def __init__(out self):
        self._entries = List[_LogEntry]()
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
