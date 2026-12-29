# How do I add a new column computed from other columns?

Write the arithmetic as an expression with an alias: `orders.withColumns(col("qty").add(col("spare")).alias("stock"))` returns the new column beside the others.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv("orders.csv")`, and the frame is run by `collect()`.
- A computed column is any expression given to `select` or `withColumns`; `alias` names it. `select` keeps only the columns it lists, while `withColumns` keeps the frame's columns and adds the new ones, so the second query adds `stock` with one `withColumns` and reads it in the next.
- `String()` writes a value as JavaScript does, which differs from Python for a float: `24.0` prints as `24` and `3.0` as `3`, while `21.75` and `1.5` print as they are. The Python output shows `24.0` and `3.0`.
- An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. `div` of two integers truncates toward zero, as polars divides, so the example casts the sum to `Float64` before it divides by 2 and ink's half is 1.5.
- The pandas-shaped `assign` of the Python page has no TypeScript form; `withColumns` is the form shown here.
- Rows come back in no promised order unless the frame is sorted, so every frame ends in `sort("item")`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- How do I add a column with if/else (case when) logic? (rank 30)
- How do I change a column's data type? (rank 12)
- How do I apply a function to every value in a column? (rank 17)
