# How do I copy a table from one database to another?

Read the table with `komira.read_sql_table` (SQLite or Postgres), take the rows as Arrow, and insert them with the target database's own driver (komira writes a SQLite table itself with `to_sql`, rank 21).

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The connection string is `sqlite:///<path>` (a path relative to the directory the program runs in), `sqlite:////<absolute path>` or `sqlite://<path>`. komira opens the file read-only through its own SQLite library, so the program needs no driver and no SQLAlchemy engine. A path with a query parameter, a fragment, `:memory:` or a `file:` prefix is refused with `DATABASE_LOCATION_REFUSED`, and a connection object of another library (a `sqlite3.Connection`) is refused by name: pass the string.
- The read half is komira's: `read_sql_table` returns the table as a frame, and `materialize().to_arrow().to_pylist()` gives a list of dicts that the driver binds to named parameters. The write half goes through the driver (`sqlite3` ships with Python) here; komira writes a SQLite table itself with `df.to_sql` (rank 21), and Postgres and MySQL writes are tracked by komira-ai/komira#2335.
- The target table is created by the driver, so its column types are the ones the program declares. NULL is `None` on both sides.
- The source is read in one statement, so the copy is the table at one moment. The program reads the copy back with komira and compares it with the rows it read, as the check that the copy is whole.
- SQLite, Postgres and MySQL are read: `komira.read_sql_table("orders", "postgresql://<user>:<password>@<host>/<database>")` returns a Postgres table as a frame, with the password sealed as a credential and never in the plan ([rank 86](../86-read-whole-table-postgres-mysql-sqlite/page.md)). A `mysql://<user>:<password>@<host>/<database>` string reads a MySQL table the same way. The example above copies from SQLite because the check has no Postgres or MySQL server; the target half is the same.
- The whole table is held in memory between the read and the insert. A table larger than memory is read in batches with `materialize().to_reader()` and inserted batch by batch.

## Related

- [How do I read a whole table from Postgres, MySQL or SQLite?](../86-read-whole-table-postgres-mysql-sqlite/page.md) (rank 86, partial)
- [How do I read a JSON file and write the records to a database?](../22-read-json-file-write-records-database/page.md) (rank 22, partial)
- [How do I write a DataFrame to a database table?](../21-write-dataframe-database-table/page.md) (rank 21, partial)
- [How do I append rows to an existing database table?](../88-append-rows-existing-database-table/page.md) (rank 88, partial)
