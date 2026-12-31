# =============================================================================
# mysql_values — the rows of a MySQL text resultset as Arrow batches.
# =============================================================================
#
# `MysqlRowReader` takes the rows of one read, one `MysqlTextRow` at a time
# (each value is the text MySQL sends, or NULL), and gives them back as
# RecordBatches over `mysql_columns_schema` of the columns it was made with.
# The text of each kind:
#
#   integers       an optional `-` and digits, within the column's range
#   BOOLEAN        tinyint(1): `0` or `1`; bit(1): the one byte 0x00 or 0x01
#   float, double  decimal text (`1.5`, `-2e-07`, `1e30`), the nearest value
#   DECIMAL(p,s)   `-`?digits[`.`digits] with s fraction digits and at most p
#                  digits: the unscaled value as an int128
#   DATE           `YYYY-MM-DD`
#   DATETIME,      `YYYY-MM-DD hh:mm:ss[.f]` with one to six fraction digits;
#   TIMESTAMP      microseconds from 1970-01-01 (the session's time zone is
#                  UTC, so a TIMESTAMP's text is UTC)
#   YEAR           digits
#   text, binary   the bytes as sent (an empty string is not NULL)
#
# A date or timestamp with a month or day of 0 (the zero date among them) is
# DATABASE_VALUE_UNREPRESENTABLE, as is a BOOLEAN value that is not 0 or 1; a
# text that is not of its kind's shape or is out of its range is
# STORAGE_MALFORMED. A refusal reads `<CODE>: read <where> column=<c> row=<n>:
# <reason>`, the row counted from 1 over the whole read. No message holds a
# value.
# =============================================================================

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.column_builder import ColumnBuilder
from arrow.decimal_array import Decimal128Array
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.string_builder import ArrowStringBuilder
from byte_buffer.heap_region import HeapRegion
from db_source import DATABASE_VALUE_UNREPRESENTABLE
from mysql_wire import MysqlTextRow, STORAGE_MALFORMED

from db_source_mysql.mysql_types import (
    MY_COL_BINARY,
    MY_COL_BOOLEAN_BIT,
    MY_COL_BOOLEAN_TINYINT,
    MY_COL_DATE,
    MY_COL_DATETIME,
    MY_COL_DECIMAL,
    MY_COL_FLOAT32,
    MY_COL_FLOAT64,
    MY_COL_INT16,
    MY_COL_INT32,
    MY_COL_INT64,
    MY_COL_INT8,
    MY_COL_STRING,
    MY_COL_TIMESTAMP,
    MY_COL_UINT16,
    MY_COL_UINT32,
    MY_COL_UINT64,
    MY_COL_UINT8,
    MY_COL_YEAR,
    MysqlColumnInfo,
    mysql_columns_schema,
)

comptime _I128 = Scalar[DType.int128]

comptime _MICROS_PER_SECOND = 1_000_000
comptime _SECONDS_PER_DAY = 86400

# The reasons of a refusal.
comptime _NOT_INTEGER = "the text is not an integer of its type"
comptime _NOT_FLOAT = "the text is not a float"
comptime _NOT_DATE = "the text is not a date"
comptime _NOT_TIMESTAMP = "the text is not a timestamp"
comptime _NOT_YEAR = "the text is not a year"
comptime _ZERO_DATE = (
    "a zero or incomplete date, which komira has no value for"
)
comptime _NOT_TINYINT_BOOL = (
    "a TINYINT(1) value other than 0 or 1, which a BOOLEAN does not hold"
)
comptime _NOT_BIT_BOOL = (
    "a BIT(1) value other than 0 or 1, which a BOOLEAN does not hold"
)


struct _Refusal(Copyable, Movable):
    """What a value was refused for: the code and the reason. A parse that
    succeeded holds neither."""

    var code: String
    var reason: String

    def __init__(out self, code: StaticString, reason: String):
        self.code = String(code)
        self.reason = reason.copy()


def _digit(b: UInt8) -> Int:
    """The value of the ASCII digit `b`, or -1."""
    if b >= UInt8(ord("0")) and b <= UInt8(ord("9")):
        return Int(b) - ord("0")
    return -1


def _parse_integer(v: Span[UInt8, _]) -> Optional[_I128]:
    """An optional `-` and one to twenty digits, as an int128; None for any
    other text."""
    var n = len(v)
    var at = 0
    var negative = False
    if n > 0 and v[0] == UInt8(ord("-")):
        negative = True
        at = 1
    if n - at < 1 or n - at > 20:
        return None
    var out = _I128(0)
    for i in range(at, n):
        var d = _digit(v[i])
        if d < 0:
            return None
        out = out * _I128(10) + _I128(d)
    if negative:
        out = -out
    return out


def _in_range(kind: Int, v: _I128) -> Bool:
    if kind == MY_COL_INT8:
        return v >= _I128(-128) and v <= _I128(127)
    if kind == MY_COL_INT16:
        return v >= _I128(-32768) and v <= _I128(32767)
    if kind == MY_COL_INT32:
        return v >= _I128(-2147483648) and v <= _I128(2147483647)
    if kind == MY_COL_INT64:
        return v >= _I128(Int64.MIN) and v <= _I128(Int64.MAX)
    if kind == MY_COL_UINT8:
        return v >= _I128(0) and v <= _I128(255)
    if kind == MY_COL_UINT16:
        return v >= _I128(0) and v <= _I128(65535)
    if kind == MY_COL_UINT32:
        return v >= _I128(0) and v <= _I128(4294967295)
    return v >= _I128(0) and v <= _I128(UInt64.MAX)


def _all_digits(v: Span[UInt8, _], lo: Int, hi: Int) -> Bool:
    for i in range(lo, hi):
        if _digit(v[i]) < 0:
            return False
    return True


def _number(v: Span[UInt8, _], lo: Int, hi: Int) -> Int:
    var out = 0
    for i in range(lo, hi):
        out = out * 10 + _digit(v[i])
    return out


def _parse_float(v: Span[UInt8, _]) -> Optional[Float64]:
    """`-`?digits[`.`digits][(`e`|`E`)[`+`|`-`]digits] as the nearest double;
    None for any other text and for a value past the doubles."""
    var n = len(v)
    var at = 0
    if n > 0 and v[0] == UInt8(ord("-")):
        at = 1
    var start = at
    while at < n and _digit(v[at]) >= 0:
        at += 1
    if at == start:
        return None
    if at < n and v[at] == UInt8(ord(".")):
        at += 1
        var frac = at
        while at < n and _digit(v[at]) >= 0:
            at += 1
        if at == frac:
            return None
    if at < n and (v[at] == UInt8(ord("e")) or v[at] == UInt8(ord("E"))):
        at += 1
        if at < n and (v[at] == UInt8(ord("+")) or v[at] == UInt8(ord("-"))):
            at += 1
        var exp = at
        while at < n and _digit(v[at]) >= 0:
            at += 1
        if at == exp:
            return None
    if at != n:
        return None
    var x: Float64
    try:
        x = atof(String(unsafe_from_utf8=v))
    except:
        return None
    if x != x or x > Float64.MAX_FINITE or x < -Float64.MAX_FINITE:
        return None
    return x


def _parse_decimal(
    v: Span[UInt8, _], precision: Int, scale: Int
) -> Optional[_I128]:
    """`-`?digits, then `.` and exactly `scale` digits when `scale` is above
    0, with at most `precision` digits once leading zeros are left out, as the
    unscaled int128."""
    var n = len(v)
    var at = 0
    var negative = False
    if n > 0 and v[0] == UInt8(ord("-")):
        negative = True
        at = 1
    var int_end = at
    while int_end < n and _digit(v[int_end]) >= 0:
        int_end += 1
    if int_end == at:
        return None
    var end = int_end
    if scale > 0:
        if int_end >= n or v[int_end] != UInt8(ord(".")):
            return None
        end = int_end + 1 + scale
        if end != n or not _all_digits(v, int_end + 1, end):
            return None
    elif int_end != n:
        return None
    var first = at
    while first < int_end - 1 and v[first] == UInt8(ord("0")):
        first += 1
    var significant = int_end - first
    if significant == 1 and v[first] == UInt8(ord("0")):
        significant = 0
    if significant + scale > precision:
        return None
    var out = _I128(0)
    for i in range(first, int_end):
        out = out * _I128(10) + _I128(_digit(v[i]))
    if scale > 0:
        for i in range(int_end + 1, end):
            out = out * _I128(10) + _I128(_digit(v[i]))
    if negative:
        out = -out
    return out


def _days_in_month(year: Int, month: Int) -> Int:
    if month == 2:
        if (year % 4 == 0 and year % 100 != 0) or year % 400 == 0:
            return 29
        return 28
    if month == 4 or month == 6 or month == 9 or month == 11:
        return 30
    return 31


def _days_from_civil(year: Int, month: Int, day: Int) -> Int:
    """Days from 1970-01-01 to the proleptic Gregorian date."""
    var y = year
    if month <= 2:
        y -= 1
    var era = y // 400
    var yoe = y - era * 400
    var m = month - 3
    if month <= 2:
        m = month + 9
    var doy = (153 * m + 2) // 5 + day - 1
    var doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
    return era * 146097 + doe - 719468


def _parse_date(
    v: Span[UInt8, _], lo: Int
) -> Optional[Tuple[Int, Bool]]:
    """The `YYYY-MM-DD` at `v[lo:lo + 10]` as (days from 1970-01-01, whether
    its month and day are both above 0); None for any other text."""
    if len(v) < lo + 10:
        return None
    if (
        not _all_digits(v, lo, lo + 4)
        or v[lo + 4] != UInt8(ord("-"))
        or not _all_digits(v, lo + 5, lo + 7)
        or v[lo + 7] != UInt8(ord("-"))
        or not _all_digits(v, lo + 8, lo + 10)
    ):
        return None
    var year = _number(v, lo, lo + 4)
    var month = _number(v, lo + 5, lo + 7)
    var day = _number(v, lo + 8, lo + 10)
    if month == 0 or day == 0:
        return Optional((0, False))
    if month > 12 or day > _days_in_month(year, month):
        return None
    return Optional((_days_from_civil(year, month, day), True))


def _parse_timestamp(
    v: Span[UInt8, _]
) -> Optional[Tuple[Int64, Bool]]:
    """`YYYY-MM-DD hh:mm:ss[.f{1,6}]` as (microseconds from 1970-01-01,
    whether its date is complete); None for any other text."""
    var n = len(v)
    if n < 19 or v[10] != UInt8(ord(" ")):
        return None
    var date = _parse_date(v, 0)
    if not date:
        return None
    if (
        not _all_digits(v, 11, 13)
        or v[13] != UInt8(ord(":"))
        or not _all_digits(v, 14, 16)
        or v[16] != UInt8(ord(":"))
        or not _all_digits(v, 17, 19)
    ):
        return None
    var hour = _number(v, 11, 13)
    var minute = _number(v, 14, 16)
    var second = _number(v, 17, 19)
    if hour > 23 or minute > 59 or second > 59:
        return None
    var micros = 0
    if n > 19:
        if v[19] != UInt8(ord(".")) or n < 21 or n > 26:
            return None
        if not _all_digits(v, 20, n):
            return None
        micros = _number(v, 20, n)
        for _ in range(26 - n):
            micros *= 10
    var days = date.value()[0]
    var whole = (
        days * _SECONDS_PER_DAY + hour * 3600 + minute * 60 + second
    )
    return Optional(
        (Int64(whole) * Int64(_MICROS_PER_SECOND) + Int64(micros), date.value()[1])
    )


struct _Cells(Copyable, Movable):
    """The parsed values of one column of the batch being read: `ints` holds
    integers, booleans, dates, timestamps and years (an unsigned 64-bit value
    as its bit pattern), `floats` floats, `decimals` DECIMALs, and `bytes`
    with `ends` the text and binary values; `valid` is false for a NULL."""

    var ints: List[Int64]
    var floats: List[Float64]
    var decimals: List[_I128]
    var bytes: List[UInt8]
    var ends: List[Int]
    var valid: List[Bool]

    def __init__(out self):
        self.ints = List[Int64]()
        self.floats = List[Float64]()
        self.decimals = List[_I128]()
        self.bytes = List[UInt8]()
        self.ends = List[Int]()
        self.valid = List[Bool]()


def _int_column[dtype: DType](cells: _Cells) raises -> Column[HeapRegion]:
    var b = ColumnBuilder[dtype].with_capacity(len(cells.valid))
    for r in range(len(cells.valid)):
        if cells.valid[r]:
            b.append(cells.ints[r].cast[dtype]())
        else:
            b.append_null()
    return b^.materialize()


def _float_column[dtype: DType](cells: _Cells) raises -> Column[HeapRegion]:
    var b = ColumnBuilder[dtype].with_capacity(len(cells.valid))
    for r in range(len(cells.valid)):
        if cells.valid[r]:
            b.append(cells.floats[r].cast[dtype]())
        else:
            b.append_null()
    return b^.materialize()


def _bool_column(cells: _Cells) raises -> Column[HeapRegion]:
    var b = ColumnBuilder[DType.bool].with_capacity(len(cells.valid))
    for r in range(len(cells.valid)):
        if cells.valid[r]:
            b.append(cells.ints[r] != 0)
        else:
            b.append_null()
    return b^.materialize()


def _decimal_column(
    cells: _Cells, precision: Int, scale: Int
) raises -> Column[HeapRegion]:
    var arr = Decimal128Array[HeapRegion].allocate_nullable(
        len(cells.valid), precision, scale
    )
    for r in range(len(cells.valid)):
        if cells.valid[r]:
            arr.set_i128(r, cells.decimals[r])
        else:
            arr.set_null(r)
    return Column.from_decimal128(arr)


def _bytes_column(cells: _Cells, text: Bool) raises -> Column[HeapRegion]:
    var b = ArrowStringBuilder()
    var start = 0
    for r in range(len(cells.valid)):
        if cells.valid[r]:
            b.push_bytes(Span(cells.bytes)[start : cells.ends[r]])
        else:
            b.push_null()
        start = cells.ends[r]
    if text:
        return b^.build()
    return b^.build_binary()


def _typed(var col: Column[HeapRegion], at: ArrowType) -> Column[HeapRegion]:
    col.arrow_type = at
    return col^


def _column(
    cells: _Cells, info: MysqlColumnInfo
) raises -> Column[HeapRegion]:
    var k = info.kind
    if k == MY_COL_BOOLEAN_TINYINT or k == MY_COL_BOOLEAN_BIT:
        return _bool_column(cells)
    if k == MY_COL_INT8:
        return _int_column[DType.int8](cells)
    if k == MY_COL_INT16:
        return _int_column[DType.int16](cells)
    if k == MY_COL_INT32 or k == MY_COL_YEAR:
        return _int_column[DType.int32](cells)
    if k == MY_COL_INT64:
        return _int_column[DType.int64](cells)
    if k == MY_COL_UINT8:
        return _int_column[DType.uint8](cells)
    if k == MY_COL_UINT16:
        return _int_column[DType.uint16](cells)
    if k == MY_COL_UINT32:
        return _int_column[DType.uint32](cells)
    if k == MY_COL_UINT64:
        return _int_column[DType.uint64](cells)
    if k == MY_COL_FLOAT32:
        return _float_column[DType.float32](cells)
    if k == MY_COL_FLOAT64:
        return _float_column[DType.float64](cells)
    if k == MY_COL_DECIMAL:
        return _decimal_column(cells, info.precision, info.scale)
    if k == MY_COL_BINARY:
        return _bytes_column(cells, False)
    if k == MY_COL_DATE:
        return _typed(_int_column[DType.int32](cells), ArrowType.DATE32)
    if k == MY_COL_DATETIME or k == MY_COL_TIMESTAMP:
        return _typed(_int_column[DType.int64](cells), ArrowType.TIMESTAMP_US)
    return _bytes_column(cells, True)


def _is_float(kind: Int) -> Bool:
    return kind == MY_COL_FLOAT32 or kind == MY_COL_FLOAT64


def _is_bytes(kind: Int) -> Bool:
    return kind == MY_COL_STRING or kind == MY_COL_BINARY


def _refusal(code: StaticString, reason: String) -> Optional[_Refusal]:
    return Optional(_Refusal(code, reason))


def _store_integer(
    mut cells: _Cells, kind: Int, v: Span[UInt8, _]
) -> Optional[_Refusal]:
    var n = _parse_integer(v)
    if not n or not _in_range(kind, n.value()):
        return _refusal(STORAGE_MALFORMED, String(_NOT_INTEGER))
    cells.ints.append(n.value().cast[DType.int64]())
    return None


def _store_year(mut cells: _Cells, v: Span[UInt8, _]) -> Optional[_Refusal]:
    var n = _parse_integer(v)
    if not n or n.value() < _I128(0) or n.value() > _I128(9999):
        return _refusal(STORAGE_MALFORMED, String(_NOT_YEAR))
    cells.ints.append(n.value().cast[DType.int64]())
    return None


def _store_tinyint_boolean(
    mut cells: _Cells, v: Span[UInt8, _]
) -> Optional[_Refusal]:
    var n = _parse_integer(v)
    if not n:
        return _refusal(STORAGE_MALFORMED, String(_NOT_INTEGER))
    if n.value() != _I128(0) and n.value() != _I128(1):
        return _refusal(DATABASE_VALUE_UNREPRESENTABLE, String(_NOT_TINYINT_BOOL))
    cells.ints.append(n.value().cast[DType.int64]())
    return None


def _store_bit_boolean(
    mut cells: _Cells, v: Span[UInt8, _]
) -> Optional[_Refusal]:
    if len(v) != 1 or v[0] > UInt8(1):
        return _refusal(DATABASE_VALUE_UNREPRESENTABLE, String(_NOT_BIT_BOOL))
    cells.ints.append(Int64(v[0]))
    return None


def _store_date(mut cells: _Cells, v: Span[UInt8, _]) -> Optional[_Refusal]:
    var d: Optional[Tuple[Int, Bool]] = None
    if len(v) == 10:
        d = _parse_date(v, 0)
    if not d:
        return _refusal(STORAGE_MALFORMED, String(_NOT_DATE))
    if not d.value()[1]:
        return _refusal(DATABASE_VALUE_UNREPRESENTABLE, String(_ZERO_DATE))
    cells.ints.append(Int64(d.value()[0]))
    return None


def _store_timestamp(
    mut cells: _Cells, v: Span[UInt8, _]
) -> Optional[_Refusal]:
    var t = _parse_timestamp(v)
    if not t:
        return _refusal(STORAGE_MALFORMED, String(_NOT_TIMESTAMP))
    if not t.value()[1]:
        return _refusal(DATABASE_VALUE_UNREPRESENTABLE, String(_ZERO_DATE))
    cells.ints.append(t.value()[0])
    return None


def _store_null(mut cells: _Cells, kind: Int):
    if _is_float(kind):
        cells.floats.append(0.0)
    elif kind == MY_COL_DECIMAL:
        cells.decimals.append(_I128(0))
    elif _is_bytes(kind):
        cells.ends.append(len(cells.bytes))
    else:
        cells.ints.append(0)
    cells.valid.append(False)


def _store(
    mut cells: _Cells, info: MysqlColumnInfo, v: Span[UInt8, _]
) -> Optional[_Refusal]:
    """Parse the text `v` of a value of `info`'s kind into `cells`, or say why
    not (and leave `cells` as it was)."""
    var k = info.kind
    var refusal: Optional[_Refusal] = None
    if k == MY_COL_BOOLEAN_TINYINT:
        refusal = _store_tinyint_boolean(cells, v)
    elif k == MY_COL_BOOLEAN_BIT:
        refusal = _store_bit_boolean(cells, v)
    elif k == MY_COL_YEAR:
        refusal = _store_year(cells, v)
    elif k == MY_COL_DATE:
        refusal = _store_date(cells, v)
    elif k == MY_COL_DATETIME or k == MY_COL_TIMESTAMP:
        refusal = _store_timestamp(cells, v)
    elif _is_float(k):
        var x = _parse_float(v)
        if x:
            cells.floats.append(x.value())
        else:
            refusal = _refusal(STORAGE_MALFORMED, String(_NOT_FLOAT))
    elif k == MY_COL_DECIMAL:
        var d = _parse_decimal(v, info.precision, info.scale)
        if d:
            cells.decimals.append(d.value())
        else:
            refusal = _refusal(
                STORAGE_MALFORMED,
                String("the text is not a DECIMAL(")
                + String(info.precision)
                + String(",")
                + String(info.scale)
                + String(")"),
            )
    elif _is_bytes(k):
        for i in range(len(v)):
            cells.bytes.append(v[i])
        cells.ends.append(len(cells.bytes))
    else:
        refusal = _store_integer(cells, k, v)
    if not refusal:
        cells.valid.append(True)
    return refusal^


struct MysqlRowReader(Movable):
    """Collects the rows of one read into batches over `columns`. `where` is
    the location (and ` table=<t>` for a table) a refusal names."""

    var _where: String
    var _columns: List[MysqlColumnInfo]
    var _cells: List[_Cells]
    var _rows: Int
    var _row_number: Int

    def __init__(
        out self, var where: String, var columns: List[MysqlColumnInfo]
    ):
        self._where = where^
        self._cells = List[_Cells]()
        for _ in range(len(columns)):
            self._cells.append(_Cells())
        self._columns = columns^
        self._rows = 0
        self._row_number = 0

    def rows(self) -> Int:
        """The rows held, not yet taken as a batch."""
        return self._rows

    def append(mut self, row: MysqlTextRow) raises:
        """Add `row`, one value per column of the reader, to the batch.

        Raises:
            DATABASE_VALUE_UNREPRESENTABLE, STORAGE_MALFORMED: a value is not
                of its column's kind (the file header lists each).
        """
        self._row_number += 1
        for c in range(len(self._columns)):
            if row.is_null(c):
                _store_null(self._cells[c], self._columns[c].kind)
                continue
            var refusal = _store(self._cells[c], self._columns[c], row.value(c))
            if refusal:
                raise Error(
                    refusal.value().code
                    + String(": read ")
                    + self._where
                    + String(" column=")
                    + self._columns[c].name
                    + String(" row=")
                    + String(self._row_number)
                    + String(": ")
                    + refusal.value().reason
                )
        self._rows += 1

    def take(mut self) raises -> RecordBatch:
        """The rows held as a RecordBatch, and an empty reader after."""
        var rbb = RecordBatchBuilder()
        for c in range(len(self._columns)):
            rbb.add_column(_column(self._cells[c], self._columns[c]))
            self._cells[c] = _Cells()
        self._rows = 0
        return rbb.build(mysql_columns_schema(self._columns))
