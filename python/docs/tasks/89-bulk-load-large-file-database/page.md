# How do I bulk-load a large file into a database?

Read the file into a frame with `komira.read_csv`, filter it, and write it with `df.to_sql("table", "sqlite:///<file>", if_exists="append")`: komira inserts the rows in one transaction, on its one prepared `INSERT`, and returns the number of rows written.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The whole load is one transaction: the 11,988 rows are in the table, or none are, and the table stays as it was after a failed load. `chunksize` is accepted and changes speed, not the result.
- komira runs the frame's plan and writes its rows from one result; it does not yet stream the result batch by batch into the database, so memory holds the result of the plan. The file here has 12,000 rows to stay small; the call is the same for a larger one.
- The table was made by the program with a primary key, and `if_exists="append"` writes into it by column name. Without the program's `CREATE TABLE`, `"append"` creates the table with the SQLite types of the frame's columns.
- SQLite and Postgres are written; a `mysql://` string is refused (komira-ai/komira#2335 tracks MySQL). On Postgres the rows go through one binary `COPY`, sent in chunks of about 64 KiB, inside one transaction: all rows are in the table, or none are. This page stays `partial` until the held integration run against a real Postgres server has passed.
- The SQL form of the task is partial: komira's SQL reads and filters the file, but cannot write to a database yet. Its page is `python/docs/sql_tasks/89-bulk-load-large-file-database/page.md`, and its probe `probe_native_attach.sql` tries `ATTACH`.

### Postgres

The Postgres form is the same call on the frame, `loaded`, with a `postgresql://` string: komira sends the rows of the frame's answer through its own binary `COPY`, so neither `psycopg` nor the Arrow reader `loaded.materialize().to_reader()` is needed for the load.

```python ignore (needs a Postgres server, which the check does not have)
loaded.to_sql("sales", "postgresql://app:secret@db.example.com/app", if_exists="append", index=False)
```

## Related

- How do I process a CSV that does not fit in memory? (rank 28, partial; no page yet)
- How do I read a JSON file and write the records to a database? (rank 22, partial)
- [How do I append rows to an existing database table?](../88-append-rows-existing-database-table/page.md) (rank 88, partial)
- [How do I write a DataFrame to a database table?](../21-write-dataframe-database-table/page.md) (rank 21, partial)
