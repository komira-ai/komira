# How do I group by a column and sum another column?

Use `GROUP BY` on the column and `sum()` on the other: `SELECT region, sum(amount) FROM read_csv('orders.csv') GROUP BY region ORDER BY region`.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (5).
- The CSV file is read in the query, with `read_csv('orders.csv')`.
- `GROUP BY` promises no row order, so the queries end in `ORDER BY region`, which leaves no ties because each region is one row.
- A `sum()` of an integer column is a `DECIMAL(38, 0)` (DuckDB's is a 128-bit integer, which Arrow has no type for), and the example prints it as its digits. `count(*)` and `max()` of an integer column are integers.
- Every value the example prints is an integer or a string. A float would print as `7.0`, and `CAST(<float> AS VARCHAR)` is refused by name today, so the example's numbers are whole.
- A `NULL` in the key column forms a group of its own, and `sum()` skips `NULL` values.

## Related

- [How do I count how many times each value appears?](../9-count-each-value/page.md) (rank 9)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
- [How do I compute several aggregates at once with named outputs?](../25-compute-aggregates-once-named-outputs/page.md) (rank 25)
- [How do I compute summary statistics of a column?](../24-compute-summary-statistics-column/page.md) (rank 24)
