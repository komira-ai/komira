# How do I compute a running total per group?

Use `SUM(...) OVER (PARTITION BY group ORDER BY ... ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)`: each row gets the sum of its group's rows up to and including it.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (7). North's day 4 amount is `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL.
- `PARTITION BY store` starts a new total for each store, and `ORDER BY` inside `OVER` sets the order the rows are added in. It does not sort the result: the query's own `ORDER BY` does.
- The frame `ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW` adds each row to the rows before it. Without `ROWS`, the default frame takes rows with equal `ORDER BY` values as one step, so both of south's day-2 rows get 45, the total through day 2.
- With `ROWS`, rows that tie in the window's `ORDER BY` are added in no promised order. Add a column that breaks the tie, as `ORDER BY day, amount` does, to fix each row's total.
- `SUM` skips a NULL, so north's day 4 keeps the total through day 3, 60. The pandas-shaped `cumsum()` of the Python page leaves a missing value missing instead.
- A `SUM` window over an integer column is an integer.

## Related

- How do I get the top N rows per group? (rank 47)
- [How do I rank rows within a group?](../49-rank-rows-within-group/page.md) (rank 49)
- [How do I compute each row's percent of its group total?](../50-percent-of-group-total/page.md) (rank 50)
- [How do I count rows per group?](../35-count-rows-per-group/page.md) (rank 35)
