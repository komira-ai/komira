# How do I find rows in A that are not in B (anti-join)?

Keep the rows of A with no match in B: `a.join(b, { leftOn: "k", rightOn: "k", how: "anti" })` on lazy frames.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `scanCsv("<file>")` reads each file when a frame is collected.
- The Python example also shows the pandas-shaped `~isin`; the TypeScript example writes the anti join with `join(..., { how: "anti" })`, the form of the polars-shaped `join(how="anti")`.
- An anti join returns only A's columns, and a row of A once however many rows of B match it: Ana has two orders and is in no result.
- An anti join, and a left join followed by `filter(col("order_id").isNull())`, give the same rows. The left join tests a column of B that is never null where a row matched, and the test goes in `filter`, after the join.
- `isIn(list).not()` is a different test, and the list is an array of values, at most 64, so the example collects the orders' `customer_id` first. In SQL, `x NOT IN (a list that holds a NULL)` is never true, so a list with a NULL finds no row; the example's `notIn` says that rule in a line, returning `lit(false)` for a list with a `null`, because `isIn` itself does not follow it. Leave the nulls out of the list, as the fifth frame does, or use the anti join, which a null in B never empties.
- A null key matches nothing, so a row of A whose key is null is kept by the anti join: order 14, whose empty `customer_id` field reads as null, is among the orders whose customer is not listed.
- An anti join has a direction: the customers with no order (Bo and Di) are not the orders with no customer (13 and 14).
- Rows come back in no promised order unless the frame sorts them, so every frame ends in `sort`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. A null comes back as `null`, which `print` writes as `NULL`.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I compare two datasets and show the differences?](../70-compare-two-datasets-show-differences/page.md) (rank 70)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
