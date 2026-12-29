# How do I join many tables in one query?

Add one `JOIN ... ON` per extra table, each on a key of a table already in the query: `FROM read_csv('orders.csv') AS o JOIN read_csv('customers.csv') AS c ON o.customer_id = c.customer_id JOIN ...`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv('<file>')`, where the Python example registers them with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. The Python example also chains the pandas-shaped `merge`; the TypeScript package has no frame API, so both steps here are SQL.
- Every `JOIN` after the first names a table already in the query, so the tables can form a chain (orders, customers, regions) or a star (orders with customers and products). Qualify a column that two tables share, as `o.customer_id`. A column name only one table has needs no qualifier, so the `SELECT` lists of example.ts name none.
- The joined rows are one table for the rest of the query: the second query groups them and sums `qty`. The example keeps the joins in one string, `joins`, and both queries add to it.
- An inner `JOIN` keeps a row only when its key finds a match in the next table, and a NULL key matches nothing. To keep the rows with no match, use `LEFT JOIN` for that table.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV, and `sum` of one, is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- A join promises no row order, so both queries end in `ORDER BY`.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I cross join two tables?](../71-cross-join-two-tables/page.md) (rank 71)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
