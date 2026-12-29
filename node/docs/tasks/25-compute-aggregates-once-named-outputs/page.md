# How do I compute several aggregates at once with named outputs?

List the aggregates in one `SELECT` and name each with `AS`; add `GROUP BY` for one row per group.

The whole program is [example.ts](example.ts), and what it prints is [expected_output.txt](expected_output.txt): every change to komira runs the program and compares its output with that file byte for byte.

## Notes

- It needs Node.js 22.18 or later, which runs a `.ts` file as it is written (`node example.ts`), and the package `@komira-ai/komira` with its peer `apache-arrow`.
- The CSV file is read in the query, with `read_csv('orders.csv')`, where the Python example registers it with `register_csv`: the package's `registerCsv` checks its arguments and then rejects with `UnsupportedOperation` today.
- `count(*)`, `sum`, `min`, `max`, `avg` and `count(DISTINCT ...)` can sit side by side in one `SELECT`, each named by its `AS`, and each name is a column of the `Table` `toArrow()` gives; with `GROUP BY`, the key columns come first and there is one row per group.
- `count`, `min` and `max` of an integer column are 64-bit integers, which a row gives as a `bigint`; `String` writes it without the `n`. `sum` is a `DECIMAL(38, 0)`, and `String` writes its value as its digits. A cast around an aggregate, `CAST(sum(x) AS BIGINT)`, is refused by name today.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- How do I count rows per group? (rank 35)
