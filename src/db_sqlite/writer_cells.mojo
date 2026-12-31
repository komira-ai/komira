# =============================================================================
# db_sqlite/writer_cells.mojo — the type mapping of SqliteTableWriter and the
# values of one batch, encoded as the SQLite values the writer binds.
# Internal to this package: __init__.mojo does not re-export it.
#
# The mapping is what the pinned DuckDB's `sqlite` extension writes for the
# same value (held by test_sqlite_types_match_duckdb in
# tests/conformance/komira_sqlite_scan_conformance): the declared type of the
# column, the storage class of every value and its text.
# =============================================================================

from arrow.arrow_types import ArrowType
from arrow.record_batch import RecordBatch
from arrow.schema import Schema


# How a column's values are bound.
comptime _BIND_INTEGER = 0  # sqlite3_bind_int64
comptime _BIND_REAL = 1  # sqlite3_bind_double
comptime _BIND_TEXT = 2  # sqlite3_bind_text, UTF-8
comptime _BIND_BLOB = 3  # sqlite3_bind_blob


struct _ColumnPlan(Copyable, Movable):
    """One column of the frame: its name and Arrow type, the declared type its
    table column gets, and how its values are bound."""

    var name: String
    var arrow_type: ArrowType
    var zoned: Bool
    var declared: String
    var bind: Int

    def __init__(
        out self,
        name: String,
        arrow_type: ArrowType,
        zoned: Bool,
        declared: String,
        bind: Int,
    ):
        self.name = name
        self.arrow_type = arrow_type
        self.zoned = zoned
        self.declared = declared
        self.bind = bind


def _arrow_type_text(at: ArrowType, zoned: Bool) -> String:
    """A type as a refusal names it."""
    if zoned:
        return String(at) + " with a time zone"
    return String(at)


def _plan_column(
    name: String, at: ArrowType, zoned: Bool
) -> Optional[_ColumnPlan]:
    """The plan of a column of Arrow type `at` (`zoned`: it carries a time
    zone), or None for a type SQLite cannot hold as DuckDB's extension writes
    it: UINT64 and every 128-bit or wider integer, DECIMAL256, FLOAT16, a
    DATE64, a TIME with nanoseconds, a duration or an interval, a nested type,
    a union, a fixed-size binary, a view, the NULL type, and a timestamp of
    seconds or nanoseconds that carries a time zone."""
    if at == ArrowType.BOOL:
        return _ColumnPlan(name, at, zoned, "BIGINT", _BIND_INTEGER)
    if (
        at == ArrowType.INT8
        or at == ArrowType.INT16
        or at == ArrowType.INT32
        or at == ArrowType.INT64
        or at == ArrowType.UINT8
        or at == ArrowType.UINT16
        or at == ArrowType.UINT32
    ):
        return _ColumnPlan(name, at, zoned, "BIGINT", _BIND_INTEGER)
    if at == ArrowType.FLOAT32 or at == ArrowType.FLOAT64:
        return _ColumnPlan(name, at, zoned, "DOUBLE", _BIND_REAL)
    if (
        at == ArrowType.STRING
        or at == ArrowType.LARGE_STRING
        or at == ArrowType.DICTIONARY
        or at == ArrowType.DATE32
        or at == ArrowType.DECIMAL128
        or at == ArrowType.TIME32_S
        or at == ArrowType.TIME32_MS
        or at == ArrowType.TIME64_US
    ):
        return _ColumnPlan(name, at, zoned, "VARCHAR", _BIND_TEXT)
    if at.is_timestamp():
        if zoned and (at == ArrowType.TIMESTAMP_S or at == ArrowType.TIMESTAMP_NS):
            return None
        return _ColumnPlan(name, at, zoned, "VARCHAR", _BIND_TEXT)
    if at == ArrowType.BINARY or at == ArrowType.LARGE_BINARY:
        return _ColumnPlan(name, at, zoned, "BLOB", _BIND_BLOB)
    return None


# =============================================================================
# Text, in DuckDB's cast-to-VARCHAR spelling.
# =============================================================================
def _pad(n: Int, width: Int) -> String:
    """`n` (not negative) in decimal, zero-padded to `width` digits."""
    var s = String(n)
    while s.byte_length() < width:
        var padded = "0" + s
        s = padded^
    return s^


def _civil_from_days(days: Int) -> Tuple[Int, Int, Int]:
    """(year, month, day) of the proleptic Gregorian date `days` after
    1970-01-01; year 0 is 1 BC."""
    var z = days + 719468
    var era = z // 146097
    var doe = z - era * 146097
    var yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
    var doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
    var mp = (5 * doy + 2) // 153
    var day = doy - (153 * mp + 2) // 5 + 1
    var month = mp + 3 if mp < 10 else mp - 9
    var year = yoe + era * 400 + (1 if month <= 2 else 0)
    return (year, month, day)


def _date_text(days: Int) -> String:
    """`YYYY-MM-DD`, the year at least four digits, and a year before 1 as
    `<1 - year>-MM-DD (BC)`. DuckDB's infinite dates, the largest INT32 and
    its negation, are `infinity` and `-infinity`, as DuckDB casts them."""
    if days == Int(Int32.MAX):
        return "infinity"
    if days == -Int(Int32.MAX):
        return "-infinity"
    var ymd = _civil_from_days(days)
    var year = ymd[0]
    var bc = year <= 0
    if bc:
        year = 1 - year
    var s = _pad(year, 4) + "-" + _pad(ymd[1], 2) + "-" + _pad(ymd[2], 2)
    if bc:
        s += " (BC)"
    return s^


def _fraction_text(frac: Int, digits: Int) -> String:
    """`.` and the fraction of a second held in `digits` digits with its
    trailing zeros removed, or nothing when the fraction is zero."""
    if frac == 0:
        return String()
    var f = _pad(frac, digits)
    var b = f.as_bytes()
    var end = len(b)
    while b[end - 1] == 0x30:
        end -= 1
    return "." + String(f[byte=0:end])


def _time_of_day_text(seconds: Int, frac: Int, digits: Int) -> String:
    return (
        _pad(seconds // 3600, 2)
        + ":"
        + _pad((seconds // 60) % 60, 2)
        + ":"
        + _pad(seconds % 60, 2)
        + _fraction_text(frac, digits)
    )


def _timestamp_text(value: Int64, at: ArrowType, zoned: Bool) -> String:
    """A timestamp of Arrow type `at` as DuckDB casts it to VARCHAR:
    `YYYY-MM-DD HH:MM:SS[.f]`, with `+00` after it for a zoned one (an instant
    shown in UTC); the largest INT64 as `infinity` and its negation as
    `-infinity`."""
    if value == Int64.MAX:
        return "infinity"
    if value == -Int64.MAX:
        return "-infinity"
    var per = 1_000_000
    var digits = 6
    if at == ArrowType.TIMESTAMP_S:
        per = 1
        digits = 0
    elif at == ArrowType.TIMESTAMP_MS:
        per = 1_000
        digits = 3
    elif at == ArrowType.TIMESTAMP_NS:
        per = 1_000_000_000
        digits = 9
    var v = Int(value)
    # Floor division and modulo: a time before 1970 is the day before at a
    # positive time of day.
    var secs = v // per
    var s = (
        _date_text(secs // 86_400)
        + " "
        + _time_of_day_text(secs % 86_400, v % per, digits)
    )
    if zoned:
        s += "+00"
    return s^


def _time_text(value: Int64, at: ArrowType) -> String:
    """A TIME as DuckDB casts it to VARCHAR: `HH:MM:SS[.f]`."""
    var per = 1_000_000
    var digits = 6
    if at == ArrowType.TIME32_S:
        per = 1
        digits = 0
    elif at == ArrowType.TIME32_MS:
        per = 1_000
        digits = 3
    var v = Int(value)
    return _time_of_day_text(v // per, v % per, digits)


def _decimal_text(value: Scalar[DType.int128], scale: Int) -> String:
    """A DECIMAL's exact text: its digits with a point before the last
    `scale` of them (`12.50`, `-0.05`, `0.00`, `42`)."""
    var neg = value < 0
    var mag = -value if neg else value
    var rev = List[UInt8]()
    while mag > 0:
        var q = mag // 10
        rev.append(UInt8(0x30 + Int((mag - q * 10).cast[DType.int64]())))
        mag = q
    while len(rev) <= scale:
        rev.append(UInt8(0x30))
    var out = List[UInt8]()
    if neg:
        out.append(UInt8(0x2D))
    var n = len(rev)
    for i in range(n):
        if scale > 0 and i == n - scale:
            out.append(UInt8(0x2E))
        out.append(rev[n - 1 - i])
    return String(unsafe_from_utf8=out)


# =============================================================================
# One column of a row range, as bind values.
# =============================================================================
struct _Cells(Movable):
    """One column's values of `count` rows, ready to bind. Row `r` is NULL
    unless `valid[r]`; an INTEGER is `ints[r]`, a REAL `reals[r]`; TEXT and
    BLOB bytes are `data[starts[r] : starts[r + 1] - 1]`, each followed by one
    NUL byte so that the pointer to a cell is never the NULL pointer (SQLite
    binds NULL for it, not an empty value)."""

    var valid: List[Bool]
    var ints: List[Int64]
    var reals: List[Float64]
    var data: List[UInt8]
    var starts: List[Int]

    def __init__(out self, rows: Int):
        self.valid = List[Bool](capacity=rows)
        self.ints = List[Int64]()
        self.reals = List[Float64]()
        self.data = List[UInt8]()
        self.starts = List[Int]()
        self.starts.append(0)

    def null(mut self):
        self.valid.append(False)
        self.ints.append(0)
        self.reals.append(0.0)
        self.starts.append(len(self.data))

    def integer(mut self, v: Int64):
        self.valid.append(True)
        self.ints.append(v)
        self.reals.append(0.0)
        self.starts.append(len(self.data))

    def real(mut self, v: Float64):
        self.valid.append(True)
        self.ints.append(0)
        self.reals.append(v)
        self.starts.append(len(self.data))

    def text(mut self, s: String):
        self.valid.append(True)
        self.ints.append(0)
        self.reals.append(0.0)
        self.data.extend(Span(s.as_bytes()))
        self.data.append(0)
        self.starts.append(len(self.data))

    def bytes(mut self, b: List[UInt8]):
        self.valid.append(True)
        self.ints.append(0)
        self.reals.append(0.0)
        self.data.extend(Span(b))
        self.data.append(0)
        self.starts.append(len(self.data))


def _int_cells[
    dtype: DType
](batch: RecordBatch, c: Int, start: Int, count: Int, mut cells: _Cells) raises:
    var arr = batch.column_at(c).as_primitive[dtype]()
    for r in range(start, start + count):
        if arr.is_null(r):
            cells.null()
        else:
            cells.integer(arr.get(r).cast[DType.int64]())


def _float_cells[
    dtype: DType
](batch: RecordBatch, c: Int, start: Int, count: Int, mut cells: _Cells) raises:
    var arr = batch.column_at(c).as_primitive[dtype]()
    for r in range(start, start + count):
        if arr.is_null(r):
            cells.null()
        else:
            cells.real(arr.get(r).cast[DType.float64]())


def _encode_column(
    batch: RecordBatch, c: Int, plan: _ColumnPlan, start: Int, count: Int
) raises -> _Cells:
    """Rows `start` to `start + count` of column `c`, encoded as the plan
    says."""
    var cells = _Cells(count)
    var at = plan.arrow_type
    ref col = batch.column_at(c)
    var stop = start + count
    if at == ArrowType.INT8:
        _int_cells[DType.int8](batch, c, start, count, cells)
    elif at == ArrowType.INT16:
        _int_cells[DType.int16](batch, c, start, count, cells)
    elif at == ArrowType.INT32:
        _int_cells[DType.int32](batch, c, start, count, cells)
    elif at == ArrowType.INT64:
        _int_cells[DType.int64](batch, c, start, count, cells)
    elif at == ArrowType.UINT8:
        _int_cells[DType.uint8](batch, c, start, count, cells)
    elif at == ArrowType.UINT16:
        _int_cells[DType.uint16](batch, c, start, count, cells)
    elif at == ArrowType.UINT32:
        _int_cells[DType.uint32](batch, c, start, count, cells)
    elif at == ArrowType.FLOAT32:
        _float_cells[DType.float32](batch, c, start, count, cells)
    elif at == ArrowType.FLOAT64:
        _float_cells[DType.float64](batch, c, start, count, cells)
    elif at == ArrowType.BOOL:
        var arr = col.as_boolean()
        for r in range(start, stop):
            if arr.is_null(r):
                cells.null()
            else:
                cells.integer(Int64(1) if arr.get(r) else Int64(0))
    elif at == ArrowType.DATE32:
        var arr = col.as_primitive[DType.int32]()
        for r in range(start, stop):
            if arr.is_null(r):
                cells.null()
            else:
                cells.text(_date_text(Int(arr.get(r))))
    elif at.is_timestamp():
        var arr = col.as_primitive[DType.int64]()
        for r in range(start, stop):
            if arr.is_null(r):
                cells.null()
            else:
                cells.text(_timestamp_text(arr.get(r), at, plan.zoned))
    elif at == ArrowType.TIME64_US:
        var arr = col.as_primitive[DType.int64]()
        for r in range(start, stop):
            if arr.is_null(r):
                cells.null()
            else:
                cells.text(_time_text(arr.get(r), at))
    elif at == ArrowType.TIME32_S or at == ArrowType.TIME32_MS:
        var arr = col.as_primitive[DType.int32]()
        for r in range(start, stop):
            if arr.is_null(r):
                cells.null()
            else:
                cells.text(_time_text(Int64(arr.get(r)), at))
    elif at == ArrowType.DECIMAL128:
        var arr = col.as_decimal128()
        for r in range(start, stop):
            if arr.is_null(r):
                cells.null()
            else:
                cells.text(_decimal_text(arr.get_i128(r), arr.scale))
    elif at == ArrowType.DICTIONARY:
        var arr = batch.column_as_string(c)
        for r in range(start, stop):
            if arr.is_null(r):
                cells.null()
            else:
                cells.text(arr.get(r))
    elif at == ArrowType.STRING or at == ArrowType.LARGE_STRING:
        for r in range(start, stop):
            if col.utf8_is_null_at(r):
                cells.null()
            else:
                cells.text(col.utf8_value_at(r))
    elif at == ArrowType.BINARY:
        var arr = col.as_binary()
        for r in range(start, stop):
            if arr.is_null(r):
                cells.null()
            else:
                cells.bytes(arr.get(r))
    else:
        var arr = col.as_large_binary()
        for r in range(start, stop):
            if arr.is_null(r):
                cells.null()
            else:
                cells.bytes(arr.get(r))
    return cells^
