# How do I filter rows where a value is in a list?

Use `WHERE region IN ('east', 'north')`; `NOT IN` keeps the other rows.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes the file and answers one column, `Count`, with the number of rows it wrote (6).
- The file is read in the query, with `read_csv('orders.csv')`.
- `IN (...)` keeps the rows whose value equals one of the list; `NOT IN (...)` keeps the others. The list holds values of the column's type: strings for `region`, integers for `order_id`.
- The list can be a query that returns one column, `IN (SELECT customer FROM ...)`: the last query keeps every order of a customer who has an order in the east.
- Every value the example prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY order_id`.

## Related

- [How do I select columns and filter rows?](../2-select-columns-filter-rows/page.md) (rank 2)
- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41)
- How do I filter rows by a date range? (rank 83)
