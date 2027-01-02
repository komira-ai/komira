# How do I rename columns?

Give a column a new name with `AS` in `SELECT`.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input file is made in the example itself: `COPY (<query of literal rows>) TO 'orders.csv' (FORMAT csv, HEADER true)` writes it and answers one column, `Count`, with the number of rows it wrote (3).
- The file is read in the query, with `read_csv('orders.csv')`.
- `expr AS name` names a column of the result, whether it is a column of the file or a computed value, and `ORDER BY` can use the new name.
- `(SELECT ...) d (x, y)` gives the columns of a subquery new names by position.
- `SELECT * RENAME (...)` is refused by name, with the advice to select the columns and rename with `AS`; the column list of a table alias (`FROM t AS x(a, b)`) and `ALTER TABLE ... RENAME COLUMN` are not supported today.
- An alias is a plain name: a double-quoted identifier such as `AS "Total Amount"` is refused (komira-ai/komira#2382).
- Every column the example prints is an integer or a string.
- Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.

## Related

- [How do I change a column's data type?](../12-change-column-data-type/page.md) (rank 12)
- [How do I apply a function to every value in a column?](../17-apply-function-value-column/page.md) (rank 17)
- [How do I select or drop columns?](../34-select-drop-columns/page.md) (rank 34)
- How do I lowercase, trim and replace text in a column? (rank 42)
