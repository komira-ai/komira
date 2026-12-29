# How do I rename columns?

Give a column a new name with `AS` in `SELECT`.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (3).
- The file is read in the query, with `read_csv('orders.csv')`.
- `expr AS name` names a column of the result, whether it is a column of the file or a computed value, and `ORDER BY` can use the new name.
- `(SELECT ...) d (x, y)` gives the columns of a subquery new names by position.
- `SELECT * RENAME (...)` is refused by name, with the advice to select the columns and rename with `AS`; the column list of a table alias (`FROM t AS x(a, b)`) and `ALTER TABLE ... RENAME COLUMN` are not supported today.
- An alias is a plain name: a double-quoted identifier such as `AS "Total Amount"` is refused (komira-ai/komira#2382).
- Every column the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I apply a function to every value in a column?](../17-apply-function-value-column/page.md) (rank 17)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- How do I lowercase, trim and replace text in a column? (rank 42)
