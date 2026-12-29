# How do I find rows in A that are not in B (anti-join)?

Keep the rows of A with no match in B: `WHERE NOT EXISTS (SELECT 1 FROM b WHERE b.k = a.k)`, or `a ANTI JOIN b ON b.k = a.k`.

The statements are [example.sql](example.sql). komira's tests run them with `run_sql.py` against the built wheel and with `run_sql.ts` against the built npm package, and hold what each prints to [expected_output.txt](expected_output.txt), byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. Python: run `pip install komira`, save [run_sql.py](../run_sql.py) in that folder, and run `python run_sql.py` there.
3. TypeScript, on Node.js 22.18 or later: in that folder run `npm init -y`, then `npm pkg set type=module` (`run_sql.ts` uses top-level `await`, which needs an ES module), then `npm install @komira-ai/komira apache-arrow`; save [run_sql.ts](../../../../node/docs/run_sql.ts) in that folder, and run `node run_sql.ts` there.

## Notes

- The two input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>.csv' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (4 and 5). The files are read in the query, with `read_csv('<file>')`.
- An anti join returns only A's columns, and a row of A once however many rows of B match it: Ana has two orders and is in no result.
- `NOT EXISTS`, `ANTI JOIN` and `LEFT JOIN ... WHERE o.order_id IS NULL` give the same rows. The left join tests a column of B that is never NULL where a row matched, and the test goes in `WHERE`, after the join.
- `NOT IN (SELECT ...)` is the spelling that surprises: when the list holds a NULL, `x NOT IN` the list is never true, so the fourth query answers no row. Leave the NULLs out of the list, as the fifth query does, or use `NOT EXISTS`, which a NULL in B never empties.
- A NULL key matches nothing, so a row of A whose key is NULL is kept by `NOT EXISTS`: order 14, which has no customer, is among the orders whose customer is not listed.
- An anti join has a direction: the customers with no order (Bo and Di) are not the orders with no customer (13 and 14).
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.
- Every value the example prints is an integer, a string or NULL, so the Python lines and the TypeScript lines print the same bytes.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I compare two datasets and show the differences?](../70-compare-two-datasets-show-differences/page.md) (rank 70)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
