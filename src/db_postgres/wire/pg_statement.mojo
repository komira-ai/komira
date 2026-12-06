# =============================================================================
# db_postgres/wire/pg_statement.mojo — PreparedStatement
# =============================================================================
#
# The handle `PgConnection.prepare` returns. Its own module so that
# connection.mojo stays one file under the size limit; connection.mojo
# imports it, so `from db_postgres.wire.connection import PreparedStatement`
# still names it.
# =============================================================================

from db_postgres.wire.pgwire import owned_utf8_string


# =============================================================================
# PreparedStatement — a parsed + described server-side prepared statement.
# =============================================================================
struct PreparedStatement(Movable, Copyable):
    """A handle to a server-side prepared statement (created by
    `PgConnection.prepare`). Carries the statement name + the parameter type
    OIDs the server confirmed + the result column names / OIDs from the
    Describe reply. Reusable across many Bind/Execute round-trips.

    FLAT NAMES: the result column NAMES are stored flattened
    (`_rname_data: List[UInt8]` + `_rname_offsets: List[Int]`), NOT as a
    `List[String]`. A `List[String]` is a list of heap-owning elements (each
    String owns a buffer) — the same nested-heap-container family as
    `List[List[UInt8]]`. When `prepare()` returns this struct by value and it
    is moved into the caller's `stmt`, Mojo 1.0.0b1 mis-tracks the inner String
    buffers' liveness and corrupts tcmalloc (the crash was a `List::_realloc`
    SIGBUS on the NEXT allocation after the move). Every field here is now a
    SINGLE-level heap container (String + POD Lists), so the move is clean.
    """

    var name: String  # server-side statement name (unnamed == "")
    var param_oids: List[UInt32]  # confirmed parameter type OIDs (in order)
    var result_oids: List[UInt32]  # result column type OIDs
    # Flat result-column-name storage: name c == _rname_data[
    # _rname_offsets[c] : _rname_offsets[c+1]] (offsets len ncols+1).
    var _rname_data: List[UInt8]
    var _rname_offsets: List[Int]

    def __init__(
        out self,
        var name: String,
        var param_oids: List[UInt32],
        var result_oids: List[UInt32],
        var rname_data: List[UInt8],
        var rname_offsets: List[Int],
    ):
        self.name = name^
        self.param_oids = param_oids^
        self.result_oids = result_oids^
        self._rname_data = rname_data^
        self._rname_offsets = rname_offsets^

    def param_count(self) -> Int:
        return len(self.param_oids)

    def result_column_count(self) -> Int:
        var n = len(self._rname_offsets)
        return n - 1 if n > 0 else 0

    def result_column_name(self, c: Int) raises -> String:
        if c < 0 or c >= self.result_column_count():
            raise Error("PreparedStatement: result column index out of range")
        var out = List[UInt8]()
        for i in range(self._rname_offsets[c], self._rname_offsets[c + 1]):
            out.append(self._rname_data[i])
        return owned_utf8_string(out)
