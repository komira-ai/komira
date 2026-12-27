# How do I write a DataFrame to a database table?

Call `df.to_sql("table", "sqlite:///<file>")` on a frame: komira runs the frame's plan and writes its rows into the table in one transaction, and returns the number of rows written.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The connection string is `sqlite:///<path>` (a path relative to the directory the program runs in), `sqlite:////<absolute path>` or `sqlite://<path>`: the same string the readers take. komira writes the file through its own SQLite library, so the program needs no driver and no SQLAlchemy engine. A connection object of another library (a `sqlite3.Connection`) is refused by name: pass the string.
- One call is one transaction: `to_sql` returns the number of rows written only after the commit, and a failed write leaves the table as it was and removes a file it created.
- `if_exists` is pandas': `"fail"` (the default) refuses a table that exists with `DatabaseError` and the code `DATABASE_TABLE_EXISTS`, `"replace"` drops the table and creates it again, `"append"` adds the rows, and `"delete_rows"` deletes the table's rows first. `"append"` and `"delete_rows"` create a missing table.
- komira creates the columns with the SQLite type of each column's type: integers and booleans as `BIGINT`, floats as `DOUBLE`, strings, decimals, dates, times and timestamps as `VARCHAR` text, bytes as `BLOB`. A type SQLite cannot hold here (a 64-bit unsigned integer, a 128-bit integer, an interval, a list or struct) is refused by name with `DATABASE_TYPE_UNSUPPORTED` before the file is touched.
- A frame has no index, so `index` is accepted and writes no column. `index_label`, `dtype` and a callable `method` are refused with `UnsupportedOperation` before any file exists, and so is `schema` on a SQLite string; on a Postgres string `schema` names the schema (`public` when it is left out).
- SQLite and Postgres are written; a `mysql://` string is refused with `DATABASE_LOCATION_REFUSED` (komira-ai/komira#2335 tracks MySQL). On Postgres the types are `boolean`, `smallint`, `integer`, `bigint`, `numeric(20,0)` for a 64-bit unsigned integer, `real`, `double precision`, `numeric(p,s)`, `text`, `bytea`, `date`, `time`, `timestamp` and `timestamptz`; a type Postgres cannot hold here is refused by name with `DATABASE_TYPE_UNSUPPORTED` before any connection is made. A failed write rolls back, and a connection lost after `COMMIT` was sent is `DATABASE_COMMIT_UNKNOWN`: komira does not retry, so the rows may or may not be in the table.

### Postgres

The Postgres form is the same call with a `postgresql://` string. This page stays `partial`: the form is tested against komira's fake Postgres server, and the task becomes `works` once the held integration run against a real Postgres server has passed.

```python ignore (needs a Postgres server, which the check does not have)
written = totals.to_sql("totals", "postgresql://app:secret@db.example.com/app", schema="public", index=False)
```

## Related

- [How do I append rows to an existing database table?](../88-append-rows-existing-database-table/page.md) (rank 88, partial)
- [How do I copy a table from one database to another?](../87-copy-table-database-another/page.md) (rank 87, partial)
- [How do I export a table to a SQLite or DuckDB file?](../92-export-table-sqlite-duckdb-file/page.md) (rank 92, partial)
- [How do I load a database query result into a DataFrame?](../20-load-database-query-result-dataframe/page.md) (rank 20, partial)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)
