# How do I left join and keep unmatched rows?

Write `LEFT JOIN ... ON`: every row of the left table stays, and the right table's columns are NULL where nothing matched.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read in the query, with `read_csv('<file>')`, where the Python example registers them with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also joins with the pandas-shaped `merge(..., how="left")`; the TypeScript package has no frame API, so the example joins in SQL.
- Order 13 belongs to customer 9, who is not in `customers.csv`: a left join drops right rows with no left match. `FULL JOIN` keeps the unmatched rows of both sides; `RIGHT JOIN` keeps every order but drops Bo.
- To find the unmatched rows, add `WHERE o.order_id IS NULL`, a column of the right table that is never NULL where a row matched. The test goes in `WHERE`, after the join; in `ON` it would only change which orders match.
- `count(o.order_id)` skips NULLs, so a customer with no order counts 0; `count(*)` counts the one row the left join gives Bo, so it answers 1.
- A NULL key matches nothing in an `ON` equality.
- A join gives rows in no promised order. Sort them with `ORDER BY`, using keys that leave no ties among the rows you print.
- Each query gives every column its own output name with `AS`; the output of one query must not repeat a column name.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. A NULL comes back as `null`, which `print` writes as `NULL`.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I find rows in A that are not in B (anti-join)?](../69-anti-join-rows-in-a-not-in-b/page.md) (rank 69)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
