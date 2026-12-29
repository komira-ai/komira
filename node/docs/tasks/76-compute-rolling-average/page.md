# How do I compute a rolling average?

Call `col("sales").rollingMean({ windowSize: 3 })` on a sorted frame: it is the mean of each row and the two rows before it, in the frame's order.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv('sales.csv')`, which reads it when `collect()` runs. The Python example also shows the pandas-shaped `rolling(3).mean()`; here both averages are the frame's `rollingMean`.
- The window is the row and the two rows before it in the sorted order (`sort("day_no")`), so with `minPeriods: 1` the first two rows average over fewer than three values: day 2's 15.0 is the mean of 10 and 20, as pandas' `rolling(3, min_periods=1)` gives. The window counts rows, not days, so a day missing from the data does not widen the window.
- The second query leaves `minPeriods` out, so the average is null until the window holds three values, as pandas' `rolling(3)` is. `weights` and `center: true` are refused by name.
- The mean of an integer column is a `Float64`, which a row gives as a `number`; `String` would write 15.0 as `15`, so the example writes it with `toFixed(1)`, and a null as `NULL`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- `over("group")` on the expression, or `over({ partitionBy, orderBy })`, starts the window again for each group, as the running total of rank 48 does.

## Related

- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I compare each row with the previous row (lag, lead, change)?](../77-compare-row-previous-row/page.md) (rank 77)
- How do I group by month or week? (rank 80)
