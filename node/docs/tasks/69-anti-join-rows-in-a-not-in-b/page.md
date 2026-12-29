# How do I find rows in A that are not in B (anti-join)?

Keep the rows of A with no match in B: in the SQL text, `WHERE NOT EXISTS (SELECT 1 FROM b WHERE b.k = a.k)`, or `a ANTI JOIN b ON b.k = a.k`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv('<file>')`, where the Python example registers them with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also shows the pandas-shaped `~isin` and the polars-shaped `join(how="anti")`; the TypeScript package has no frame API, so the example writes the anti join in SQL, where `ANTI JOIN` is the form of `how="anti"`.
- An anti join returns only A's columns, and a row of A once however many rows of B match it: Ana has two orders and is in no result.
- `NOT EXISTS`, `ANTI JOIN` and `LEFT JOIN ... WHERE o.order_id IS NULL` give the same rows. The left join tests a column of B that is never NULL where a row matched, and the test goes in `WHERE`, after the join.
- `NOT IN (SELECT ...)` is the spelling that surprises: when the list holds a NULL, `x NOT IN` the list is never true, so the fourth query answers no row. Leave the NULLs out of the list, as the fifth query does, or use `NOT EXISTS`, which a NULL in B never empties.
- A NULL key matches nothing, so a row of A whose key is NULL is kept by `NOT EXISTS`: order 14, whose empty `customer_id` field reads as NULL, is among the orders whose customer is not listed.
- An anti join has a direction: the customers with no order (Bo and Di) are not the orders with no customer (13 and 14).
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. A NULL comes back as `null`, which `print` writes as `NULL`.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I compare two datasets and show the differences?](../70-compare-two-datasets-show-differences/page.md) (rank 70)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
