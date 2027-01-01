# =============================================================================
# db_sqlite/sqlite_arg.mojo — SqliteArg: one value bound to a query parameter
# of SqliteTableReader.
# =============================================================================
#
# A SqliteArg holds one value of the four kinds SQLite binds: an INTEGER, a
# REAL, TEXT or a BLOB. The reader binds the n-th value of `args=` to the
# parameter `?n` (the first is `?1`), as SQLite's own bind of that kind. A
# value is never converted: an `integer` binds as INTEGER, so a comparison
# against a column follows SQLite's own affinity rules.
# =============================================================================

comptime _ARG_INTEGER = 0
comptime _ARG_REAL = 1
comptime _ARG_TEXT = 2
comptime _ARG_BLOB = 3


struct SqliteArg(Copyable, Movable):
    """One value bound to a query parameter: `SqliteArg.integer(7)`,
    `SqliteArg.real(2.5)`, `SqliteArg.text("eu")` or
    `SqliteArg.blob(bytes)`."""

    var kind: Int
    var int_value: Int64
    var real_value: Float64
    var text_value: String
    var blob_value: List[UInt8]

    def __init__(
        out self,
        kind: Int,
        int_value: Int64,
        real_value: Float64,
        var text_value: String,
        var blob_value: List[UInt8],
    ):
        self.kind = kind
        self.int_value = int_value
        self.real_value = real_value
        self.text_value = text_value^
        self.blob_value = blob_value^

    @staticmethod
    def integer(v: Int64) -> SqliteArg:
        """An INTEGER value."""
        return SqliteArg(_ARG_INTEGER, v, Float64(0), String(), List[UInt8]())

    @staticmethod
    def real(v: Float64) -> SqliteArg:
        """A REAL value."""
        return SqliteArg(_ARG_REAL, Int64(0), v, String(), List[UInt8]())

    @staticmethod
    def text(var v: String) -> SqliteArg:
        """A TEXT value (UTF-8)."""
        return SqliteArg(_ARG_TEXT, Int64(0), Float64(0), v^, List[UInt8]())

    @staticmethod
    def blob(var v: List[UInt8]) -> SqliteArg:
        """A BLOB value: the bytes as given, an empty list included."""
        return SqliteArg(_ARG_BLOB, Int64(0), Float64(0), String(), v^)
