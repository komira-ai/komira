# How do I join on multiple columns?

Pass every key to `join`: `sales.join(prices, { on: ["region", "product"] })`, or `leftOn` and `rightOn` when the keys are spelled differently on the two sides.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `scanCsv` reads each file when the frame is collected, with `collect()`, on the default session.
- A row joins only when every key matches: west pear has no price and north apple has no sale, so the inner join leaves both out. With `how: "left"` the left join keeps west pear, with a NULL price.
- Joining on one key of two pairs rows that differ in the other: on `product` alone, each apple sale meets all three apple prices, 8 rows where the right answer has 3. The right frame's `region` is then named `region_right`.
- With `on`, the join keeps one copy of each key, so `select("region", "product", ...)` needs no prefix. A right column whose name the output already has gets the suffix `_right`.
- A NULL key matches nothing in the join.
- Rows come back in no promised order unless the frame sorts them, so every frame that lists rows ends in `sort`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. A NULL comes back as `null`, which `print` writes as `NULL`.

## Related

- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
- [How do I left join and keep unmatched rows?](../36-left-join-keep-unmatched-rows/page.md) (rank 36)
- [How do I cross join two tables?](../71-cross-join-two-tables/page.md) (rank 71)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
- [How do I join where a value falls between two bounds?](../75-join-value-falls-two-bounds/page.md) (rank 75)
