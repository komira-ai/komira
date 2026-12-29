# How do I count rows per group?

Group by the key and count: `groupBy("region").len("orders")` gives one row per group, with the number of its rows.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- Order 6's empty `amount` field reads as NULL.
- `groupBy(key).len(name)` counts rows, and `groupBy(key).agg(len().alias(name))` is the same; `col("amount").count()` counts the values of `amount` that are not NULL, so order 6, which has no amount, counts in the first and not in the second.
- `groupBy` takes several keys, `groupBy(["region", "customer"])`, and gives one row per pair that occurs in the data; a pair that never occurs has no row.
- A `filter` on the counted frame, `filter(col("orders").gt(1))`, keeps the groups whose count passes a test, after they are counted, where a `filter` before `groupBy` filters the rows before.
- A grouped frame gives its rows in no promised order. Sort them with `sort`, by the count to rank the groups, and add the key to break ties, as `sort(["orders", "region"], [true, false])` does; `head(2)` after it keeps the biggest groups.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. `len` answers a 64-bit integer too.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
