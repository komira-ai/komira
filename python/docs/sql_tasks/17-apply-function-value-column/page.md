# How do I apply a function to every value in a column?

Write the function as a built-in SQL function in `SELECT`, `WHERE` or an aggregate, and the engine runs it over every value of the column. A function of your own is not available yet, so this form is partial.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'items.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (3).
- A function of a column is an expression: `upper(name)`, `length(name)`, `replace(name, 'a', '4')`, `abs(qty - 10)`, `price * 2` and `CASE WHEN ... END` each give one value per row. The same expression can sit in `WHERE`, as in `WHERE length(name) > 2`, or inside an aggregate, as in `sum(abs(qty - 10))`.
- Pick the built-in function that does what your function does. The ones the engine has are the scalar functions of DuckDB that its function table lists, such as `lower`, `trim`, `substr`, `concat`, `sqrt`, `power` and `round(x)`.
- What is missing is a function of your own. A name that is not a built-in is refused by name, and `probe_user_function.sql` beside this page calls `shout(name)` and must fail with the line in `probe_user_function.error.txt`: the engine says no function is declared under that name. SQL has no statement that declares a function of your own today; calling one from SQL is komira-ai/komira#2330.
- `round(x, digits)` is refused by name: only `round(x)` runs.
- The day the probe runs to the end, this page's check goes red, and the page and the catalogue status change with it.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes. A float would print as `7.0` in Python and `7` in JavaScript, and `CAST(<float> AS VARCHAR)` is refused by name today, so the example's numbers are whole: prices are in cents, and `sqrt` is left out because it gives a float.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3)
- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
