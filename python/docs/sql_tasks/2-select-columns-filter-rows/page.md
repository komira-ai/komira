# How do I select columns and filter rows?

Name the columns in `SELECT` and the condition in `WHERE`: `SELECT order_id, customer, amount FROM read_csv('orders.csv') WHERE amount > 100`.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes the file and answers one column, `Count`, with the number of rows it wrote (5).
- The file is read in the query, with `read_csv('orders.csv')`.
- Every column the example selects is an integer or a string, so no `CAST` to text is needed.
- Combine conditions with `AND` and `OR`; `IN (...)` keeps rows whose value is in a list.
- A column not named in `SELECT` (here `region` and `amount` in the last query) can still be used in `WHERE`.
- Rows come back in no promised order unless the query sorts them, so each query ends in `ORDER BY order_id`.

## Related

- How do I filter rows where a value is in a list? (rank 29)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- [How do I filter rows where a text column contains a substring?](../41-filter-rows-text-column-contains-substring/page.md) (rank 41)
- How do I filter rows by a date range? (rank 83)
