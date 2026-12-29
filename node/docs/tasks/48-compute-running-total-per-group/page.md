# How do I compute a running total per group?

Use `col("amount").cumSum().over({ partitionBy: "store", orderBy: ["day", "amount"] })`: each row gets the sum of its group's rows up to and including it.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv("sales.csv")`, where the Python example reads it with `read_csv`. The Python example takes the running total with the pandas-shaped `groupby(...).cumsum()`.
- `partitionBy: "store"` starts a new total for each store, and `orderBy` inside `over` sets the order the rows are added in. It does not sort the result: the frame's own `sort` does.
- `cumSum` adds each row to the rows before it. Rows that tie in the window's `orderBy` are added in no promised order. Add a column that breaks the tie, as `["day", "amount"]` does, to fix each row's total.
- For the total through a day, where rows with equal days are one step, the example takes the largest running total of the rows of each store and day: `col("running").max().over("store", "day")`. Both of south's day-2 rows get 45.
- North's empty day-4 `amount` field reads as NULL, and `cumSum` leaves a NULL as NULL, so the example turns it into 0 first with `fillNull(0)`. That row keeps the total through day 3, 60. The pandas-shaped `cumsum()` of the Python page leaves a missing value missing instead.
- `toArrow()` gives an `apache-arrow` `Table`. An integer column is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`.

## Related

- How do I get the top N rows per group? (rank 47)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
- [How do I compute each row's percent of its group total?](../50-percent-of-group-total/page.md) (rank 50)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
