# How do I add a new column computed from other columns?

Write the arithmetic as a `SELECT` expression with an alias: `SELECT item, qty + spare AS stock FROM read_csv('orders.csv')` returns the new column beside the others.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes the file and answers one column, `Count`, with the number of rows it wrote (3). The file is read in the query, with `read_csv('orders.csv')`.
- A computed column is any expression in the `SELECT` list; `AS name` names it. The columns of the table stay available beside it.
- `+`, `-` and `*` of two integer columns give an integer. `//` divides two integers and drops the remainder, so `(qty + spare) // 2` is `1` for a stock of 3. `/` is true division and always gives a float, as in DuckDB: `3 / 2` is `1.5`.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes. A float would print as `7.0` in Python and `7` in JavaScript, and `CAST(<float> AS VARCHAR)` is refused by name today, so the example's prices are whole numbers of cents and it divides with `//`.
- A column named in `SELECT` cannot be used by another expression of the same `SELECT`. To build on `stock`, select it in a subquery in `FROM` and use it in the outer query, as the second query does.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- How do I add a column with if/else (case when) logic? (rank 30)
- How do I change a column's data type? (rank 12)
- How do I apply a function to every value in a column? (rank 17)
