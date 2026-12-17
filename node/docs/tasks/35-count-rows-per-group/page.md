# How do I count rows per group?

Write `count(*)` with `GROUP BY` the key: one row per group, with the number of its rows.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. Order 6's empty `amount` field reads as NULL.
- The Python example also counts with the pandas-shaped `groupby(...).size()` and the polars-shaped `group_by(...).len()`; the TypeScript package has no frame API, so the example counts in SQL.
- `count(*)` counts rows; `count(amount)` counts the values of `amount` that are not NULL, so order 6, which has no amount, counts in the first and not in the second.
- `GROUP BY` takes several keys, `GROUP BY region, customer`, and gives one row per pair that occurs in the data; a pair that never occurs has no row.
- `HAVING` filters the groups after they are counted, where `WHERE` filters the rows before.
- A grouped query gives its rows in no promised order. Sort them with `ORDER BY`, by the count to rank the groups, and add the key to break ties, as `ORDER BY orders DESC, region` does; `LIMIT` after it keeps the biggest groups.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. `count` answers a 64-bit integer too.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
