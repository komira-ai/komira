# How do I count the rows of a table?

Select `len()` from the frame for the number of rows, and `col("score").count()` for the rows where that column is not NULL. For a result already in hand, its `Table`'s `numRows` is how many rows it holds.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `scanCsv` reads the file when the frame is collected, with `collect()`, on the default session. Item 3's empty `score` field reads as NULL.
- `len()` counts every row; `col("score").count()` skips the rows where `score` is NULL, so the two differ when a column has gaps: 5 and 4 here.
- A count with no `groupBy` is always one row. When no row passes the `filter`, that row holds 0, never NULL and never no row. Per group, `groupBy("region").agg(len())` gives a row per region.
- `numRows` counts the rows a `Table` already holds, so the frame reads them all into memory first. To count the rows of a file, let `len()` do it, which gives back one row.
- `len()` and `count()` answer a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. `numRows` is a `number`.
- Rows come back in no promised order unless the frame sorts them, so the grouped frame ends in `sort("region")`.

## Related

- [How do I look at the first rows, row count and columns of a dataset?](../5-look-at-first-rows-and-columns/page.md) (rank 5)
- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I get the distinct values of a column?](../63-get-distinct-values-column/page.md) (rank 63)
