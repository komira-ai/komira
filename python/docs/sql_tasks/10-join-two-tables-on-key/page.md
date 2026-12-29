# How do I join two tables on a key?

Write `JOIN ... ON` with the key in the condition: `FROM read_csv('orders.csv') AS o JOIN read_csv('customers.csv') AS c ON o.customer_id = c.customer_id` pairs each order with its customer, and `LEFT JOIN` keeps the orders that have none.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The two input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (3 and 4). The row order in a CSV file does not matter here, because every query ends in `ORDER BY`.
- The CSV files are read in the query, with `read_csv('<file>')`.
- Every value the example prints is an integer or a string, so the Python lines and the TypeScript lines print the same bytes.
- `JOIN` is an inner join: order 13 has customer 4, who is not in `customers.csv`, so it is dropped. `LEFT JOIN` keeps it and gives NULL for the customer's columns, which the output prints as `NULL`.
- A join gives rows in no promised order. Sort them with `ORDER BY`, using keys that leave no ties among the rows you print.
- A NULL key matches nothing in an `ON` equality.
- Both files have a `city` column. Name each as `o.city` and `c.city` and give each its own output name, as the last query does; the output of one query must not repeat a column name.

## Related

- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
