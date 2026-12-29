# How do I compute a rolling average?

Average over a window of rows: `avg(sales) OVER (ORDER BY day_no ROWS BETWEEN 2 PRECEDING AND CURRENT ROW)` is the mean of each row and the two rows before it.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('sales.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today. The Python example also shows the pandas-shaped `rolling(3).mean()`; the TypeScript package has no frame API, so both averages here are SQL.
- The window is the row and the two rows before it in the `ORDER BY`, so the first two rows average over fewer than three values: day 2's 15.0 is the mean of 10 and 20, as pandas' `rolling(3, min_periods=1)` gives. `ROWS` counts rows, not days, so a day missing from the data does not widen the window.
- The second query is NULL until the window is full, as pandas' `rolling(3)` is: `count(sales)` over the same window is the number of values the average read, and a `CASE` with no `ELSE` answers NULL where that is not 3.
- `avg` of an integer column is a `DOUBLE`, which a row gives as a `number`; `String` would write 15.0 as `15`, so the example writes it with `toFixed(1)`, and a null as `NULL`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- `PARTITION BY` in the `OVER` clause starts the window again for each group, as the running total of rank 48 does.
- Rows come back in no promised order unless the query sorts them, so both queries end in `ORDER BY`.

## Related

- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I compare each row with the previous row (lag, lead, change)?](../77-compare-row-previous-row/page.md) (rank 77)
- How do I group by month or week? (rank 80)
