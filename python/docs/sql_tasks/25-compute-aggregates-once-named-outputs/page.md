# How do I compute several aggregates at once with named outputs?

List the aggregates in one `SELECT` and name each with `AS`; add `GROUP BY` for one row per group.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- `count(*)`, `sum`, `min`, `max`, `avg` and `count(DISTINCT ...)` can sit side by side in one `SELECT`, each named by its `AS`; with `GROUP BY`, the key columns come first and there is one row per group.
- `sum` of an integer column is a `DECIMAL(38, 0)` (DuckDB's is a 128-bit integer, which Arrow has no type for), and the example prints its digits. A cast around an aggregate, `CAST(sum(x) AS BIGINT)`, is refused by name today.
- Every value the example prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
- [How do I group by a column and sum another column?](../4-group-by-column-and-sum/page.md) (rank 4)
- How do I count rows per group? (rank 35)
