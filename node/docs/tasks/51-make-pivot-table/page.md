# How do I make a pivot table?

Make one conditional aggregate per new column in a `groupBy(...).agg(...)`: `when(col("product").eq(lit("pen"))).then(col("amount")).otherwise(null).sum()` is the pen column, one row per region. The frame has no pivot verb.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv('sales.csv')`.
- `otherwise(null)` is null on the rows the `when` does not match, so a count over only such rows is 0. A sum over no value is 0 in the frame, where SQL's is NULL, so the first table takes the sum only where the count is above 0 and is null elsewhere (`north` has no `pen`). With `otherwise(0)` the same pair sums to 0.
- `groupBy("region")` makes one row for each region, and `agg` gives each new column its own aggregate. A product that is not listed adds no column, and its rows still form their group: `south`, which sells only caps, has a row of nulls (or zeros).
- The new columns are the ones the program writes, each named by `alias`; the values are not found in the data, so a new product needs a new line.
- `sum` of an integer column is a 64-bit integer, and so is `count`, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the frame sorts them, so every frame ends in `sort("region")`.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I melt (unpivot) wide data to long?](../52-melt-wide-data-long/page.md) (rank 52)
- [How do I reshape long data to wide?](../53-reshape-long-data-wide/page.md) (rank 53)
