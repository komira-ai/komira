# How do I append rows to an existing database table?

Call `df.to_sql("table", "sqlite:///<file>", if_exists="append")`: komira adds the frame's rows to the table in one transaction, and returns the number of rows added.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The connection string is `sqlite:///<path>` (a path relative to the directory the program runs in), `sqlite:////<absolute path>` or `sqlite://<path>`: the same string the readers take. komira writes the file through its own SQLite library, so the program needs no driver and no SQLAlchemy engine. A connection object of another library (a `sqlite3.Connection`) is refused by name: pass the string.
- One call is one transaction: `to_sql` returns the number of rows written only after the commit, and a failed write leaves the table as it was and removes a file it created. Here the second write holds a row the table refuses (id 4 is taken), so the row after it is not added either: the table keeps its four rows and the error is `DatabaseError` with `DATABASE_CONSTRAINT_VIOLATED`. The message names the table, the kind of constraint and the row's number in the write, never a value.
- The frame's columns are matched to the table's by name, so their order does not matter. A frame column the table lacks, or a `NOT NULL` column without a default that the frame does not give, is `DATABASE_COLUMN_MISMATCH`, named in the message, and nothing is written. A table that does not exist is created, as `"append"` does in pandas.
- On a `STRICT` table, a value that does not fit its column fails the write with `DATABASE_CAST_FAILED`, naming the column.
- SQLite and Postgres are written; a `mysql://` string is refused with `DATABASE_LOCATION_REFUSED` (komira-ai/komira#2335 tracks MySQL). On Postgres the frame's columns are matched to the table's by name and each value is cast to the column's type (an integer into `integer`, a string into `text`, `json`, `jsonb` or `uuid`, and so on); a type komira does not cast is `DATABASE_CAST_FAILED` at the start of the write, and a value that does not fit its column is `DATABASE_CAST_FAILED` naming the column and the row. A `NOT NULL` violation is `DATABASE_CONSTRAINT_VIOLATED` naming the constraint, and the transaction rolls back.

### Postgres

The Postgres form is the same call with a `postgresql://` string. This page stays `partial`: the form is tested against komira's fake Postgres server, and the task becomes `works` once the held integration run against a real Postgres server has passed.

```python ignore (needs a Postgres server, which the check does not have)
added = df.to_sql("events", "postgresql://app:secret@db.example.com/app", if_exists="append", index=False)
```

## Related

- [How do I write a DataFrame to a database table?](../21-write-dataframe-database-table/page.md) (rank 21, partial)
- [How do I bulk-load a large file into a database?](../89-bulk-load-large-file-database/page.md) (rank 89, partial)
- [How do I copy a table from one database to another?](../87-copy-table-database-another/page.md) (rank 87, partial)
- [How do I keep history of changing rows (slowly changing dimension)?](../90-keep-history-changing-rows/page.md) (rank 90, partial)
