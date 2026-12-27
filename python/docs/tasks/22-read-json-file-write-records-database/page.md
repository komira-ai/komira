# How do I read a JSON file and write the records to a database?

Read the JSON Lines file into a frame with `komira.read_json(path, lines=True)` and write it with `df.to_sql("table", "sqlite:///<file>")`: komira inserts the records in one transaction and returns the number of rows written.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `read_json` reads a JSON Lines file (one object per line) with `lines=True`, as pandas does, and a file that is one JSON array of records with the default `lines=False`; a nested object is a struct column ([rank 14](../14-read-json-file-table/page.md)). A key a record lacks is a missing value, which `to_sql` writes as `NULL`.
- `to_sql` writes the frame's rows into a SQLite table, creating it with the SQLite type of each column's type (`BIGINT`, `DOUBLE`, `VARCHAR`, `BLOB`), and `if_exists="append"` adds to a table that exists. The default, `"fail"`, refuses a table that exists with `DatabaseError`. The rows are written in one transaction: all of them or none.
- Only SQLite is written today. `probe_postgres.py` beside this page calls `to_sql` with a `postgresql://` string and must fail with the line in `probe_postgres.error.txt`; komira-ai/komira#2335 tracks the Postgres and MySQL writes. The day the probe runs, this page's check goes red, and the page and the catalogue status change with it.
- The SQL form of the task is partial: komira's SQL reads the file and aggregates it, but writes the rows to no database yet. Its page is `python/docs/sql_tasks/22-read-json-file-write-records-database/page.md`, and its probe `probe_native_insert.sql` tries `INSERT INTO ... SELECT`.

### Postgres

Until komira writes Postgres, the same shape works with `psycopg` (`pip install psycopg`) and a Postgres server; `rows` is the frame's rows as dicts.

```python ignore (needs a Postgres server, which the check does not have)
import psycopg

rows = df.materialize().to_arrow().to_pylist()
with psycopg.connect("dbname=app") as conn:
    with conn.cursor() as cur:
        cur.execute("CREATE TABLE events (id bigint PRIMARY KEY, name text, kind text, ms bigint)")
        cur.executemany(
            "INSERT INTO events VALUES (%(id)s, %(name)s, %(kind)s, %(ms)s)",
            rows,
        )
```

## Related

- [How do I read a JSON file into a table?](../14-read-json-file-table/page.md) (rank 14, partial)
- [How do I write a DataFrame to a database table?](../21-write-dataframe-database-table/page.md) (rank 21, partial)
- [How do I flatten nested JSON into columns?](../45-flatten-nested-json-columns/page.md) (rank 45, partial)
- [How do I append rows to an existing database table?](../88-append-rows-existing-database-table/page.md) (rank 88, partial)
