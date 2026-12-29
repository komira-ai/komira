# How do I change a column's data type?

Cast it: `CAST(col AS type)` or `col::type`, to `INTEGER`, `BIGINT`, `REAL`, `DOUBLE` or, from an integer, `VARCHAR`.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'items.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (3).
- `CAST(x AS type)` and `x::type` are the same cast. `INTEGER`, `BIGINT`, `REAL` and `DOUBLE` are served as targets, and `VARCHAR` from an integer or a string operand. `CAST(<float or decimal> AS VARCHAR)` is refused by name today.
- A cast from a float to an integer rounds half to even, as DuckDB does: 2.5 gives 2 and 3.5 gives 4. Check a float column before casting it down.
- Every value the example prints is an integer or a string. A `DOUBLE` column would print as `3.0`, so the example casts back to `BIGINT` before it prints.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I parse strings into dates?](../23-parse-strings-dates/page.md) (rank 23)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- [How do I apply a function to every value in a column?](../17-apply-function-value-column/page.md) (rank 17)
