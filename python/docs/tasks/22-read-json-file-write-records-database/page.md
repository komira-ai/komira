# How do I read a JSON file and write the records to a database?

Read the JSON Lines file with `komira.read_json(path, lines=True)`, take the rows as Arrow, and insert them with the database's own driver; `sqlite3` ships with Python.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- `read_json` reads a JSON Lines file (one object per line) with `lines=True`, as pandas does, and a file that is one JSON array of records with the default `lines=False`; a nested object is a struct column ([rank 14](../14-read-json-file-table/page.md)). A key a record lacks is a missing value, which the driver writes as `NULL`.
- komira reads a SQLite table (`komira.read_sql_table`) but has no database write yet, so the write goes through the driver: komira-ai/komira#2335 tracks writing to a database table from komira itself.
- komira cannot yet write the rows itself: `probe_native_insert.py` beside this page tries `INSERT INTO ... SELECT` through komira's SQL and must fail with the line in `probe_native_insert.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.

### Postgres

The same shape with `psycopg` (`pip install psycopg`) and a Postgres server; `rows` is the Arrow table example.py reads.

```python ignore (needs a Postgres server, which the check does not have)
import psycopg

with psycopg.connect("dbname=app") as conn:
    with conn.cursor() as cur:
        cur.execute("CREATE TABLE events (id bigint PRIMARY KEY, name text, kind text, ms bigint)")
        cur.executemany(
            "INSERT INTO events VALUES (%(id)s, %(name)s, %(kind)s, %(ms)s)",
            rows.to_pylist(),
        )
```

## Related

- [How do I read a JSON file into a table?](../14-read-json-file-table/page.md) (rank 14, partial)
- How do I write a DataFrame to a database table? (rank 21, gap; no page yet)
- [How do I flatten nested JSON into columns?](../45-flatten-nested-json-columns/page.md) (rank 45, partial)
- How do I append rows to an existing database table? (rank 88, gap; no page yet)
