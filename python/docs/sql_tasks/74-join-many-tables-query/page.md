# How do I join many tables in one query?

Add one `JOIN ... ON` per extra table, each on a key of a table already in the query: `FROM read_csv('orders.csv') AS o JOIN read_csv('customers.csv') AS c ON o.customer_id = c.customer_id JOIN ...`.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The four input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (4, 3, 2 and 2).
- The CSV files are read in the query, with `read_csv('<file>')`, each under a short name (`AS o`) that the `ON` conditions use.
- Every `JOIN` after the first names a table already in the query, so the tables can form a chain (orders, customers, regions) or a star (orders with customers and products). Qualify a column that two tables share, as `o.customer_id`. A column name only one table has needs no qualifier, so the `SELECT` lists above name none.
- The joined rows are one table for the rest of the query: the second query groups them and sums `qty`, as it would over a single file.
- An inner `JOIN` keeps a row only when its key finds a match in the next table, and a NULL key matches nothing. To keep the rows with no match, use `LEFT JOIN` for that table.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- A join promises no row order, so both queries end in `ORDER BY`.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I cross join two tables?](../71-cross-join-two-tables/page.md) (rank 71)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
