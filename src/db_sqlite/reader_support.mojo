# =============================================================================
# db_sqlite/reader_support.mojo — the private helpers of SqliteTableReader:
# the declared-type table's kinds, one column's values of one batch, the
# value parsers, and the message and byte helpers. Internal to this package:
# __init__.mojo does not re-export it, and only table_reader.mojo imports it.
# The declared-type table, the storage-class rules and the message shapes are
# described in the header of table_reader.mojo.
# =============================================================================

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.column_builder import ColumnBuilder
from arrow.string_builder import ArrowStringBuilder
from byte_buffer.heap_region import HeapRegion
from datetime import days_from_date

from db_sqlite.ffi import (
    _FfiByte,
    SQLITE_BUSY,
    SQLITE_LOCKED,
    SQLITE_CANTOPEN,
    SQLITE_NOTADB,
    SQLITE_READONLY_CANTINIT,
    SQLITE_READONLY_DIRECTORY,
    SQLITE_INTEGER,
    SQLITE_FLOAT,
    SQLITE_TEXT,
)


# The komira type a declared type selects (the table in the header).
comptime _BIGINT = 0
comptime _VARCHAR = 1
comptime _BLOB = 2
comptime _DOUBLE = 3
comptime _DATE = 4
comptime _TIMESTAMP = 5
comptime _BOOLEAN = 6

comptime _MICROS_PER_DAY: Int64 = 86_400_000_000



# =============================================================================
# One column's values of one batch.
# =============================================================================
struct _ColumnValues(Copyable, Movable):
    var kind: Int
    var ints: List[Int64]  # BIGINT, TIMESTAMP, BOOLEAN (0 or 1)
    var days: List[Int32]  # DATE
    var floats: List[Float64]  # DOUBLE
    var valid: List[Bool]  # BIGINT, TIMESTAMP, BOOLEAN, DATE, DOUBLE
    var bytes: ArrowStringBuilder  # VARCHAR, BLOB (it tracks its own nulls)

    def __init__(out self, kind: Int):
        self.kind = kind
        self.ints = List[Int64]()
        self.days = List[Int32]()
        self.floats = List[Float64]()
        self.valid = List[Bool]()
        self.bytes = ArrowStringBuilder()

    def append_null(mut self):
        if self.kind == _VARCHAR or self.kind == _BLOB:
            self.bytes.push_null()
            return
        self.valid.append(False)
        if self.kind == _DATE:
            self.days.append(Int32(0))
        elif self.kind == _DOUBLE:
            self.floats.append(Float64(0))
        else:
            self.ints.append(Int64(0))

    def append_int(mut self, v: Int64):
        self.valid.append(True)
        self.ints.append(v)

    def append_day(mut self, v: Int32):
        self.valid.append(True)
        self.days.append(v)

    def append_float(mut self, v: Float64):
        self.valid.append(True)
        self.floats.append(v)

    def append_bytes(mut self, v: List[UInt8]):
        self.bytes.push_bytes(Span(v))

    def build(self) raises -> Column[HeapRegion]:
        if self.kind == _VARCHAR:
            return self.bytes.copy().build()
        if self.kind == _BLOB:
            return self.bytes.copy().build_binary()
        if self.kind == _DATE:
            var b = ColumnBuilder[DType.int32].with_capacity(len(self.valid))
            for i in range(len(self.valid)):
                if self.valid[i]:
                    b.append(self.days[i])
                else:
                    b.append_null()
            var col = b^.materialize()
            col.arrow_type = ArrowType.DATE32
            return col^
        if self.kind == _DOUBLE:
            var b = ColumnBuilder[DType.float64].with_capacity(len(self.valid))
            for i in range(len(self.valid)):
                if self.valid[i]:
                    b.append(self.floats[i])
                else:
                    b.append_null()
            return b^.materialize()
        if self.kind == _BOOLEAN:
            var b = ColumnBuilder[DType.bool].with_capacity(len(self.valid))
            for i in range(len(self.valid)):
                if self.valid[i]:
                    b.append(Scalar[DType.bool](self.ints[i] != 0))
                else:
                    b.append_null()
            return b^.materialize()
        var b = ColumnBuilder[DType.int64].with_capacity(len(self.valid))
        for i in range(len(self.valid)):
            if self.valid[i]:
                b.append(self.ints[i])
            else:
                b.append_null()
        var col = b^.materialize()
        if self.kind == _TIMESTAMP:
            col.arrow_type = ArrowType.TIMESTAMP_US
        return col^


# =============================================================================
# Pure helpers.
# =============================================================================
def _kind_of_declared_type(decl: String) -> Int:
    """The komira type of a declared type, by the first matching row of the
    module header's table."""
    var t = decl.upper()
    if "INT" in t:
        return _BIGINT
    if "CHAR" in t or "CLOB" in t or "TEXT" in t:
        return _VARCHAR
    if "BLOB" in t or t.byte_length() == 0:
        return _BLOB
    if "REAL" in t or "FLOA" in t or "DOUB" in t or "DEC" in t or "NUM" in t:
        return _DOUBLE
    if "TIME" in t:
        return _TIMESTAMP
    if "DATE" in t:
        return _DATE
    if "BOOL" in t:
        return _BOOLEAN
    return _VARCHAR


def _arrow_type(kind: Int) -> ArrowType:
    if kind == _BIGINT:
        return ArrowType.INT64
    if kind == _BLOB:
        return ArrowType.BINARY
    if kind == _DOUBLE:
        return ArrowType.FLOAT64
    if kind == _DATE:
        return ArrowType.DATE32
    if kind == _TIMESTAMP:
        return ArrowType.TIMESTAMP_US
    if kind == _BOOLEAN:
        return ArrowType.BOOL
    return ArrowType.STRING


def _type_name(kind: Int) -> String:
    if kind == _BIGINT:
        return "BIGINT"
    if kind == _DOUBLE:
        return "DOUBLE"
    if kind == _DATE:
        return "DATE"
    if kind == _TIMESTAMP:
        return "TIMESTAMP"
    if kind == _BOOLEAN:
        return "BOOLEAN"
    return "VARCHAR"  # BLOB takes every storage class, so is never named


def _storage_class_name(cls: Int32) -> String:
    if cls == SQLITE_INTEGER:
        return "integer"
    if cls == SQLITE_FLOAT:
        return "real"
    if cls == SQLITE_TEXT:
        return "text"
    return "blob"  # NULL is never a mismatch


def _location(path: String, table: Optional[String]) -> String:
    var s = String("sqlite:") + path
    if table:
        s += String(" table=") + table.value()
    return s^


def _open_failure(path: String, rc: Int32) -> Error:
    """The file exists (checked before the open) and SQLite could not open it
    read-only."""
    return Error(
        String("STORAGE_ACCESS_DENIED: open sqlite:")
        + path
        + ": the file cannot be opened for reading (rc="
        + String(Int(rc))
        + ")"
    )


def _read_failure(
    path: String, table: Optional[String], rc: Int32, busy_timeout_ms: Int
) -> Error:
    """Name a failed prepare or step by its extended result code `rc`.

    After a successful read-only open, CANTOPEN, READONLY_DIRECTORY and
    READONLY_CANTINIT come from the WAL side files: a WAL database read-only
    needs its -shm (and -wal) file to exist or to be creatable, and komira
    does not fall back to reading it as immutable."""
    var primary = rc & 0xFF
    var op = String("read ") + _location(path, table)
    if primary == SQLITE_BUSY or primary == SQLITE_LOCKED:
        return Error(
            String("DATABASE_BUSY: ")
            + op
            + ": the database stayed locked past the busy timeout of "
            + String(busy_timeout_ms)
            + " ms"
        )
    if primary == SQLITE_NOTADB:
        return Error(
            String("DATABASE_FILE_NOT_A_DATABASE: ")
            + op
            + ": the file is not a SQLite database"
        )
    if (
        primary == SQLITE_CANTOPEN
        or rc == SQLITE_READONLY_DIRECTORY
        or rc == SQLITE_READONLY_CANTINIT
    ):
        return Error(
            String("STORAGE_ACCESS_DENIED: ")
            + op
            + ": the WAL database's shared-memory file '"
            + path
            + "-shm' does not exist and cannot be created: its directory is"
            + " read-only"
        )
    return Error(
        String("DATABASE_SERVER_ERROR: ") + op + " rc=" + String(Int(rc))
    )


def _quote_identifier(name: String) -> String:
    """`name` as a SQL identifier: in double quotes, each double quote
    doubled."""
    var out = List[UInt8]()
    out.append(UInt8(ord('"')))
    var b = name.as_bytes()
    for i in range(len(b)):
        out.append(b[i])
        if b[i] == UInt8(ord('"')):
            out.append(b[i])
    out.append(UInt8(ord('"')))
    return String(unsafe_from_utf8=Span(out))


def _two_digits(b: List[UInt8], at: Int) -> Int:
    """The number written by the two ASCII digits at `at`, or -1."""
    var hi = Int(b[at]) - ord("0")
    var lo = Int(b[at + 1]) - ord("0")
    if hi < 0 or hi > 9 or lo < 0 or lo > 9:
        return -1
    return hi * 10 + lo


def _parse_date(b: List[UInt8]) -> Optional[Int]:
    """Days since 1970-01-01 of `YYYY-MM-DD` in the first ten bytes of `b`, or
    None. Bytes after the tenth are not read: a DATE value must be exactly
    ten bytes, and a TIMESTAMP value's time follows them."""
    if len(b) < 10 or b[4] != UInt8(ord("-")) or b[7] != UInt8(ord("-")):
        return None
    var y1 = _two_digits(b, 0)
    var y2 = _two_digits(b, 2)
    var m = _two_digits(b, 5)
    var d = _two_digits(b, 8)
    if y1 < 0 or y2 < 0 or m < 0 or d < 0:
        return None
    try:
        return days_from_date(y1 * 100 + y2, m, d)
    except:
        return None


def _parse_timestamp(b: List[UInt8]) -> Optional[Int64]:
    """Microseconds since 1970-01-01 00:00 of
    `YYYY-MM-DD[( |T)HH:MM[:SS[.f{1,6}]]]`, or None."""
    var n = len(b)
    var days = _parse_date(b)
    if not days:
        return None
    var micros = Int64(days.value()) * _MICROS_PER_DAY
    if n == 10:
        return micros
    if n < 16 or (b[10] != UInt8(ord(" ")) and b[10] != UInt8(ord("T"))):
        return None
    var hh = _two_digits(b, 11)
    var mm = _two_digits(b, 14)
    if b[13] != UInt8(ord(":")) or hh < 0 or hh > 23 or mm < 0 or mm > 59:
        return None
    var secs = hh * 3600 + mm * 60
    var frac = 0
    if n > 16:
        if n < 19 or b[16] != UInt8(ord(":")):
            return None
        var ss = _two_digits(b, 17)
        if ss < 0 or ss > 59:
            return None
        secs += ss
        if n > 19:
            var digits = n - 20
            if b[19] != UInt8(ord(".")) or digits < 1 or digits > 6:
                return None
            for i in range(20, n):
                var v = Int(b[i]) - ord("0")
                if v < 0 or v > 9:
                    return None
                frac = frac * 10 + v
            for _ in range(6 - digits):
                frac *= 10
    return micros + Int64(secs) * 1_000_000 + Int64(frac)


def _copy_bytes(p: _FfiByte, n: Int) -> List[UInt8]:
    """Copy `n` bytes that sqlite owns into an owned List."""
    var out = List[UInt8](capacity=n)
    # SAFETY: `p` is a sqlite-owned buffer of exactly `n` bytes, valid until
    # the next step, reset or finalize of its statement; every byte is copied
    # here and `p` is not kept. With `n` 0 nothing is read.
    for i in range(n):
        out.append(p[i])
    return out^


def _c_string(p: _FfiByte) -> String:
    """Copy a sqlite-owned NUL-terminated UTF-8 string; NULL reads as ""."""
    var out = List[UInt8]()
    if Int(p) == 0:
        return String()
    # SAFETY: `p` is a sqlite-owned NUL-terminated string valid until its
    # statement is finalized; it is read up to the NUL and not kept.
    var i = 0
    while p[i] != 0:
        out.append(p[i])
        i += 1
    return String(unsafe_from_utf8=Span(out))


def _nul_terminated(s: String) -> List[UInt8]:
    """A NUL-terminated copy of `s`'s bytes, for a C `const char*`."""
    var out = List[UInt8](capacity=s.byte_length() + 1)
    var b = s.as_bytes()
    for i in range(len(b)):
        out.append(b[i])
    out.append(0)
    return out^
