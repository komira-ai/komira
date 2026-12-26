# How do I query a SQLite file with SQL?

Call `komira.read_sql_query(sql, "sqlite:///<file>")`: SQLite runs your SQL against the file and komira returns the result as a frame.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The connection string is `sqlite:///<path>` (a path relative to the directory the program runs in), `sqlite:////<absolute path>` or `sqlite://<path>`. komira opens the file read-only through its own SQLite library, so the program needs no driver and no SQLAlchemy engine. A path with a query parameter, a fragment, `:memory:` or a `file:` prefix is refused with `DATABASE_LOCATION_REFUSED`, and a connection object of another library (a `sqlite3.Connection`) is refused by name: pass the string.
- The SQL is SQLite's own and is run by SQLite on the file, in one read-only statement, so joins, `WHERE`, `ORDER BY`, `LIMIT`, window functions and `?` placeholders (`params=[...]`) work as SQLite defines them. komira never parses or changes the text.
- A column the query computes (an aggregate, an expression, a `CAST`) has no declared type and reads as bytes. Select the table's own columns, here `title`, `author` and `pages`, and compute on the frame.
- A query that is not one statement returning rows is `DATABASE_QUERY_NOT_ONE_RESULT`; a query SQLite refuses is `DATABASE_SERVER_ERROR`; a file locked by a writer is `DATABASE_BUSY`.
- komira's own SQL (`Session.sql`) does not read a SQLite file; this page answers the question with SQLite's SQL through the reader.
- The frame's later verbs run in komira, above the scan: filtering the frame does not change the query SQLite runs.

## Related

- [How do I load a database query result into a DataFrame?](../20-load-database-query-result-dataframe/page.md) (rank 20, partial)
- [How do I read a whole table from Postgres, MySQL or SQLite?](../86-read-whole-table-postgres-mysql-sqlite/page.md) (rank 86, partial)
- [How do I run SQL on a CSV or Parquet file (or a DataFrame)?](../37-run-sql-csv-parquet-file/page.md) (rank 37, works)
