# How do I compute each row's percent of its group total?

Divide by a window `SUM(...) OVER (PARTITION BY group)` in the same `SELECT` of the SQL text: it puts the group's total beside every row. Round to decimals in TypeScript, with `toFixed`, when printing.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also divides by the pandas-shaped `groupby(...).transform("sum")`; the TypeScript package has no frame API, so the example does it in SQL.
- Each row stays: the window puts the group total beside every row, unlike `GROUP BY`, which collapses the rows. A window function can sit inside any `SELECT` expression, as in `amount * 100.0 / SUM(amount) OVER (PARTITION BY region)`.
- `OVER ()`, with no partition, is the total of every row: the last query gives each row's percent of all sales.
- The query keeps the percent's decimals, and the example rounds it when printing: a `DOUBLE` column gives a `number`, and `toFixed(1)` writes it with one decimal. `String` would write `60` where the Python example prints `60.0`, and `16.666666666666668` for Cy.
- `round()` with one argument gives a whole percent as a `DOUBLE`, which `CAST(... AS BIGINT)` makes a 64-bit integer: a row gives it as a `bigint`, and `String` writes it without the `n`.
- Rows come back in no promised order unless the query sorts them, so every query ends in `ORDER BY`.

## Related

- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
