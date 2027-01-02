# How do I rank rows within a group?

Use `RANK()`, `DENSE_RANK()` or `ROW_NUMBER()` with `OVER (PARTITION BY group ORDER BY ...)`: each row gets its place within its group.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'sales.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (5).
- `RANK` gives tied rows the same rank and skips the ranks after them (1, 1, 3); `DENSE_RANK` does not skip (1, 1, 2); `ROW_NUMBER` gives every row its own number. Rows that tie in the window's `ORDER BY` get their row numbers in no promised order, so add a tie-breaker to it, as `ORDER BY amount DESC, rep` does.
- `ORDER BY amount DESC` inside `OVER` ranks the largest value first. It does not sort the result: the query's own `ORDER BY` does.
- Without `PARTITION BY`, the window is every row, and the rank is over the whole table: `di` is third overall but first in `south`.
- A window function cannot sit in `WHERE`, which runs before it. To keep only some ranks, compute the rank in a subquery and filter it in the outer `WHERE`, as the third query does: rank 1 keeps both north reps, since they tie.
- A named window (`OVER w` with a `WINDOW` clause) is refused: write the window inline in each `OVER (...)`.
- The ranks are integers.

## Related

- How do I get the top N rows per group? (rank 47)
- [How do I compute a running total per group?](../48-compute-running-total-per-group/page.md) (rank 48)
- [How do I compute each row's percent of its group total?](../50-percent-of-group-total/page.md) (rank 50)
- [How do I sort rows by one or more columns?](../8-sort-rows-by-columns/page.md) (rank 8)
