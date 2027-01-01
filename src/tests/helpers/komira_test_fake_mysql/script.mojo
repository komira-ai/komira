# =============================================================================
# komira_test_fake_mysql/script.mojo -- what the fake does, and what it saw
# =============================================================================
#
# `FakeMyScript` says who may log in and how, whether the greeting offers TLS,
# how many connections are served one after the other, and the answers for the
# statements a test expects: `add_query` for a COM_QUERY (a `FakeMyAnswer`),
# `add_prepare` and `add_prepare_error` for a COM_STMT_PREPARE. A statement the
# script does not hold is answered with ERR 1064 #42000 and recorded.
#
# `FakeMyLog` is what each connection sent, in order: the login's user and
# database, every COM_QUERY and COM_STMT_PREPARE text, the COM_STMT_CLOSE and
# COM_QUIT commands, and whether TLS and the login went through.
# =============================================================================

# How the server asks for a login.
comptime FAKE_MY_AUTH_FAST: UInt8 = 0  # caching_sha2 fast path, verified
comptime FAKE_MY_AUTH_FULL: UInt8 = 1  # caching_sha2 full path: the password
comptime FAKE_MY_AUTH_NATIVE: UInt8 = 2  # an auth switch to native password

# The kinds of an answer.
comptime _ANSWER_OK: UInt8 = 0
comptime _ANSWER_ERROR: UInt8 = 1
comptime _ANSWER_ROWS: UInt8 = 2
comptime _ANSWER_ROWS_THEN_CLOSE: UInt8 = 3
comptime _ANSWER_MORE_RESULTS: UInt8 = 4

# Column type bytes a test uses often (MYSQL_TYPE_*).
comptime FAKE_MY_TYPE_LONG: UInt8 = 3
comptime FAKE_MY_TYPE_VAR_STRING: UInt8 = 253
comptime FAKE_MY_TYPE_NEWDECIMAL: UInt8 = 246

# The charset of binary columns.
comptime FAKE_MY_CHARSET_BINARY: UInt16 = 63


struct FakeMyColumn(Copyable, Movable):
    """One column definition of a resultset or a prepared statement."""

    var name: String
    var type_code: UInt8
    var flags: UInt16
    var length: UInt32
    var decimals: UInt8
    var charset: UInt16

    def __init__(
        out self,
        var name: String,
        type_code: UInt8,
        flags: UInt16 = 0,
        length: UInt32 = 0,
        decimals: UInt8 = 0,
        charset: UInt16 = 255,
    ):
        self.name = name^
        self.type_code = type_code
        self.flags = flags
        self.length = length
        self.decimals = decimals
        self.charset = charset


def _lenenc(mut out: List[UInt8], n: Int):
    if n < 251:
        out.append(UInt8(n))
    elif n < 0x10000:
        out.append(0xFC)
        out.append(UInt8(n & 0xFF))
        out.append(UInt8((n >> 8) & 0xFF))
    else:
        out.append(0xFD)
        out.append(UInt8(n & 0xFF))
        out.append(UInt8((n >> 8) & 0xFF))
        out.append(UInt8((n >> 16) & 0xFF))


struct FakeMyRow(Copyable, Movable):
    """One row of a text resultset: each value a length-encoded string, or
    NULL."""

    var payload: List[UInt8]

    def __init__(out self):
        self.payload = List[UInt8]()

    def add_text(mut self, text: String):
        """Append a value, the text MySQL sends for its column."""
        _lenenc(self.payload, text.byte_length())
        self.payload.extend(text.as_bytes())

    def add_bytes(mut self, bytes: List[UInt8]):
        """Append a value of raw bytes (a binary column's)."""
        _lenenc(self.payload, len(bytes))
        self.payload.extend(Span(bytes))

    def add_null(mut self):
        """Append a NULL."""
        self.payload.append(0xFB)


struct FakeMyAnswer(Copyable, Movable):
    """The answer to a COM_QUERY."""

    var kind: UInt8
    var number: UInt16
    var sqlstate: String
    var column_list: List[FakeMyColumn]
    var row_list: List[FakeMyRow]

    def __init__(
        out self,
        kind: UInt8,
        number: UInt16,
        var sqlstate: String,
        var column_list: List[FakeMyColumn],
        var row_list: List[FakeMyRow],
    ):
        self.kind = kind
        self.number = number
        self.sqlstate = sqlstate^
        self.column_list = column_list^
        self.row_list = row_list^

    @staticmethod
    def ok() -> FakeMyAnswer:
        """An OK packet: no rows affected, autocommit."""
        return FakeMyAnswer(
            _ANSWER_OK,
            0,
            String(""),
            List[FakeMyColumn](),
            List[FakeMyRow](),
        )

    @staticmethod
    def error(number: UInt16, var sqlstate: String) -> FakeMyAnswer:
        """An ERR packet. Its text quotes the logged-in user and the
        scripted password, so a test sees a client that copied it."""
        return FakeMyAnswer(
            _ANSWER_ERROR,
            number,
            sqlstate^,
            List[FakeMyColumn](),
            List[FakeMyRow](),
        )

    @staticmethod
    def rows(
        var columns: List[FakeMyColumn], var rows: List[FakeMyRow]
    ) -> FakeMyAnswer:
        """A text resultset: the column count, the definitions and their
        EOF, the rows and the closing EOF."""
        return FakeMyAnswer(_ANSWER_ROWS, 0, String(""), columns^, rows^)

    @staticmethod
    def rows_then_close(
        var columns: List[FakeMyColumn], var rows: List[FakeMyRow]
    ) -> FakeMyAnswer:
        """The resultset's rows, then the connection closes before the
        closing EOF."""
        return FakeMyAnswer(
            _ANSWER_ROWS_THEN_CLOSE, 0, String(""), columns^, rows^
        )

    @staticmethod
    def more_results(
        var columns: List[FakeMyColumn], var rows: List[FakeMyRow]
    ) -> FakeMyAnswer:
        """A text resultset whose closing EOF says more results follow."""
        return FakeMyAnswer(
            _ANSWER_MORE_RESULTS, 0, String(""), columns^, rows^
        )


struct _Query(Copyable, Movable):
    var sql: String
    var answer: FakeMyAnswer

    def __init__(out self, var sql: String, var answer: FakeMyAnswer):
        self.sql = sql^
        self.answer = answer^


struct _Prepare(Copyable, Movable):
    var sql: String
    var columns: List[FakeMyColumn]
    var failed: Bool
    var number: UInt16
    var sqlstate: String

    def __init__(
        out self,
        var sql: String,
        var columns: List[FakeMyColumn],
        failed: Bool,
        number: UInt16,
        var sqlstate: String,
    ):
        self.sql = sql^
        self.columns = columns^
        self.failed = failed
        self.number = number
        self.sqlstate = sqlstate^


struct FakeMyScript(Movable):
    """What the fake does. `password` is verified by the caching_sha2 path
    `auth` names; `tls` puts CLIENT_SSL in the greeting (the TLS session uses
    http_core's throwaway certificate); `connections` is how many connections
    are served in sequence. A COM_QUERY text added twice answers in order,
    the last answer repeating; a COM_STMT_PREPARE text likewise."""

    var user: String
    var password: String
    var database: String
    var auth: UInt8
    var tls: Bool
    var connections: Int
    var queries: List[_Query]
    var prepares: List[_Prepare]

    def __init__(
        out self,
        var user: String,
        var password: String,
        var database: String,
        auth: UInt8 = FAKE_MY_AUTH_FAST,
        tls: Bool = True,
        connections: Int = 1,
    ):
        self.user = user^
        self.password = password^
        self.database = database^
        self.auth = auth
        self.tls = tls
        self.connections = connections
        self.queries = List[_Query]()
        self.prepares = List[_Prepare]()

    def add_query(mut self, var sql: String, var answer: FakeMyAnswer):
        """Answer a COM_QUERY of exactly `sql` with `answer`."""
        self.queries.append(_Query(sql^, answer^))

    def add_prepare(mut self, var sql: String, var columns: List[FakeMyColumn]):
        """Answer a COM_STMT_PREPARE of exactly `sql` with a statement whose
        result columns are `columns` (and no parameters)."""
        self.prepares.append(
            _Prepare(sql^, columns^, False, 0, String(""))
        )

    def add_prepare_error(
        mut self, var sql: String, number: UInt16, var sqlstate: String
    ):
        """Answer a COM_STMT_PREPARE of exactly `sql` with an ERR packet."""
        self.prepares.append(
            _Prepare(sql^, List[FakeMyColumn](), True, number, sqlstate^)
        )


# The kinds of a log entry.
comptime _LOG_USER: UInt8 = 0
comptime _LOG_DATABASE: UInt8 = 1
comptime _LOG_QUERY: UInt8 = 2
comptime _LOG_PREPARE: UInt8 = 3
comptime _LOG_CLOSE: UInt8 = 4
comptime _LOG_QUIT: UInt8 = 5
comptime _LOG_TLS: UInt8 = 6
comptime _LOG_LOGIN: UInt8 = 7


struct _LogEntry(Copyable, Movable):
    var connection: Int
    var kind: UInt8
    var text: String

    def __init__(out self, connection: Int, kind: UInt8, var text: String):
        self.connection = connection
        self.kind = kind
        self.text = text^


struct FakeMyLog(Movable):
    """What each connection sent, in order. Connections are numbered from 0
    in the order they were accepted."""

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

    def record(mut self, connection: Int, kind: UInt8, var text: String = ""):
        self._entries.append(_LogEntry(connection, kind, text^))

    def _text(self, connection: Int, kind: UInt8) -> String:
        for e in self._entries:
            if e.connection == connection and e.kind == kind:
                return e.text.copy()
        return String("")

    def _count(self, connection: Int, kind: UInt8) -> Int:
        var n = 0
        for e in self._entries:
            if e.connection == connection and e.kind == kind:
                n += 1
        return n

    def _texts(self, connection: Int, kind: UInt8) -> List[String]:
        var out = List[String]()
        for e in self._entries:
            if e.connection == connection and e.kind == kind:
                out.append(e.text.copy())
        return out^

    def user(self, connection: Int) -> String:
        """The user of connection `connection`'s login, "" when it sent
        none."""
        return self._text(connection, _LOG_USER)

    def database(self, connection: Int) -> String:
        """The database of its login, "" when it sent none."""
        return self._text(connection, _LOG_DATABASE)

    def tls(self, connection: Int) -> Bool:
        """Whether its TLS handshake finished."""
        return self._count(connection, _LOG_TLS) > 0

    def logged_in(self, connection: Int) -> Bool:
        """Whether the server accepted its login (sent OK)."""
        return self._count(connection, _LOG_LOGIN) > 0

    def queries(self, connection: Int) -> List[String]:
        """Every COM_QUERY text it sent, in order."""
        return self._texts(connection, _LOG_QUERY)

    def prepares(self, connection: Int) -> List[String]:
        """Every COM_STMT_PREPARE text it sent, in order."""
        return self._texts(connection, _LOG_PREPARE)

    def closes(self, connection: Int) -> Int:
        """How many COM_STMT_CLOSE commands it sent."""
        return self._count(connection, _LOG_CLOSE)

    def quit(self, connection: Int) -> Bool:
        """Whether it sent COM_QUIT."""
        return self._count(connection, _LOG_QUIT) > 0
