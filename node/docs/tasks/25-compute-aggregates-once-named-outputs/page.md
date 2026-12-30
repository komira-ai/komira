# How do I compute several aggregates at once with named outputs?

List the aggregates in one `select(...)` and name each with `.alias(...)`, as in `col("amount").sum().alias("revenue")`; use `groupBy(...).agg(...)` with the same expressions for one row per group.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read with `scanCsv('orders.csv')`, which reads it when `collect()` runs.
- `len()`, `sum()`, `min()`, `max()`, `mean()` and `nUnique()` can sit side by side in one `select`, each named by its `alias`, and each name is a column of the `Table` `toArrow()` gives; with `groupBy(...).agg(...)`, the key columns come first and there is one row per group.
- `len()`, `min()` and `max()` of an integer column are 64-bit integers, which a row gives as a `bigint`; `String` writes it without the `n`. `sum()` of an integer column is a 64-bit integer too.
- A group comes out in no promised order, so the grouped query ends in `sort("region")`.

## Related

- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- How do I count rows per group? (rank 35)
