# The answers of an arm whose library holds decimal columns as floats (pandas,
# polars: `EngineArm.values_only`) are compared by value alone. Both sides, the
# arm's and DuckDB's, are first turned into the same form: every exact decimal
# becomes the double nearest its text, compared under the float tolerance, and
# the declared column types are dropped, so they are not compared (the
# comparison compares types only when both sides record them). Integers, text
# and NULLs are unchanged, and an integer column still meets a double column as
# numbers (bench_duckdb, compare.mojo).

from bench_duckdb import KIND_DECIMAL, Cell, ResultSet


def values_only_rows(rows: ResultSet) raises -> ResultSet:
    """`rows` with each decimal cell as a real cell of its value and no
    declared types."""
    var out = ResultSet()
    out.names = rows.names.copy()
    for r in range(rows.row_count()):
        var row = List[Cell]()
        for c in range(len(rows.rows[r])):
            ref cell = rows.rows[r][c]
            if cell.kind == KIND_DECIMAL:
                row.append(Cell.real(atof(cell.s)))
            else:
                row.append(cell.copy())
        out.add_row(row^)
    return out^
