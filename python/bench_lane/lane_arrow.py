"""The answer of a query as the runner's wire form (the lane contract): an
Arrow table in, the declared types and the rows as one line of JSON out.

    types_of(table)      the declared type of each column, `result_type_unsupported`
                         when a column's Arrow type has no name below
    rows_text(table)     the rows as one JSON array of objects, keys in column
                         order, each value in the form DuckDB's `.mode json`
                         prints
    cell_texts(table)    the same values as one list of JSON texts per column

A dictionary column is decoded first. Column names must be unique.

Values: integers as JSON integers; floats in Python's shortest round-trip
`repr` (a float32 in its own shortest form), `NaN`, `Infinity` and
`-Infinity` as bare words; a decimal as the quoted exact text of its value; a
date as the quoted `YYYY-MM-DD`; text as a JSON string; NULL as `null`; a
boolean as `true` or `false`.

Declared types: int8 .. int64 are TINYINT, SMALLINT, INTEGER, BIGINT; uint8 ..
uint64 are UTINYINT, USMALLINT, UINTEGER, UBIGINT; float32 is FLOAT and float64
DOUBLE; decimal128(p, s) is `DECIMAL(p,s)`; string, large_string and
string_view are VARCHAR; date32 is DATE; bool is BOOLEAN.
"""

import json
import struct

import pyarrow as pa

REFUSED_TYPE = "result_type_unsupported"


class Refusal(Exception):
    """The library cannot answer this query; `construct` is the token the
    runner prints (`[a-z0-9_.]+`)."""

    def __init__(self, construct):
        super().__init__(construct)
        self.construct = construct


_INTEGERS = {
    pa.int8(): "TINYINT",
    pa.int16(): "SMALLINT",
    pa.int32(): "INTEGER",
    pa.int64(): "BIGINT",
    pa.uint8(): "UTINYINT",
    pa.uint16(): "USMALLINT",
    pa.uint32(): "UINTEGER",
    pa.uint64(): "UBIGINT",
}

_TEXTS = (pa.string(), pa.large_string(), pa.string_view())


def decoded(table):
    """`table` with each dictionary column replaced by its values."""
    columns = []
    changed = False
    for col in table.columns:
        if pa.types.is_dictionary(col.type):
            col = col.cast(col.type.value_type)
            changed = True
        columns.append(col)
    return pa.table(columns, names=table.column_names) if changed else table


def type_name(arrow_type):
    """The declared type of one Arrow type; raises Refusal for any other."""
    if arrow_type in _INTEGERS:
        return _INTEGERS[arrow_type]
    if arrow_type == pa.float32():
        return "FLOAT"
    if arrow_type == pa.float64():
        return "DOUBLE"
    if pa.types.is_decimal128(arrow_type):
        return "DECIMAL({},{})".format(arrow_type.precision, arrow_type.scale)
    if arrow_type in _TEXTS:
        return "VARCHAR"
    if arrow_type == pa.date32():
        return "DATE"
    if arrow_type == pa.bool_():
        return "BOOLEAN"
    raise Refusal(REFUSED_TYPE)


def types_of(table):
    """The declared types of the columns of `table`, in order."""
    return [type_name(f.type) for f in decoded(table).schema]


def _float_text(value):
    if value != value:
        return "NaN"
    if value == float("inf"):
        return "Infinity"
    if value == float("-inf"):
        return "-Infinity"
    return repr(value)


def _float32_text(value):
    if value != value or value in (float("inf"), float("-inf")):
        return _float_text(value)
    for digits in range(1, 10):
        text = "{:.{}g}".format(value, digits)
        try:
            if struct.unpack("f", struct.pack("f", float(text)))[0] == value:
                return repr(float(text))
        except OverflowError:
            continue
    return repr(value)


def _renderer(arrow_type):
    if arrow_type in _INTEGERS:
        return str
    if arrow_type == pa.float64():
        return _float_text
    if arrow_type == pa.float32():
        return _float32_text
    if pa.types.is_decimal128(arrow_type):
        return lambda d: '"' + format(d, "f") + '"'
    if arrow_type in _TEXTS:
        return lambda s: json.dumps(s, ensure_ascii=False)
    if arrow_type == pa.date32():
        return lambda d: '"' + d.isoformat() + '"'
    if arrow_type == pa.bool_():
        return lambda b: "true" if b else "false"
    raise Refusal(REFUSED_TYPE)


def cell_texts(table):
    """One list of JSON texts per column of `table`, in column order; NULL is
    `null`. Raises Refusal for a column type the contract does not name."""
    table = decoded(table)
    out = []
    for field, column in zip(table.schema, table.columns):
        render = _renderer(field.type)
        out.append(["null" if v is None else render(v) for v in column.to_pylist()])
    return out


def rows_text(table):
    """The rows of `table` as one JSON array of objects (one line).

    Raises Refusal for an unsupported column type and ValueError when two
    columns have one name."""
    table = decoded(table)
    names = table.column_names
    if len(set(names)) != len(names):
        raise ValueError("the answer has duplicate column names: {}".format(names))
    keys = [json.dumps(n, ensure_ascii=False) for n in names]
    columns = cell_texts(table)
    rows = []
    for i in range(table.num_rows):
        rows.append("{" + ",".join(k + ":" + c[i] for k, c in zip(keys, columns)) + "}")
    return "[" + ",".join(rows) + "]"


def row_arrays_text(table):
    """The rows of `table` as one JSON array of arrays (the form of
    answers.json)."""
    columns = cell_texts(table)
    rows = []
    for i in range(table.num_rows):
        rows.append("[" + ",".join(c[i] for c in columns) + "]")
    return "[" + ",".join(rows) + "]"
