# How do I add a column with if/else (case when) logic?

Use `CASE WHEN ... THEN ... ELSE ... END` in the `SELECT` list, and name the new column with `AS`.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes the file and answers one column, `Count`, with the number of rows it wrote (5). `NULLIF(0, 0)` is an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL; a bare `NULL` in a query of literal rows is refused today.
- `CASE` tries its `WHEN` branches in order and takes the first that holds; a row no branch holds for gets the `ELSE` value, or NULL if there is no `ELSE`.
- A comparison with NULL is not true, so a missing amount falls through to the next branch. The first query catches it with `WHEN amount IS NULL`; the second has no such branch, so order 5 gets `small` from `ELSE`.
- Every value the example prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY order_id`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I find and fill missing values?](../6-find-fill-missing-values/page.md) (rank 6)
- [How do I filter rows where a value is in a list?](../29-filter-rows-value-list/page.md) (rank 29)
