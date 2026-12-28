"""The comparison policy of the lane tests: a worker's answer against the tiny
reference's (`answers.json` entry), by the runner's rules.

- the rows are a multiset: their order does not matter;
- when the query has an ORDER BY (`order_keys`), the worker's rows must come
  in that order: row by row, the cells of the key columns equal the
  reference's (rows tied on the keys may come in any order);
- integers, text, dates and booleans are exact; NULL equals NULL only;
- floats are equal within max(1e-9 * the larger magnitude, 1e-6), and NaN
  equals NaN;
- DECIMAL: `values` (pandas, polars: decimals read as float64) compares them
  as floats; `typed` (komira) compares the exact values, `"1.50"` equal to
  `"1.5"`, and the declared types must be the reference's, a HUGEINT being
  DECIMAL(38,0) (the one departure of an Arrow representation limit).

`compare_answer` returns the list of differences, empty when the answer is
the reference's.
"""

from decimal import Decimal

_INTEGERS = {
    "TINYINT", "SMALLINT", "INTEGER", "BIGINT", "UTINYINT", "USMALLINT", "UINTEGER", "UBIGINT",
}
_FLOATS = {"FLOAT", "DOUBLE"}


def kind_of(declared):
    """`int`, `float`, `decimal`, `text` (text, date) or `bool`."""
    if declared in _INTEGERS:
        return "int"
    if declared in _FLOATS:
        return "float"
    if declared == "HUGEINT" or declared.startswith("DECIMAL("):
        return "decimal"
    if declared == "BOOLEAN":
        return "bool"
    return "text"


def declared_equal(want, got):
    """Whether the declared type `got` is `want`, a HUGEINT being
    DECIMAL(38,0)."""
    return ("DECIMAL(38,0)" if want == "HUGEINT" else want) == got


def float_equal(a, b):
    """The runner's float rule."""
    if a != a and b != b:
        return True
    if a != a or b != b:
        return False
    if a == b:
        return True
    return abs(a - b) <= max(1e-9 * max(abs(a), abs(b)), 1e-6)


def _is_number(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def cell_equal(want, got, kind, mode):
    """Whether one cell `got` is the reference cell `want`."""
    if want is None or got is None:
        return want is None and got is None
    if kind == "int":
        return isinstance(got, int) and not isinstance(got, bool) and want == got
    if kind == "float":
        return _is_number(got) and float_equal(float(want), float(got))
    if kind == "decimal":
        if mode == "typed":
            return isinstance(got, str) and Decimal(want) == Decimal(got)
        if isinstance(got, str):
            return float_equal(float(Decimal(want)), float(Decimal(got)))
        return _is_number(got) and float_equal(float(Decimal(want)), float(got))
    return type(want) is type(got) and want == got


def _sort_key(cell, kind):
    if cell is None:
        return (0, 0.0)
    if kind in ("float", "decimal"):
        number = float(cell) if not isinstance(cell, str) else float(Decimal(cell))
        return (2, 0.0) if number != number else (1, number)
    return (1, 0.0)


def _rows_equal(want, got, kinds, mode):
    return all(cell_equal(w, g, k, mode) for w, g, k in zip(want, got, kinds))


def _grouped(rows, kinds):
    """{the exact cells of a row: the rows with them}, each group sorted by
    its inexact cells."""
    groups = {}
    for row in rows:
        exact = tuple(repr(c) for c, k in zip(row, kinds) if k not in ("float", "decimal"))
        groups.setdefault(exact, []).append(row)
    for rows_of in groups.values():
        rows_of.sort(key=lambda r: [_sort_key(c, k) for c, k in zip(r, kinds) if k in ("float", "decimal")])
    return groups


def compare_answer(reference, columns, types, rows, mode):
    """The differences between a worker's answer and `reference`, an entry of
    answers.json (`columns`, `types`, `rows`, `order_keys`).

    `columns`, `types` and `rows` are the worker's: the names (the keys of
    its rows), the `types` of its `rows` reply, and its rows as lists of
    cells; `mode` is the `compare` of its `prepared` reply, `values` or
    `typed`."""
    found = []
    if columns != reference["columns"]:
        return ["columns are {}, the reference has {}".format(columns, reference["columns"])]
    if mode == "typed":
        for name, want, got in zip(columns, reference["types"], types):
            if not declared_equal(want, got):
                found.append("column {} is declared {}, the reference's is {}".format(name, got, want))
        if len(types) != len(reference["types"]):
            found.append("{} declared types, the reference has {}".format(len(types), len(reference["types"])))
    if len(rows) != len(reference["rows"]):
        found.append("{} rows, the reference has {}".format(len(rows), len(reference["rows"])))
        return found
    kinds = [kind_of(t) for t in reference["types"]]
    want_groups = _grouped(reference["rows"], kinds)
    got_groups = _grouped(rows, kinds)
    for exact in sorted(set(want_groups) | set(got_groups)):
        want_rows = want_groups.get(exact, [])
        got_rows = got_groups.get(exact, [])
        if len(want_rows) != len(got_rows):
            found.append("rows with cells {} are {} times in the answer, {} in the reference".format(
                ", ".join(exact), len(got_rows), len(want_rows)
            ))
            continue
        for want, got in zip(want_rows, got_rows):
            if not _rows_equal(want, got, kinds, mode):
                found.append("row {} is not in the answer, which has {}".format(want, got))
    if not found:
        for index, (want, got) in enumerate(zip(reference["rows"], rows)):
            for column, _descending, _nulls_first in reference["order_keys"]:
                if not cell_equal(want[column], got[column], kinds[column], mode):
                    return ["row {} is out of order on column {}: {} where the reference has {}".format(
                        index, columns[column], got[column], want[column]
                    )]
    return found
