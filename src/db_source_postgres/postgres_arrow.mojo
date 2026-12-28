# =============================================================================
# postgres_arrow — the Arrow shape of a Postgres read: the schema of the
# columns a COPY reads, and a decoded COPY batch as a RecordBatch.
# =============================================================================
#
# The mapping is the design's "Column types, Postgres" table, from the
# `PG_COL_*` kind `pg_copy_columns` gave each column:
#
#   BOOLEAN    bool            SMALLINT   int16           INTEGER    int32
#   BIGINT     int64           FLOAT      float32         DOUBLE     float64
#   DECIMAL    decimal128(p,s) VARCHAR    string          BLOB       binary
#   DATE       date32          TIME       time64[us]
#   TIMESTAMP  timestamp[us]   TIMESTAMPTZ timestamp[us, UTC]
#
# Every column is nullable. The functions here read no connection and keep no
# state; a value the column's type cannot hold was refused by the COPY frame
# before it reached a batch.
# =============================================================================

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.column_builder import ColumnBuilder
from arrow.decimal_array import Decimal128Array
from arrow.record_batch import RecordBatch, RecordBatchBuilder
from arrow.schema import Field, Schema, SchemaBuilder
from arrow.string_builder import ArrowStringBuilder
from byte_buffer.heap_region import HeapRegion

from db_postgres.wire.pg_copy_frame import PgCopyBatch
from db_postgres.wire.pg_copy_types import (
    PG_COL_BIGINT,
    PG_COL_BLOB,
    PG_COL_BOOLEAN,
    PG_COL_DATE,
    PG_COL_DECIMAL,
    PG_COL_DOUBLE,
    PG_COL_FLOAT,
    PG_COL_INTEGER,
    PG_COL_SMALLINT,
    PG_COL_TIME,
    PG_COL_TIMESTAMP,
    PG_COL_TIMESTAMPTZ,
    PG_COL_VARCHAR,
    PgCopyColumn,
)


def _field(column: PgCopyColumn) raises -> Field:
    var k = column.kind
    if k == PG_COL_BOOLEAN:
        return Field(column.name, ArrowType.BOOL, True)
    if k == PG_COL_SMALLINT:
        return Field(column.name, ArrowType.INT16, True)
    if k == PG_COL_INTEGER:
        return Field(column.name, ArrowType.INT32, True)
    if k == PG_COL_BIGINT:
        return Field(column.name, ArrowType.INT64, True)
    if k == PG_COL_FLOAT:
        return Field(column.name, ArrowType.FLOAT32, True)
    if k == PG_COL_DOUBLE:
        return Field(column.name, ArrowType.FLOAT64, True)
    if k == PG_COL_DECIMAL:
        return Field.decimal128(column.name, column.precision, column.scale, True)
    if k == PG_COL_BLOB:
        return Field(column.name, ArrowType.BINARY, True)
    if k == PG_COL_DATE:
        return Field(column.name, ArrowType.DATE32, True)
    if k == PG_COL_TIME:
        return Field(column.name, ArrowType.TIME64_US, True)
    if k == PG_COL_TIMESTAMP:
        return Field.timestamp(column.name, ArrowType.TIMESTAMP_US, "", True)
    if k == PG_COL_TIMESTAMPTZ:
        return Field.timestamp(column.name, ArrowType.TIMESTAMP_US, "UTC", True)
    return Field(column.name, ArrowType.STRING, True)


def pg_columns_schema(columns: List[PgCopyColumn]) raises -> Schema:
    """The Arrow schema of `columns`, in order, every column nullable."""
    var sb = SchemaBuilder()
    for i in range(len(columns)):
        sb.add_field(_field(columns[i]))
    return sb.build()


def _int_column[
    dtype: DType
](batch: PgCopyBatch, c: Int) raises -> Column[HeapRegion]:
    var b = ColumnBuilder[dtype].with_capacity(batch.row_count())
    for r in range(batch.row_count()):
        if batch.is_null(r, c):
            b.append_null()
        else:
            b.append(batch.get_int64(r, c).cast[dtype]())
    return b^.materialize()


def _float_column[
    dtype: DType
](batch: PgCopyBatch, c: Int) raises -> Column[HeapRegion]:
    var b = ColumnBuilder[dtype].with_capacity(batch.row_count())
    for r in range(batch.row_count()):
        if batch.is_null(r, c):
            b.append_null()
        else:
            b.append(batch.get_float64(r, c).cast[dtype]())
    return b^.materialize()


def _bool_column(batch: PgCopyBatch, c: Int) raises -> Column[HeapRegion]:
    var b = ColumnBuilder[DType.bool].with_capacity(batch.row_count())
    for r in range(batch.row_count()):
        if batch.is_null(r, c):
            b.append_null()
        else:
            b.append(batch.get_int64(r, c) != 0)
    return b^.materialize()


def _decimal_column(
    batch: PgCopyBatch, c: Int, precision: Int, scale: Int
) raises -> Column[HeapRegion]:
    var arr = Decimal128Array[HeapRegion].allocate_nullable(
        batch.row_count(), precision, scale
    )
    for r in range(batch.row_count()):
        if batch.is_null(r, c):
            arr.set_null(r)
        else:
            arr.set_i128(r, batch.get_decimal(r, c))
    return Column.from_decimal128(arr)


def _bytes_column(
    batch: PgCopyBatch, c: Int, text: Bool
) raises -> Column[HeapRegion]:
    var b = ArrowStringBuilder()
    for r in range(batch.row_count()):
        if batch.is_null(r, c):
            b.push_null()
        else:
            b.push_bytes(Span(batch.get_bytes(r, c)))
    if text:
        return b^.build()
    return b^.build_binary()


def _typed(var col: Column[HeapRegion], at: ArrowType) -> Column[HeapRegion]:
    col.arrow_type = at
    return col^


def _column(
    batch: PgCopyBatch, c: Int, column: PgCopyColumn
) raises -> Column[HeapRegion]:
    var k = column.kind
    if k == PG_COL_BOOLEAN:
        return _bool_column(batch, c)
    if k == PG_COL_SMALLINT:
        return _int_column[DType.int16](batch, c)
    if k == PG_COL_INTEGER:
        return _int_column[DType.int32](batch, c)
    if k == PG_COL_BIGINT:
        return _int_column[DType.int64](batch, c)
    if k == PG_COL_FLOAT:
        return _float_column[DType.float32](batch, c)
    if k == PG_COL_DOUBLE:
        return _float_column[DType.float64](batch, c)
    if k == PG_COL_DECIMAL:
        return _decimal_column(batch, c, column.precision, column.scale)
    if k == PG_COL_BLOB:
        return _bytes_column(batch, c, False)
    if k == PG_COL_DATE:
        return _typed(_int_column[DType.int32](batch, c), ArrowType.DATE32)
    if k == PG_COL_TIME:
        return _typed(_int_column[DType.int64](batch, c), ArrowType.TIME64_US)
    if k == PG_COL_TIMESTAMP or k == PG_COL_TIMESTAMPTZ:
        return _typed(
            _int_column[DType.int64](batch, c), ArrowType.TIMESTAMP_US
        )
    return _bytes_column(batch, c, True)


def pg_batch_to_record_batch(
    batch: PgCopyBatch, columns: List[PgCopyColumn]
) raises -> RecordBatch:
    """The rows of `batch` as a RecordBatch over `pg_columns_schema(columns)`.

    `batch` holds one cell per column of `columns`, in the order of
    `columns`: the frame that decoded it was built from the same list."""
    var rbb = RecordBatchBuilder()
    for c in range(len(columns)):
        rbb.add_column(_column(batch, c, columns[c]))
    return rbb.build(pg_columns_schema(columns))
