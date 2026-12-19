# How do I select or drop columns?

Name the columns you want in the `SELECT` list, in the order you want them. To drop columns and keep the rest, write `SELECT * EXCLUDE (...)`.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (3). The file is read in the query, with `read_csv('orders.csv')`.
- `LIMIT 0` answers the columns of a query and no row, so it is a quick way to see a file's column names.
- `SELECT * EXCLUDE (region, note)` is every column but those named, in the table's order, as in DuckDB; one name may go without the parentheses (`* EXCLUDE note`), and the names match in any case. A table-qualified star takes the list too: `SELECT o.* EXCLUDE (note) FROM orders AS o JOIN customers AS c ON ...`. Over a join, `* EXCLUDE (k)` drops the column `k` of both sides.
- A name the star does not have, and a list that names every column, are refused at bind, naming them. DuckDB's `* REPLACE (...)` and `* RENAME (...)` are not built and are refused by name: write the column with its expression or `AS` instead.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- Rows come back in no promised order unless the query sorts them, so every query that returns rows ends in `ORDER BY order_id`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I reorder columns?](../66-reorder-columns/page.md) (rank 66)
