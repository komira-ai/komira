# How do I bulk-load a large file into a database?

Read the file into a frame with `komira.read_csv`, filter it, and write it with `df.to_sql("table", "sqlite:///<file>", if_exists="append")`: komira inserts the rows in one transaction, on its one prepared `INSERT`, and returns the number of rows written.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The whole load is one transaction: the 11,988 rows are in the table, or none are, and the table stays as it was after a failed load. `chunksize` is accepted and changes speed, not the result.
- komira runs the frame's plan and writes its rows from one result; it does not yet stream the result batch by batch into the database, so memory holds the result of the plan. The file here has 12,000 rows to stay small; the call is the same for a larger one.
- The table was made by the program with a primary key, and `if_exists="append"` writes into it by column name. Without the program's `CREATE TABLE`, `"append"` creates the table with the SQLite types of the frame's columns.
- Only SQLite is written today. `probe_postgres.py` beside this page calls `to_sql` with a `postgresql://` string and must fail with the line in `probe_postgres.error.txt`; komira-ai/komira#2335 tracks the Postgres and MySQL writes. The day the probe runs, this page's check goes red, and the page and the catalogue status change with it.
- The SQL form of the task is partial: komira's SQL reads and filters the file, but cannot write to a database yet. Its page is `python/docs/sql_tasks/89-bulk-load-large-file-database/page.md`, and its probe `probe_native_attach.sql` tries `ATTACH`.

### Postgres

Until komira writes Postgres, the same shape works with `psycopg` (`pip install psycopg`) and a Postgres server, which streams each batch's rows through `COPY`; `reader` is the Arrow reader of a query's answer (`to_reader()` of a `Session.sql` result).

```python ignore (needs a Postgres server, which the check does not have)
import psycopg

with psycopg.connect("dbname=app") as conn:
    with conn.cursor() as cur:
        cur.execute("CREATE TABLE sales (id bigint PRIMARY KEY, region text, cents bigint)")
        with cur.copy("COPY sales (id, region, cents) FROM STDIN") as copy:
            for batch in reader:
                for row in batch.to_pylist():
                    copy.write_row((row["id"], row["region"], row["cents"]))
```

## Related

- How do I process a CSV that does not fit in memory? (rank 28, partial; no page yet)
- How do I read a JSON file and write the records to a database? (rank 22, partial)
- [How do I append rows to an existing database table?](../88-append-rows-existing-database-table/page.md) (rank 88, partial)
- [How do I write a DataFrame to a database table?](../21-write-dataframe-database-table/page.md) (rank 21, partial)
