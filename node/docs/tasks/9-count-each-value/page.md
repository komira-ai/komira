# How do I count how many times each value appears?

Group by the column and count the rows: `visits.groupBy("city").agg(len().alias("n"))` gives one row per value with its count.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv("visits.csv")`, and the frame is run by `collect()`.
- No `groupBy` promises a row order, so the frame sorts. Rows with the same count have no promised order among themselves, so the city is a second sort key, as the example does with `sort(["n", "city"], { descending: [true, false] })`: Pune and Rome both appear once.
- `len()` counts every row, and `col("city").nUnique()` the distinct values, as the second frame shows. `col("city").count()` counts the rows where `city` is not null.
- `groupBy` counts null as a value of its own, so a row with no city appears as one group with a `NULL` city.
- `toArrow()` gives an `apache-arrow` `Table`. `len()` is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`, so 3 prints as `3`, as in Python. A float such as 7.0 would print as `7` here, where Python prints `7.0`; this example prints none.
- The Python example also counts with the pandas-shaped `groupby(...).size()`; the TypeScript package has no counterpart of it. `groupBy(...).len()` is the polars-shaped form of the same count.

## Related

- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- How do I remove duplicate rows? (rank 13)
- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25)
