# =============================================================================
# sql_shell/output.mojo -- an answer as the shell prints it
# =============================================================================
#
# The three output formats of `komira-sql --format`:
#
# - `table` (the default): the column names between `+---+` rules, one line
#   per row, numbers aligned right and everything else left (widths count
#   code points), a NULL written `NULL`, then `(<n> rows)` (`(1 row)` for one).
# - `csv`: RFC 4180. A header line of the column names, then one line per row,
#   fields separated by `,`; a field holding `,`, `"`, a CR or a LF is quoted
#   with `"` and its `"` doubled; a NULL is an empty field. Lines end in LF.
# - `arrow`: the Arrow IPC streaming format, `[Schema][RecordBatch]*[EOS]`,
#   one RecordBatch message per chunk of the answer (arrow_ipc's encoders). A
#   dictionary-encoded string column is written as a plain string column.
#
# A cell's text in `table` and `csv` is: an integer in decimal; a float in
# Mojo's shortest round-trip spelling at its own width (a FLOAT32 0.1 is
# `0.1`); `true` or `false`; a string as it is; a
# DATE32 as `YYYY-MM-DD`; a timestamp as `YYYY-MM-DD HH:MM:SS`, then the
# fraction of a second with its trailing zeros dropped, then `+00` when the
# column carries a time zone (the instant is shown in UTC); a DECIMAL128 with
# its scale's digits after a `.`. A column of any other type is refused by
# name (`OUTPUT_TYPE_UNSUPPORTED`): `--format arrow` writes every type the
# encoders write.

from arrow.arrow_types import ArrowType
from arrow.column import Column
from arrow.schema import Field, RecordBatch, Schema, SchemaBuilder
from arrow.string_array import StringArray
from arrow.table import Table
from arrow_ipc.ipc_encoder_dispatch import (
    arrow_ipc_eos_bytes,
    encode_record_batch_message,
    encode_schema_message,
)
from byte_buffer.heap_region import HeapRegion
from byte_buffer.shared_aligned_buffer import SharedAlignedBuffer
from containers.slab import Slab

comptime FORMAT_TABLE = "table"
comptime FORMAT_CSV = "csv"
comptime FORMAT_ARROW = "arrow"

comptime OUTPUT_TYPE_UNSUPPORTED = "OUTPUT_TYPE_UNSUPPORTED"
"""A column of a type `table` and `csv` do not print."""


def output_formats() -> List[String]:
    """The values `--format` takes, the default first."""
    return [String(FORMAT_TABLE), String(FORMAT_CSV), String(FORMAT_ARROW)]


def _is_numeric(at: ArrowType) -> Bool:
    return (
        at == ArrowType.INT8
        or at == ArrowType.INT16
        or at == ArrowType.INT32
        or at == ArrowType.INT64
        or at == ArrowType.UINT8
        or at == ArrowType.UINT16
        or at == ArrowType.UINT32
        or at == ArrowType.UINT64
        or at == ArrowType.FLOAT32
        or at == ArrowType.FLOAT64
        or at == ArrowType.DECIMAL128
    )


def _two(n: Int) -> String:
    return ("0" if n < 10 else "") + String(n)


def date_text(days: Int) -> String:
    """`YYYY-MM-DD` of the day `days` after 1970-01-01 (proleptic Gregorian;
    the civil-from-days rule, valid for every Int32 day)."""
    var z = days + 719468
    var era = (z if z >= 0 else z - 146096) // 146097
    var doe = z - era * 146097
    var yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
    var doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
    var mp = (5 * doy + 2) // 153
    var d = doy - (153 * mp + 2) // 5 + 1
    var m = mp + 3 if mp < 10 else mp - 9
    var y = yoe + era * 400 + (1 if m <= 2 else 0)
    var year = String(y)
    if y >= 0:
        while year.byte_length() < 4:
            year = "0" + year.copy()
    return year + "-" + _two(m) + "-" + _two(d)


def timestamp_text(value: Int, per_second: Int) -> String:
    """`YYYY-MM-DD HH:MM:SS[.fff]` of `value` units after the epoch, at
    `per_second` units to a second; the fraction drops its trailing zeros."""
    var secs = value // per_second
    var frac = value - secs * per_second
    var days = secs // 86400
    var in_day = secs - days * 86400
    var out = date_text(days) + " " + _two(in_day // 3600) + ":"
    out += _two((in_day // 60) % 60) + ":" + _two(in_day % 60)
    if frac == 0:
        return out^
    var digits = String(frac + per_second)  # a leading 1, then the fraction's digits
    var end = digits.byte_length()
    while end > 2 and digits[byte = end - 1 : end] == "0":
        end -= 1
    return out + "." + String(digits[byte=1:end])


def decimal_text(unscaled: SIMD[DType.int128, 1], scale: Int) -> String:
    """The decimal `unscaled * 10^-scale`, with `scale` digits after the
    point (none, and no point, for a scale of 0)."""
    var negative = unscaled < 0
    var magnitude = SIMD[DType.uint128, 1](-unscaled) if negative else SIMD[DType.uint128, 1](unscaled)
    var digits = String(magnitude)
    if scale > 0:
        while digits.byte_length() <= scale:
            digits = "0" + digits.copy()
        var cut = digits.byte_length() - scale
        digits = String(digits[byte=0:cut]) + "." + String(digits[byte=cut:])
    return ("-" if negative else "") + digits


def _per_second(at: ArrowType) -> Int:
    if at == ArrowType.TIMESTAMP_S:
        return 1
    if at == ArrowType.TIMESTAMP_MS:
        return 1000
    if at == ArrowType.TIMESTAMP_NS:
        return 1000000000
    return 1000000  # TIMESTAMP and TIMESTAMP_US


def _is_timestamp(at: ArrowType) -> Bool:
    return (
        at == ArrowType.TIMESTAMP
        or at == ArrowType.TIMESTAMP_S
        or at == ArrowType.TIMESTAMP_MS
        or at == ArrowType.TIMESTAMP_US
        or at == ArrowType.TIMESTAMP_NS
    )


def check_printable(schema: Schema) raises:
    """Raises OUTPUT_TYPE_UNSUPPORTED naming the first column of `schema`
    whose type `table` and `csv` do not print."""
    for c in range(schema.num_columns()):
        var at = schema.field_arrow_type(c)
        if (
            _is_numeric(at)
            or _is_timestamp(at)
            or at == ArrowType.NULL
            or at == ArrowType.BOOL
            or at == ArrowType.STRING
            or at == ArrowType.LARGE_STRING
            or at == ArrowType.DICTIONARY
            or at == ArrowType.DATE32
        ):
            continue
        raise Error(
            String(OUTPUT_TYPE_UNSUPPORTED) + ": column '" + schema.field_name(c)
            + "' has Arrow type id " + String(Int(at.type_id))
            + ", which --format table and csv do not print; --format arrow"
            " writes it"
        )


def cell_text(batch: RecordBatch, col: Int, row: Int) raises -> Optional[String]:
    """The text of one cell, or none for a NULL. The column's type is one
    `check_printable` takes."""
    ref column = batch.column_at(col)
    if column.is_null_at(row):
        return None
    var at = batch.schema.field_arrow_type(col)
    if at == ArrowType.DICTIONARY:
        return batch.column_as_string(col).get(row)
    if at == ArrowType.STRING or at == ArrowType.LARGE_STRING:
        return column.utf8_value_at(row)
    if at == ArrowType.BOOL:
        return String("true") if column.as_boolean().get(row) else String("false")
    if at == ArrowType.INT8:
        return String(column.as_primitive[DType.int8]().get(row))
    if at == ArrowType.INT16:
        return String(column.as_primitive[DType.int16]().get(row))
    if at == ArrowType.INT32:
        return String(column.as_primitive[DType.int32]().get(row))
    if at == ArrowType.INT64:
        return String(column.as_primitive[DType.int64]().get(row))
    if at == ArrowType.UINT8:
        return String(column.as_primitive[DType.uint8]().get(row))
    if at == ArrowType.UINT16:
        return String(column.as_primitive[DType.uint16]().get(row))
    if at == ArrowType.UINT32:
        return String(column.as_primitive[DType.uint32]().get(row))
    if at == ArrowType.UINT64:
        return String(column.as_primitive[DType.uint64]().get(row))
    if at == ArrowType.FLOAT32:
        return String(column.as_primitive[DType.float32]().get(row))
    if at == ArrowType.FLOAT64:
        return String(column.as_primitive[DType.float64]().get(row))
    if at == ArrowType.DATE32:
        return date_text(Int(column.as_primitive[DType.int32]().get(row)))
    if at == ArrowType.DECIMAL128:
        return decimal_text(
            column.as_decimal128().get_i128(row),
            batch.schema.field_decimal_scale(col),
        )
    if _is_timestamp(at):
        var text = timestamp_text(
            Int(column.as_primitive[DType.int64]().get(row)), _per_second(at)
        )
        if batch.schema.field_tz(col).byte_length() > 0:
            text += "+00"
        return text^
    # A NULL column: every cell is null, so is_null_at answered above.
    return None


def _pad_right(s: String, width: Int) -> String:
    var out = s.copy()
    for _ in range(width - s.count_codepoints()):
        out += " "
    return out^


def _pad_left(s: String, width: Int) -> String:
    var out = String("")
    for _ in range(width - s.count_codepoints()):
        out += " "
    return out + s


def _rule(widths: List[Int]) -> String:
    var line = String("+")
    for w in widths:
        for _ in range(w + 2):
            line += "-"
        line += "+"
    return line^


def format_table(table: Table) raises -> String:
    """`table` as `--format table` prints it: every row, read across its
    chunks. Raises OUTPUT_TYPE_UNSUPPORTED for a column it does not print."""
    ref schema = table.schema()
    check_printable(schema)
    var ncols = table.num_columns()
    var nrows = table.num_rows()
    var cells = List[String]()
    for i in range(table.num_chunks()):
        ref batch = table.chunk(i)
        for r in range(batch.num_rows()):
            for c in range(ncols):
                cells.append(cell_text(batch, c, r).or_else(String("NULL")))
    var widths = List[Int]()
    var numeric = List[Bool]()
    for c in range(ncols):
        var w = schema.field_name(c).count_codepoints()
        for r in range(nrows):
            w = max(w, cells[r * ncols + c].count_codepoints())
        widths.append(w)
        numeric.append(_is_numeric(schema.field_arrow_type(c)))
    var rule = _rule(widths)
    var out = rule + "\n|"
    for c in range(ncols):
        out += " " + _pad_right(schema.field_name(c), widths[c]) + " |"
    out += "\n" + rule + "\n"
    for r in range(nrows):
        out += "|"
        for c in range(ncols):
            ref cell = cells[r * ncols + c]
            out += " " + (_pad_left(cell, widths[c]) if numeric[c] else _pad_right(cell, widths[c])) + " |"
        out += "\n"
    if nrows > 0:
        out += rule + "\n"
    out += "(" + String(nrows) + (" row)\n" if nrows == 1 else " rows)\n")
    return out^


def _csv_field(s: String) -> String:
    var needs = False
    for b in s.as_bytes():
        if b == UInt8(ord(",")) or b == UInt8(ord('"')) or b == UInt8(ord("\n")) or b == UInt8(ord("\r")):
            needs = True
            break
    if not needs:
        return s.copy()
    return '"' + s.replace('"', '""') + '"'


def format_csv(table: Table) raises -> String:
    """`table` as `--format csv` prints it. Raises OUTPUT_TYPE_UNSUPPORTED for
    a column it does not print."""
    ref schema = table.schema()
    check_printable(schema)
    var ncols = table.num_columns()
    var out = String("")
    for c in range(ncols):
        if c > 0:
            out += ","
        out += _csv_field(schema.field_name(c))
    out += "\n"
    for i in range(table.num_chunks()):
        ref batch = table.chunk(i)
        for r in range(batch.num_rows()):
            for c in range(ncols):
                if c > 0:
                    out += ","
                var cell = cell_text(batch, c, r)
                if cell:
                    out += _csv_field(cell.value())
            out += "\n"
    return out^


def _append(mut out: List[UInt8], frame: SharedAlignedBuffer[HeapRegion]):
    for i in range(frame.len()):
        out.append(frame.read_u8_at(i))


def _plain_schema(schema: Schema) raises -> Schema:
    """`schema` with every DICTIONARY field a STRING field of the same name
    and nullability."""
    var sb = SchemaBuilder()
    for c in range(schema.num_columns()):
        if schema.field_arrow_type(c) == ArrowType.DICTIONARY:
            sb.add_field(Field(schema.field_name(c), ArrowType.STRING, schema.field_nullable(c)))
        else:
            sb.add_field(schema.field_at(c))
    return sb.build()


def _plain_columns(var batch: RecordBatch) raises -> Slab[Column[HeapRegion]]:
    """The columns of `batch`, each dictionary-encoded string column decoded
    into a plain string column."""
    var values = List[List[String]]()
    var valid = List[List[Bool]]()
    for c in range(batch.num_columns()):
        values.append(List[String]())
        valid.append(List[Bool]())
        if batch.schema.field_arrow_type(c) == ArrowType.DICTIONARY:
            for r in range(batch.num_rows()):
                var cell = cell_text(batch, c, r)
                valid[c].append(Bool(cell))
                values[c].append(cell.or_else(String("")))
    var dictionary = List[Bool]()
    for c in range(batch.num_columns()):
        dictionary.append(batch.schema.field_arrow_type(c) == ArrowType.DICTIONARY)
    var taken = batch.take_columns()
    var columns = Slab[Column[HeapRegion]]()
    for c in range(len(taken)):
        var column = taken.take_slot_unchecked(c)
        if dictionary[c]:
            columns.append(Column.from_string(StringArray.from_strings_with_validity(values[c], valid[c])))
        else:
            columns.append(column^)
    taken.set_len_unchecked(0)
    return columns^


def arrow_stream(var table: Table) raises -> List[UInt8]:
    """`table` as `--format arrow` writes it: the bytes of one Arrow IPC
    stream, the schema, a RecordBatch message per chunk, then the end-of-stream
    marker. A chunk with no rows is written too; an answer with no column is
    the schema and the marker."""
    var out = List[UInt8]()
    _append(out, encode_schema_message(_plain_schema(table.schema())))
    var chunks = table.take_chunks()
    for i in range(len(chunks)):
        var batch = chunks.take_slot_unchecked(i)
        if batch.num_columns() > 0:
            _append(out, encode_record_batch_message(_plain_columns(batch^)))
    chunks.set_len_unchecked(0)
    _append(out, arrow_ipc_eos_bytes())
    return out^
