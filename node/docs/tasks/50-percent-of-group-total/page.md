# How do I compute each row's percent of its group total?

Divide by a window sum, `col("amount").sum().over("region")`, in the same `select`: it puts the group's total beside every row. Round to decimals in TypeScript, with `toFixed`, when printing.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv("sales.csv")`, and the frame is run by `collect()`.
- The Python example also divides by the pandas-shaped `groupby(...).transform("sum")`; the TypeScript package has the polars-shaped `over` instead.
- Each row stays: `over("region")` puts the group total beside every row, unlike `groupBy`, which collapses the rows. A window can sit inside any expression, as in `col("amount").cast(DataType.Float64).mul(100).div(total)`. `div` of two integers truncates toward zero, as polars divides, so the amount is made a `Float64` before the division.
- A sum with no `over`, beside a row's values, is the total of every row: the last frame gives each row's percent of all sales.
- The frame keeps the percent's decimals, and the example rounds it when printing: a `Float64` column gives a `number`, and `toFixed(1)` writes it with one decimal. `String` would write `60` where the Python example prints `60.0`, and `16.666666666666668` for Cy.
- `round(0)` gives a whole percent as a `Float64`, which `cast(DataType.Int64)` makes a 64-bit integer: a row gives it as a `bigint`, and `String` writes it without the `n`.
- Rows come back in no promised order unless the frame is sorted, so every frame ends in `sort`.

## Related

- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
