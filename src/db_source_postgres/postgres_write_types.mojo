# =============================================================================
# postgres_write_types — the type plan of a Postgres table write: which
# Postgres type each Arrow column becomes, and the column's values as the
# tuples of a binary COPY.
# =============================================================================
#
# The mapping is docs/design/database_table_write.md ("Types", Postgres):
#
#   BOOL                         boolean
#   INT8, INT16, UINT8           smallint
#   INT32, UINT16                integer
#   INT64, UINT32                bigint
#   UINT64                       numeric(20,0)
#   FLOAT32, FLOAT64             real, double precision
#   DECIMAL128(p, s)             numeric(p,s)
#   STRING, LARGE_STRING, a
#     string DICTIONARY          text
#   BINARY, LARGE_BINARY         bytea
#   DATE32                       date
#   TIME32_S, TIME32_MS,
#     TIME64_US                  time
#   TIMESTAMP_S, _MS, _US        timestamp, or timestamptz with a time zone
#   INTERVAL_MONTH_DAY_NANO      interval (nanoseconds cut to microseconds)
#
# `pg_write_column` is that table; it answers None for every other type (a
# 128-bit or wider integer, DECIMAL256, FLOAT16, DATE64, TIME64_NS,
# TIMESTAMP_NS, a duration, any other interval, a nested type, a union, a
# fixed-size binary, a view, NULL). `pg_cast_column` is the table of an append
# to a column that exists: the types the frame's column may be sent as when
# the table's column has the Postgres type `oid`; anything else is None.
#
# `pg_encode_rows` writes every row of a batch into a `PgCopyRows`. A value
# the target type cannot hold (an integer outside smallint, integer or
# bigint, a text that is not a UUID, a time outside the 64-bit microsecond
# range) is a `PgEncodeRefusal` naming the column, the row of the write and
# the types, never the value.
# =============================================================================

from arrow.arrow_types import ArrowType
from arrow.record_batch import RecordBatch
from db_postgres.wire.pg_copy_in import PgCopyRows
from db_postgres.wire.pg_copy_types import I128, pg_type_name

# Postgres type OIDs a write sends.
comptime _OID_BOOL: UInt32 = 16
comptime _OID_BYTEA: UInt32 = 17
comptime _OID_INT8: UInt32 = 20
comptime _OID_INT2: UInt32 = 21
comptime _OID_INT4: UInt32 = 23
comptime _OID_TEXT: UInt32 = 25
comptime _OID_JSON: UInt32 = 114
comptime _OID_FLOAT4: UInt32 = 700
comptime _OID_FLOAT8: UInt32 = 701
comptime _OID_BPCHAR: UInt32 = 1042
comptime _OID_VARCHAR: UInt32 = 1043
comptime _OID_DATE: UInt32 = 1082
comptime _OID_TIME: UInt32 = 1083
comptime _OID_TIMESTAMP: UInt32 = 1114
comptime _OID_TIMESTAMPTZ: UInt32 = 1184
comptime _OID_INTERVAL: UInt32 = 1186
comptime _OID_NUMERIC: UInt32 = 1700
comptime _OID_UUID: UInt32 = 2950
comptime _OID_JSONB: UInt32 = 3802

# How a column's values are sent: the encoder of `PgCopyRows` each one uses.
comptime _ENC_BOOL: UInt8 = 1
comptime _ENC_INT2: UInt8 = 2
comptime _ENC_INT4: UInt8 = 3
comptime _ENC_INT8: UInt8 = 4
comptime _ENC_NUMERIC: UInt8 = 5
comptime _ENC_FLOAT4: UInt8 = 6
comptime _ENC_FLOAT8: UInt8 = 7
comptime _ENC_TEXT: UInt8 = 8
comptime _ENC_JSONB: UInt8 = 9
comptime _ENC_UUID: UInt8 = 10
comptime _ENC_BYTEA: UInt8 = 11
comptime _ENC_DATE: UInt8 = 12
comptime _ENC_TIME: UInt8 = 13
comptime _ENC_TIMESTAMP: UInt8 = 14
comptime _ENC_TIMESTAMPTZ: UInt8 = 15
comptime _ENC_INTERVAL: UInt8 = 16

# How a column's values are held between the batch and the tuples.
comptime _K_INT = 0
comptime _K_REAL = 1
comptime _K_TEXT = 2
comptime _K_BLOB = 3
comptime _K_INTERVAL = 4


struct PgWriteColumn(Copyable, Movable):
    """One column of a write: its name, its Arrow type and what the Postgres
    side of it is. `declared` is the type a CREATE TABLE gives it, `oid` the
    Postgres type its values are sent as and `encoding` one of the `_ENC_*`
    constants of this file."""

    var name: String
    var arrow_type: ArrowType
    var zoned: Bool
    var scale: Int
    var declared: String
    var oid: UInt32
    var encoding: UInt8

    def __init__(
        out self,
        name: String,
        arrow_type: ArrowType,
        zoned: Bool,
        scale: Int,
        declared: String,
        oid: UInt32,
        encoding: UInt8,
    ):
        self.name = name
        self.arrow_type = arrow_type
        self.zoned = zoned
        self.scale = scale
        self.declared = declared
        self.oid = oid
        self.encoding = encoding


struct PgEncodeRefusal(Copyable, Movable):
    """A value that cannot be sent: the column, the 1-based row of the write
    and why. The reason names the types and never the value."""

    var column: String
    var row: Int
    var reason: String

    def __init__(out self, column: String, row: Int, var reason: String):
        self.column = column
        self.row = row
        self.reason = reason^


def pg_arrow_type_text(at: ArrowType, zoned: Bool) -> String:
    """A type as a refusal names it."""
    if zoned:
        return String(at) + " with a time zone"
    return String(at)


def pg_oid_text(oid: UInt32) -> String:
    """A Postgres type as a refusal names it: its SQL name for a type this
    file sends, `pg_type_name`'s spelling for any other."""
    if oid == _OID_BOOL:
        return "boolean"
    if oid == _OID_BYTEA:
        return "bytea"
    if oid == _OID_INT8:
        return "bigint"
    if oid == _OID_INT2:
        return "smallint"
    if oid == _OID_INT4:
        return "integer"
    if oid == _OID_TEXT:
        return "text"
    if oid == _OID_JSON:
        return "json"
    if oid == _OID_FLOAT4:
        return "real"
    if oid == _OID_FLOAT8:
        return "double precision"
    if oid == _OID_BPCHAR:
        return "character"
    if oid == _OID_VARCHAR:
        return "character varying"
    if oid == _OID_DATE:
        return "date"
    if oid == _OID_TIME:
        return "time"
    if oid == _OID_TIMESTAMP:
        return "timestamp"
    if oid == _OID_TIMESTAMPTZ:
        return "timestamp with time zone"
    if oid == _OID_INTERVAL:
        return "interval"
    if oid == _OID_NUMERIC:
        return "numeric"
    if oid == _OID_UUID:
        return "uuid"
    if oid == _OID_JSONB:
        return "jsonb"
    return pg_type_name(oid)


def _encoding_of(oid: UInt32) -> UInt8:
    """The encoder of values sent as the Postgres type `oid`; 0 for a type a
    write never sends."""
    if oid == _OID_BOOL:
        return _ENC_BOOL
    if oid == _OID_INT2:
        return _ENC_INT2
    if oid == _OID_INT4:
        return _ENC_INT4
    if oid == _OID_INT8:
        return _ENC_INT8
    if oid == _OID_NUMERIC:
        return _ENC_NUMERIC
    if oid == _OID_FLOAT4:
        return _ENC_FLOAT4
    if oid == _OID_FLOAT8:
        return _ENC_FLOAT8
    if (
        oid == _OID_TEXT
        or oid == _OID_VARCHAR
        or oid == _OID_BPCHAR
        or oid == _OID_JSON
    ):
        return _ENC_TEXT
    if oid == _OID_JSONB:
        return _ENC_JSONB
    if oid == _OID_UUID:
        return _ENC_UUID
    if oid == _OID_BYTEA:
        return _ENC_BYTEA
    if oid == _OID_DATE:
        return _ENC_DATE
    if oid == _OID_TIME:
        return _ENC_TIME
    if oid == _OID_TIMESTAMP:
        return _ENC_TIMESTAMP
    if oid == _OID_TIMESTAMPTZ:
        return _ENC_TIMESTAMPTZ
    if oid == _OID_INTERVAL:
        return _ENC_INTERVAL
    return 0


def _is_integer(at: ArrowType) -> Bool:
    return (
        at == ArrowType.INT8
        or at == ArrowType.INT16
        or at == ArrowType.INT32
        or at == ArrowType.INT64
        or at == ArrowType.UINT8
        or at == ArrowType.UINT16
        or at == ArrowType.UINT32
        or at == ArrowType.UINT64
    )


def _is_string(at: ArrowType) -> Bool:
    return (
        at == ArrowType.STRING
        or at == ArrowType.LARGE_STRING
        or at == ArrowType.DICTIONARY
    )


def _is_time(at: ArrowType) -> Bool:
    return (
        at == ArrowType.TIME32_S
        or at == ArrowType.TIME32_MS
        or at == ArrowType.TIME64_US
    )


def _is_written_timestamp(at: ArrowType) -> Bool:
    """A timestamp of a unit Postgres holds: not nanoseconds."""
    return at.is_timestamp() and at != ArrowType.TIMESTAMP_NS


def _make(
    name: String,
    at: ArrowType,
    zoned: Bool,
    scale: Int,
    declared: String,
    oid: UInt32,
) -> PgWriteColumn:
    return PgWriteColumn(
        name, at, zoned, scale, declared, oid, _encoding_of(oid)
    )


def pg_write_column(
    name: String, at: ArrowType, zoned: Bool, precision: Int, scale: Int
) -> Optional[PgWriteColumn]:
    """The column a CREATE TABLE gives a frame column of Arrow type `at`
    (`zoned`: a timestamp that carries a time zone; `precision` and `scale`:
    a DECIMAL128's), or None for a type Postgres is not given. See the file
    header for the table."""
    if at == ArrowType.BOOL:
        return _make(name, at, zoned, 0, "boolean", _OID_BOOL)
    if (
        at == ArrowType.INT8
        or at == ArrowType.INT16
        or at == ArrowType.UINT8
    ):
        return _make(name, at, zoned, 0, "smallint", _OID_INT2)
    if at == ArrowType.INT32 or at == ArrowType.UINT16:
        return _make(name, at, zoned, 0, "integer", _OID_INT4)
    if at == ArrowType.INT64 or at == ArrowType.UINT32:
        return _make(name, at, zoned, 0, "bigint", _OID_INT8)
    if at == ArrowType.UINT64:
        return _make(name, at, zoned, 0, "numeric(20,0)", _OID_NUMERIC)
    if at == ArrowType.FLOAT32:
        return _make(name, at, zoned, 0, "real", _OID_FLOAT4)
    if at == ArrowType.FLOAT64:
        return _make(name, at, zoned, 0, "double precision", _OID_FLOAT8)
    if at == ArrowType.DECIMAL128:
        if precision < 1 or precision > 38 or scale < 0 or scale > precision:
            return None
        return _make(
            name,
            at,
            zoned,
            scale,
            "numeric(" + String(precision) + "," + String(scale) + ")",
            _OID_NUMERIC,
        )
    if _is_string(at):
        return _make(name, at, zoned, 0, "text", _OID_TEXT)
    if at == ArrowType.BINARY or at == ArrowType.LARGE_BINARY:
        return _make(name, at, zoned, 0, "bytea", _OID_BYTEA)
    if at == ArrowType.DATE32:
        return _make(name, at, zoned, 0, "date", _OID_DATE)
    if _is_time(at):
        return _make(name, at, zoned, 0, "time", _OID_TIME)
    if _is_written_timestamp(at):
        if zoned:
            return _make(
                name, at, zoned, 0, "timestamptz", _OID_TIMESTAMPTZ
            )
        return _make(name, at, zoned, 0, "timestamp", _OID_TIMESTAMP)
    if at == ArrowType.INTERVAL_MONTH_DAY_NANO:
        return _make(name, at, zoned, 0, "interval", _OID_INTERVAL)
    return None


def _casts_to(column: PgWriteColumn, oid: UInt32) -> Bool:
    """Whether the frame column's values may be sent as the type `oid`."""
    var at = column.arrow_type
    if _is_integer(at):
        return (
            oid == _OID_INT2
            or oid == _OID_INT4
            or oid == _OID_INT8
            or oid == _OID_NUMERIC
        )
    if at == ArrowType.BOOL:
        return oid == _OID_BOOL
    if at == ArrowType.FLOAT32:
        return oid == _OID_FLOAT4 or oid == _OID_FLOAT8
    if at == ArrowType.FLOAT64:
        return oid == _OID_FLOAT8
    if at == ArrowType.DECIMAL128:
        return oid == _OID_NUMERIC
    if _is_string(at):
        return (
            oid == _OID_TEXT
            or oid == _OID_VARCHAR
            or oid == _OID_BPCHAR
            or oid == _OID_JSON
            or oid == _OID_JSONB
            or oid == _OID_UUID
        )
    if at == ArrowType.BINARY or at == ArrowType.LARGE_BINARY:
        return oid == _OID_BYTEA
    if at == ArrowType.DATE32:
        return oid == _OID_DATE
    if _is_time(at):
        return oid == _OID_TIME
    if _is_written_timestamp(at):
        if column.zoned:
            return oid == _OID_TIMESTAMPTZ
        return oid == _OID_TIMESTAMP
    if at == ArrowType.INTERVAL_MONTH_DAY_NANO:
        return oid == _OID_INTERVAL
    return False


def pg_cast_column(
    column: PgWriteColumn, oid: UInt32
) -> Optional[PgWriteColumn]:
    """The column of an append to an existing table column of Postgres type
    `oid`: `column` sent as that type, or None when komira does not cast the
    frame column's type to it."""
    if not _casts_to(column, oid):
        return None
    return PgWriteColumn(
        column.name,
        column.arrow_type,
        column.zoned,
        column.scale,
        pg_oid_text(oid),
        oid,
        _encoding_of(oid),
    )


# =============================================================================
# The values of one batch.
# =============================================================================
struct _Cells(Movable):
    """One column of a batch, held by the kind of value it has: row `r` is NULL
    unless `valid[r]`; an integer-like value (an integer, a boolean, a date, a
    time, a timestamp, a decimal's unscaled value, an interval's microseconds)
    is `ints[r]`, a float `reals[r]`, a text `texts[r]`, bytes are
    `data[starts[r] : starts[r + 1]]` and an interval's days and months are
    `days[r]` and `months[r]`."""

    var kind: Int
    var valid: List[Bool]
    var ints: List[I128]
    var reals: List[Float64]
    var texts: List[String]
    var data: List[UInt8]
    var starts: List[Int]
    var days: List[Int32]
    var months: List[Int32]

    def __init__(out self, kind: Int):
        self.kind = kind
        self.valid = List[Bool]()
        self.ints = List[I128]()
        self.reals = List[Float64]()
        self.texts = List[String]()
        self.data = List[UInt8]()
        self.starts = List[Int]()
        self.starts.append(0)
        self.days = List[Int32]()
        self.months = List[Int32]()

    def null(mut self):
        self.valid.append(False)
        if self.kind == _K_INT:
            self.ints.append(I128(0))
        elif self.kind == _K_REAL:
            self.reals.append(0.0)
        elif self.kind == _K_TEXT:
            self.texts.append(String(""))
        elif self.kind == _K_BLOB:
            self.starts.append(len(self.data))
        else:
            self.ints.append(I128(0))
            self.days.append(Int32(0))
            self.months.append(Int32(0))

    def integer(mut self, v: I128):
        self.valid.append(True)
        self.ints.append(v)

    def real(mut self, v: Float64):
        self.valid.append(True)
        self.reals.append(v)

    def text(mut self, var s: String):
        self.valid.append(True)
        self.texts.append(s^)

    def blob(mut self, b: List[UInt8]):
        self.valid.append(True)
        self.data.extend(Span(b))
        self.starts.append(len(self.data))

    def interval(mut self, months: Int32, days: Int32, micros: Int64):
        self.valid.append(True)
        self.ints.append(micros.cast[DType.int128]())
        self.days.append(days)
        self.months.append(months)


def _int_cells[
    dtype: DType
](batch: RecordBatch, c: Int, mut cells: _Cells) raises:
    var arr = batch.column_at(c).as_primitive[dtype]()
    for r in range(batch.num_rows()):
        if arr.is_null(r):
            cells.null()
        else:
            cells.integer(arr.get(r).cast[DType.int128]())


def _float_cells[
    dtype: DType
](batch: RecordBatch, c: Int, mut cells: _Cells) raises:
    var arr = batch.column_at(c).as_primitive[dtype]()
    for r in range(batch.num_rows()):
        if arr.is_null(r):
            cells.null()
        else:
            cells.real(arr.get(r).cast[DType.float64]())


def _kind_of(at: ArrowType) -> Int:
    if at == ArrowType.FLOAT32 or at == ArrowType.FLOAT64:
        return _K_REAL
    if _is_string(at):
        return _K_TEXT
    if at == ArrowType.BINARY or at == ArrowType.LARGE_BINARY:
        return _K_BLOB
    if at == ArrowType.INTERVAL_MONTH_DAY_NANO:
        return _K_INTERVAL
    return _K_INT


def _extract(batch: RecordBatch, c: Int, at: ArrowType) raises -> _Cells:
    """Column `c` of `batch`, whose Arrow type is `at`, held as `_Cells`."""
    var cells = _Cells(_kind_of(at))
    ref col = batch.column_at(c)
    var rows = batch.num_rows()
    if at == ArrowType.INT8:
        _int_cells[DType.int8](batch, c, cells)
    elif at == ArrowType.INT16:
        _int_cells[DType.int16](batch, c, cells)
    elif at == ArrowType.INT32:
        _int_cells[DType.int32](batch, c, cells)
    elif at == ArrowType.INT64:
        _int_cells[DType.int64](batch, c, cells)
    elif at == ArrowType.UINT8:
        _int_cells[DType.uint8](batch, c, cells)
    elif at == ArrowType.UINT16:
        _int_cells[DType.uint16](batch, c, cells)
    elif at == ArrowType.UINT32:
        _int_cells[DType.uint32](batch, c, cells)
    elif at == ArrowType.UINT64:
        _int_cells[DType.uint64](batch, c, cells)
    elif at == ArrowType.FLOAT32:
        _float_cells[DType.float32](batch, c, cells)
    elif at == ArrowType.FLOAT64:
        _float_cells[DType.float64](batch, c, cells)
    elif at == ArrowType.BOOL:
        var arr = col.as_boolean()
        for r in range(rows):
            if arr.is_null(r):
                cells.null()
            else:
                cells.integer(I128(1) if arr.get(r) else I128(0))
    elif at == ArrowType.DATE32 or at == ArrowType.TIME32_S or at == ArrowType.TIME32_MS:
        _int_cells[DType.int32](batch, c, cells)
    elif at == ArrowType.TIME64_US or at.is_timestamp():
        _int_cells[DType.int64](batch, c, cells)
    elif at == ArrowType.DECIMAL128:
        var arr = col.as_decimal128()
        for r in range(rows):
            if arr.is_null(r):
                cells.null()
            else:
                cells.integer(arr.get_i128(r))
    elif at == ArrowType.DICTIONARY:
        var arr = batch.column_as_string(c)
        for r in range(rows):
            if arr.is_null(r):
                cells.null()
            else:
                cells.text(arr.get(r))
    elif at == ArrowType.STRING or at == ArrowType.LARGE_STRING:
        for r in range(rows):
            if col.utf8_is_null_at(r):
                cells.null()
            else:
                cells.text(col.utf8_value_at(r))
    elif at == ArrowType.BINARY:
        var arr = col.as_binary()
        for r in range(rows):
            if arr.is_null(r):
                cells.null()
            else:
                cells.blob(arr.get(r))
    elif at == ArrowType.LARGE_BINARY:
        var arr = col.as_large_binary()
        for r in range(rows):
            if arr.is_null(r):
                cells.null()
            else:
                cells.blob(arr.get(r))
    elif at == ArrowType.INTERVAL_MONTH_DAY_NANO:
        var arr = col.as_interval_mdn()
        for r in range(rows):
            if arr.is_null(r):
                cells.null()
            else:
                var t = arr.get_triple(r)
                var nanos = t[2]
                var micros = nanos // 1000
                if nanos < 0 and nanos % 1000 != 0:
                    micros += 1
                cells.interval(t[0], t[1], micros)
    else:
        raise Error(
            "pg_encode_rows: the type "
            + String(at)
            + " is not one a write sends"
        )
    return cells^


def _micros_per_unit(at: ArrowType) -> Int64:
    """How many microseconds one unit of a time or timestamp of type `at`
    is."""
    if at == ArrowType.TIMESTAMP_S or at == ArrowType.TIME32_S:
        return Int64(1_000_000)
    if at == ArrowType.TIMESTAMP_MS or at == ArrowType.TIME32_MS:
        return Int64(1_000)
    return Int64(1)


def _micros(v: I128, factor: Int64) -> Optional[Int64]:
    """`v` units as microseconds, or None when they do not fit 64 bits. The
    largest INT64 and its negation (DuckDB's infinite timestamps) are kept."""
    var top = Int64.MAX.cast[DType.int128]()
    if v == top or v == -top:
        return Optional[Int64](v.cast[DType.int64]())
    var scaled = v * factor.cast[DType.int128]()
    if scaled > top or scaled < -top:
        return None
    return Optional[Int64](scaled.cast[DType.int64]())


def _does_not_fit(column: PgWriteColumn) -> String:
    return (
        "the "
        + pg_arrow_type_text(column.arrow_type, column.zoned)
        + " value does not fit "
        + pg_oid_text(column.oid)
    )


def _emit(
    mut rows: PgCopyRows, column: PgWriteColumn, cells: _Cells, r: Int
) raises -> String:
    """Row `r` of one column as a field of the tuple being built: "" when it
    was written, else the reason it cannot be."""
    if not cells.valid[r]:
        rows.null()
        return String("")
    var enc = column.encoding
    if enc == _ENC_BOOL:
        rows.boolean(cells.ints[r] != I128(0))
    elif enc == _ENC_INT2:
        var v = cells.ints[r]
        if v < Int16.MIN.cast[DType.int128]() or v > Int16.MAX.cast[DType.int128]():
            return _does_not_fit(column)
        rows.int2(v.cast[DType.int16]())
    elif enc == _ENC_INT4:
        var v = cells.ints[r]
        if v < Int32.MIN.cast[DType.int128]() or v > Int32.MAX.cast[DType.int128]():
            return _does_not_fit(column)
        rows.int4(v.cast[DType.int32]())
    elif enc == _ENC_INT8:
        var v = cells.ints[r]
        if v < Int64.MIN.cast[DType.int128]() or v > Int64.MAX.cast[DType.int128]():
            return _does_not_fit(column)
        rows.int8(v.cast[DType.int64]())
    elif enc == _ENC_NUMERIC:
        try:
            rows.numeric(cells.ints[r], column.scale)
        except:
            return "the decimal scale " + String(column.scale) + " is not one Postgres holds"
    elif enc == _ENC_FLOAT4:
        rows.float4(cells.reals[r].cast[DType.float32]())
    elif enc == _ENC_FLOAT8:
        rows.float8(cells.reals[r])
    elif enc == _ENC_TEXT:
        rows.text(cells.texts[r])
    elif enc == _ENC_JSONB:
        rows.jsonb(cells.texts[r])
    elif enc == _ENC_UUID:
        try:
            rows.uuid(cells.texts[r])
        except:
            return "the text is not a UUID"
    elif enc == _ENC_BYTEA:
        rows.bytea(Span(cells.data)[cells.starts[r] : cells.starts[r + 1]])
    elif enc == _ENC_DATE:
        rows.date(cells.ints[r].cast[DType.int32]())
    elif enc == _ENC_TIME:
        var t = _micros(cells.ints[r], _micros_per_unit(column.arrow_type))
        if not t:
            return _does_not_fit(column)
        rows.time(t.value())
    elif enc == _ENC_TIMESTAMP or enc == _ENC_TIMESTAMPTZ:
        var t = _micros(cells.ints[r], _micros_per_unit(column.arrow_type))
        if not t:
            return _does_not_fit(column)
        if enc == _ENC_TIMESTAMP:
            rows.timestamp(t.value())
        else:
            rows.timestamptz(t.value())
    elif enc == _ENC_INTERVAL:
        rows.interval(
            cells.ints[r].cast[DType.int64](), cells.days[r], cells.months[r]
        )
    else:
        return "the column has no encoding"
    return String("")


def pg_encode_rows(
    batch: RecordBatch,
    columns: List[PgWriteColumn],
    first_row: Int,
    mut rows: PgCopyRows,
) raises -> Optional[PgEncodeRefusal]:
    """Write every row of `batch` into `rows` as binary COPY tuples, the
    batch's column `c` as `columns[c]` says. `first_row` is the 1-based number
    of the batch's first row in the write. The first value that cannot be sent
    stops the encoding and is returned; `rows` then holds a partial tuple and
    is not to be sent.

    Raises:
        A batch that does not hold the columns, or a type a write does not
        send.
    """
    var cells = List[_Cells]()
    for c in range(len(columns)):
        cells.append(_extract(batch, c, columns[c].arrow_type))
    for r in range(batch.num_rows()):
        rows.begin_row(len(columns))
        for c in range(len(columns)):
            var reason = _emit(rows, columns[c], cells[c], r)
            if reason.byte_length() > 0:
                return PgEncodeRefusal(columns[c].name, first_row + r, reason^)
    return None
