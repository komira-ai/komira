# How do I join many tables in one query?

Add one `join` per extra table, each on a key of a frame already in the chain: `scanCsv("orders.csv").join(scanCsv("customers.csv"), { on: "customer_id" }).join(...)`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV files are read with `scanCsv('<file>')`, one frame each.
- Every `join` after the first names a key that the frame so far has, so the tables can form a chain (orders, customers, regions) or a star (orders with customers and products). With `on`, the key has the same name on both sides and the output keeps one column of it; `leftOn` and `rightOn` name keys that differ. A column of the right frame whose name the output already has is named with `suffix` (`_right`). The columns of the example share no name but its keys, so the `select` names each column plainly.
- The joined rows are one frame for the rest of the program: the second query groups them and sums `qty`. The example keeps the joins in one variable, `joined`, and both queries add to it.
- A join is an inner join by default: a row stays only when its key finds a match in the next frame, and a null key matches nothing. To keep the rows with no match, pass `how: "left"` for that frame.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV, and `sum` of one, is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- A join promises no row order, so both frames end in `sort`.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I cross join two tables?](../71-cross-join-two-tables/page.md) (rank 71)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
