# How do I concatenate (stack) tables with the same columns?

Use `UNION ALL`: it puts the rows of one `SELECT` after the rows of the other.

The statements are [example.sql](example.sql), and [expected_output.txt](expected_output.txt) is what the SQL shell, `komira-sql` ([src/sql_shell](../../../../src/sql_shell/README.md#the-program)), prints for them: komira's tests run them with it and hold its output to that file, byte for byte.

To run the statements:

1. Save [example.sql](example.sql) in an empty folder.
2. In that folder, run `komira-sql -f example.sql`.

## Notes

- The input files are made in the example itself: each `COPY (<query of literal rows>) TO '<file>' (FORMAT csv, HEADER true)` writes one file and answers one column, `Count`, with the number of rows it wrote (2 each).
- `UNION ALL` keeps every row; `UNION` (the same as `UNION DISTINCT`) drops the rows that repeat, as the two counts show: 4 rows with `UNION ALL` and 2 with `UNION` when a file is stacked on itself. `INTERSECT` and `EXCEPT` work too; `INTERSECT ALL` and `EXCEPT ALL` are refused by name.
- The columns of a set operation match by position, not by name, so put the column list in the same order in every `SELECT`. DuckDB's `UNION ALL BY NAME` is not supported today.
- A literal beside the columns, such as `'jan' AS month`, tags each row with the table it came from; the later `SELECT`s of the chain need only the literal, since the column names come from the first.
- A missing value is written `NULLIF(0, 0)`, an integer NULL, which `COPY` writes as an empty field and `read_csv` reads back as NULL; the stack keeps it and the example prints it as `NULL`.
- `ORDER BY` after the last `SELECT` sorts the whole stack. Rows come back in no promised order unless the query sorts them, so every query that returns more than one row ends in `ORDER BY`.
- Every value the example prints is an integer or a string.

## Related

- [How do I read many files matching a pattern into one table?](../19-read-many-files-matching-pattern-table/page.md) (rank 19)
- [How do I remove duplicate rows?](../13-remove-duplicate-rows/page.md) (rank 13)
- [How do I rename columns?](../16-rename-columns/page.md) (rank 16)
- [How do I join two tables on a key?](../10-join-two-tables-on-key/page.md) (rank 10)
