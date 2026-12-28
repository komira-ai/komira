# How do I group by a column and sum another column?

Use `GROUP BY` on the column and `sum()` on the other: `SELECT region, sum(amount) FROM read_csv('orders.csv') GROUP BY region ORDER BY region`.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (5).
- The CSV file is read in the query, with `read_csv('orders.csv')`.
- `GROUP BY` promises no row order, so the queries end in `ORDER BY region`, which leaves no ties because each region is one row.
- A `sum()` of an integer column is a `DECIMAL(38, 0)` (DuckDB's is a 128-bit integer, which Arrow has no type for), and both the Python lines and the TypeScript lines print it as its digits. `count(*)` and `max()` of an integer column are integers.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes. A float would print as `7.0` in Python and `7` in JavaScript, and `CAST(<float> AS VARCHAR)` is refused by name today, so the example's numbers are whole.
- A `NULL` in the key column forms a group of its own, and `sum()` skips `NULL` values.

## Related

- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25)
- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
