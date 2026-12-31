"""The text `print(result)` writes: a table between `+---+` rules.

The layout is sdk's `format_table` (src/sdk/table_display.mojo), read across the
chunks of a Table and with a NULL cell written `NULL`: the column names, a row of
short type names, one line per row (at most 20), then the row count (`N rows`,
with `(showing 20, ... M more rows)` when rows were cut). Numbers are aligned
right and everything else left, and widths count code points. A table with no
columns is `(empty: 0 columns, N rows)`. Unlike `format_table`, a
dictionary-encoded string column under a DICTIONARY field reads through its
dictionary, a float32 column reads as float32, and a cell of a type it has no
reader for (a date, a binary, a decimal) is refused by name instead of being
read as an int64.
"""

from arrow.arrow_types import ArrowType
from arrow.schema import RecordBatch
from arrow.table import Table

comptime MAX_ROWS = 20
"""The rows `print(result)` shows."""


def type_short_name(at: ArrowType) -> String:
    """The short name of a column type in the table's second row."""
    if at == ArrowType.BOOL:
        return "bool"
    if at == ArrowType.INT8:
        return "i8"
    if at == ArrowType.INT16:
        return "i16"
    if at == ArrowType.INT32:
        return "i32"
    if at == ArrowType.INT64:
        return "i64"
    if at == ArrowType.UINT8:
        return "u8"
    if at == ArrowType.UINT16:
        return "u16"
    if at == ArrowType.UINT32:
        return "u32"
    if at == ArrowType.UINT64:
        return "u64"
    if at == ArrowType.FLOAT16:
        return "f16"
    if at == ArrowType.FLOAT32:
        return "f32"
    if at == ArrowType.FLOAT64:
        return "f64"
    if at == ArrowType.STRING or at == ArrowType.LARGE_STRING:
        return "str"
    if at == ArrowType.BINARY or at == ArrowType.LARGE_BINARY:
        return "bin"
    if at == ArrowType.DATE32 or at == ArrowType.DATE64:
        return "date"
    if at == ArrowType.DICTIONARY:
        return "dict"
    if at == ArrowType.DECIMAL128:
        return "dec128"
    return "?"


def is_numeric(at: ArrowType) -> Bool:
    """Whether a column of type `at` is aligned right."""
    return (
        at == ArrowType.INT8
        or at == ArrowType.INT16
        or at == ArrowType.INT32
        or at == ArrowType.INT64
        or at == ArrowType.UINT8
        or at == ArrowType.UINT16
        or at == ArrowType.UINT32
        or at == ArrowType.UINT64
        or at == ArrowType.FLOAT16
        or at == ArrowType.FLOAT32
        or at == ArrowType.FLOAT64
        or at == ArrowType.DECIMAL128
    )


def cell_text(batch: RecordBatch, col: Int, row: Int) raises -> String:
    """The text of one cell: `NULL` for a null; a string as it is, a
    dictionary-encoded one through its dictionary; `true` or `false`; an
    integer or a float in Mojo's spelling. Raises for a cell of any other type
    (a date, a binary, a decimal), naming the type, and when the cell cannot
    be read."""
    ref column = batch.column_at(col)
    if column.is_null_at(row):
        return "NULL"
    if column.arrow_type == ArrowType.DICTIONARY:
        return batch.column_as_string(col).get(row)
    var at = batch.schema.field_arrow_type(col)
    if at == ArrowType.STRING or at == ArrowType.LARGE_STRING:
        return column.utf8_value_at(row)
    if at == ArrowType.BOOL:
        return "true" if batch.column_as_boolean(col).get(row) else "false"
    if at == ArrowType.INT64:
        return String(Int(batch.column_as_primitive_int64(col).get(row)))
    if at == ArrowType.INT32:
        return String(Int(batch.column_as_primitive_int32(col).get(row)))
    if at == ArrowType.FLOAT64:
        return String(batch.column_as_primitive_float64(col).get(row))
    if at == ArrowType.FLOAT32:
        return String(Float64(batch.column_as_primitive_float32(col).get(row)))
    if at == ArrowType.INT8:
        return String(column.as_primitive[DType.int8]().get(row))
    if at == ArrowType.INT16:
        return String(column.as_primitive[DType.int16]().get(row))
    if at == ArrowType.UINT8:
        return String(column.as_primitive[DType.uint8]().get(row))
    if at == ArrowType.UINT16:
        return String(column.as_primitive[DType.uint16]().get(row))
    if at == ArrowType.UINT32:
        return String(column.as_primitive[DType.uint32]().get(row))
    if at == ArrowType.UINT64:
        return String(column.as_primitive[DType.uint64]().get(row))
    raise Error("a cell of type " + type_short_name(at) + " cannot be printed yet")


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


def format_result(table: Table, max_rows: Int = MAX_ROWS) raises -> String:
    """The text of `table`: its first `max_rows` rows, read across its chunks
    without consuming it. Raises when a cell cannot be read."""
    var ncols = table.num_columns()
    var nrows = table.num_rows()
    if ncols == 0:
        return String("(empty: 0 columns, ") + String(nrows) + " rows)"
    ref schema = table.schema()
    var names = List[String]()
    var types = List[String]()
    var numeric = List[Bool]()
    for c in range(ncols):
        names.append(schema.field_name(c))
        types.append(type_short_name(schema.field_arrow_type(c)))
        numeric.append(is_numeric(schema.field_arrow_type(c)))
    var shown = min(nrows, max_rows)
    var cells = List[String]()
    var taken = 0
    for i in range(table.num_chunks()):
        ref batch = table.chunk(i)
        var r = 0
        while r < batch.num_rows() and taken < shown:
            for c in range(ncols):
                cells.append(cell_text(batch, c, r))
            r += 1
            taken += 1
    var widths = List[Int]()
    for c in range(ncols):
        var w = max(names[c].count_codepoints(), types[c].count_codepoints())
        for r in range(shown):
            w = max(w, cells[r * ncols + c].count_codepoints())
        widths.append(w)
    var rule = _rule(widths)
    var out = rule + "\n|"
    for c in range(ncols):
        out += " " + _pad_right(names[c], widths[c]) + " |"
    out += "\n|"
    for c in range(ncols):
        out += " " + _pad_right(types[c], widths[c]) + " |"
    out += "\n" + rule + "\n"
    for r in range(shown):
        out += "|"
        for c in range(ncols):
            ref cell = cells[r * ncols + c]
            out += " " + (_pad_left(cell, widths[c]) if numeric[c] else _pad_right(cell, widths[c])) + " |"
        out += "\n"
    out += rule + "\n" + String(nrows) + " rows"
    if shown < nrows:
        out += " (showing " + String(shown) + ", ... " + String(nrows - shown) + " more rows)"
    return out^
