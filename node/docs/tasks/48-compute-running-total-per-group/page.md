# How do I compute a running total per group?

Use `SUM(...) OVER (PARTITION BY group ORDER BY ... ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)` in the SQL text: each row gets the sum of its group's rows up to and including it.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- The Python example also takes the running total with the pandas-shaped `groupby(...).cumsum()`; the TypeScript package has no frame API, so the example does it in SQL.
- `PARTITION BY store` starts a new total for each store, and `ORDER BY` inside `OVER` sets the order the rows are added in. It does not sort the result: the query's own `ORDER BY` does.
- The frame `ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW` adds each row to the rows before it. Without `ROWS`, the default frame takes rows with equal `ORDER BY` values as one step, so both of south's day-2 rows get 45, the total through day 2.
- With `ROWS`, rows that tie in the window's `ORDER BY` are added in no promised order. Add a column that breaks the tie, as `ORDER BY day, amount` does, to fix each row's total.
- North's empty day-4 `amount` field reads as NULL, and `SUM` skips a NULL, so that row keeps the total through day 3, 60. The pandas-shaped `cumsum()` of the Python page leaves a missing value missing instead.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column of the CSV, and a `SUM` window over it, is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.

## Related

- How do I get the top N rows per group? (rank 47)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
- [How do I compute each row's percent of its group total?](../50-percent-of-group-total/page.md) (rank 50)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
