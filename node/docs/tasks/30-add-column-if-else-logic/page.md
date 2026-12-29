# How do I add a column with if/else (case when) logic?

Use `when(condition).then(value).otherwise(value)` in a `select` or `withColumns`, and name the new column with `alias`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv('orders.csv')`. The empty amount of order 5 is read as null, which the example prints as `NULL`.
- `when(...).then(...)` tries its branches in order, each further one added with `.when(...).then(...)`, and takes the first that holds; a row no branch holds for gets the `otherwise` value, or null if there is no `otherwise`.
- A comparison with null is not true, so a missing amount falls through to the next branch. The first frame catches it with `when(col("amount").isNull())`; the second has no such branch, so order 5 gets `small`.
- A string operand of a frame call is a column name, so the text values are written `lit("large")`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the frame sorts them, so each frame ends in `sort("order_id")`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- [How do I filter rows where a value is in a list?](../29-filter-rows-value-list/page.md) (rank 29)
