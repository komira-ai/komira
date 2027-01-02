# How do I compare each row with the previous row (lag, lead, change)?

`lag(sales) OVER (ORDER BY t)` reads the previous row's value and `lead(sales) OVER (ORDER BY t)` the next one's, so `sales - lag(sales) OVER (ORDER BY t)` is the change from the previous row.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (4).
- `lag(x)` is the value of `x` one row back in the window's order, and `lead(x)` one row ahead. The first row has no previous row and the last no next one, so they read NULL there, and so does the change.
- A window function can sit inside an expression: `sales - lag(sales) OVER (ORDER BY t)` is the change in one `SELECT` item. Add `PARTITION BY k` to the `OVER` clause to compare within each group, so the first row of every group has no previous row.
- The second query takes the lag once, in a subquery, and the outer query names it `prev`. `(sales - prev) * 100.0 / prev` is a `DOUBLE`, the change as a percent of the previous value; `round` and the cast to `BIGINT` make it a whole percent (-30.8 is -31), and NULL stays NULL.
- The `CASE` writes the direction as a word. A `CASE` over text needs its `ELSE` today (one with no `ELSE` is refused by name), so `same` is the `ELSE`, and the first row, whose `prev` is NULL, has its own `WHEN`.
- Every value the example prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so both queries end in `ORDER BY`.

## Related

- [How do I compute a rolling average?](../76-compute-rolling-average/page.md) (rank 76)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I add days to a date or take the difference between dates?](../79-add-days-date-take-difference-dates/page.md) (rank 79)
