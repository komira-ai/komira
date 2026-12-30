# How do I select or drop columns?

Name the columns you want in `select("order_id", "customer", "amount")`, in the order you want them. To drop columns and keep the rest, select every column but the ones to drop.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv('orders.csv')`; its first line is the header.
- `head(0)` keeps the frame's columns and no row, so `print` writes the file's column names alone.
- `select` takes names, `col(...)` expressions or an array of them, and gives the columns in the order written. A name the frame lacks makes `collect()` reject, and a name written twice is refused when `select` is called.
- The lazy frame has no drop verb and no column-pattern selection: `col("*")` and `col("^...$")` are refused by name. The example reads the column names from the schema of the `head(0)` result, filters them in TypeScript and selects the rest, which keeps the file's order.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- A frame has no promised row order unless it is sorted, so every frame that has rows ends in `sort("order_id")`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I add a new column computed from other columns?](../3-add-computed-column/page.md) (rank 3)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I reorder columns?](../66-reorder-columns/page.md) (rank 66)
