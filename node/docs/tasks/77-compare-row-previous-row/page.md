# How do I compare each row with the previous row (lag, lead, change)?

`col("sales").shift(1).over({ orderBy: "t" })` reads the previous row's value and `shift(-1)` the next one's, so `col("sales").sub(prev)` is the change from the previous row.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv("sales.csv")`, where the Python example reads it with `read_csv`. The Python example also shows the pandas-shaped `shift`, `diff` and `pct_change`.
- `shift(1)` is the value one row back in the window's order, and `shift(-1)` one row ahead. The first row has no previous row and the last no next one, so they read NULL there, and so does the change. `diff()` is the value less its `shift(1)`.
- Add `partitionBy` to the `over` options to compare within each group, so the first row of every group has no previous row.
- The `prev` column is made once by `withColumns` and read by the next one. `sub(prev).cast(DataType.Float64).mul(100).div(prev)` is the change as a percent of the previous value; `round(0)` and the cast to `Int64` make it a whole percent (-30.8 is -31), and NULL stays NULL.
- `when(...).then(...).otherwise(...)` writes the direction as a word: the first row, whose `prev` is NULL, has its own `when`, and a text branch is `lit("up")`, as a string operand alone is a column name.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.
- Rows come back in no promised order unless the frame sorts them, so both frames end in `sort("t")`.

## Related

- [How do I compute a rolling average?](../76-compute-rolling-average/page.md) (rank 76)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
