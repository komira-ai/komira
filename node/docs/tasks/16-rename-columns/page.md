# How do I rename columns?

Give a column a new name with `col("order_id").alias("id")` in `select(...)` on a lazy frame from `scanCsv`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- `scanCsv("orders.csv")` reads the file when the frame is collected; the first line names the columns.
- `col(name).alias(newName)` names a column of the result, whether it is a column of the file or a computed value such as `col("amount").mul(2)`. A column given by its name alone, as `"order_id"` in the second query, keeps its name.
- `select` returns only the columns it lists, so renaming some columns of a frame means listing all the columns you want to keep. `sort` can use the new name, because it runs after the `select`.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the frame sorts them, so every frame that returns more than one row ends in `sort`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I apply a function to every value in a column?](../17-apply-function-value-column/page.md) (rank 17)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- How do I lowercase, trim and replace text in a column? (rank 42)
