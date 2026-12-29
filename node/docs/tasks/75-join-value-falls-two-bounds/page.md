# How do I join where a value falls between two bounds?

Join the two frames with `{ how: "cross" }` and `filter` for the range: `col("reading").gtEq(col("lo")).and(col("reading").ltEq(col("hi")))` keeps each reading with the band whose bounds contain its value.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The two comparisons keep both ends, so reading 19 matches the `mid` band (10 to 19). Use `lt` for the upper bound to exclude it, as the second frame does.
- A reading that falls in no band (id 5) has no match, so the filter drops it. If bands overlap, a reading matches every band that contains it and appears once for each.
- A cross join pairs every reading with every band before the filter, so it compares each pair: fine for a small lookup table such as bands, slow when both sides are large.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.

## Related

- [How do I cross join two tables?](../71-cross-join-two-tables/page.md) (rank 71)
- How do I match each row to the nearest earlier timestamp (as-of join)? (rank 72, gap; no page yet)
- [How do I join on multiple columns?](../73-join-multiple-columns/page.md) (rank 73)
- [How do I join many tables in one query?](../74-join-many-tables-query/page.md) (rank 74)
