# How do I group by a column and sum another column?

Group by the column and sum the other: `orders.groupBy("region").agg(col("amount").sum().alias("total")).sort("region")`.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv("orders.csv")`, and the frame is run by `collect()`.
- `groupBy` promises no row order, so both frames end in `sort("region")`, which leaves no ties because each region is one row.
- `String` writes a double without a trailing `.0`, so the region total 200.0 prints as `200`; 165.75 and 230.5 print as they are. Python prints the same double as `200.0`.
- `len()` counts the rows of a group and is a 64-bit integer, which a row gives as a `bigint`; `String` writes it without the `n`. `sum` and `max` of the float column `amount` are doubles.
- `agg` takes any number of expressions, each named with `alias`, so one pass gives several aggregates.

## Related

- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25)
- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
