# How do I bulk-load a large file into a database?

Read the file with komira (`register_csv` and SQL), take the answer as a stream of Arrow record batches with `to_reader()`, and bulk-insert each batch with the database's own driver; `sqlite3` ships with Python.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- komira reads and filters the file; the database's driver does the load. `to_reader()` gives the answer as Arrow record batches, so the Python side holds the rows of one batch at a time, where `to_arrow()` would hold them all. The file here has 12,000 rows to stay small; the shape is the same for a larger one.
- Each batch is inserted with one `executemany`, inside the transaction the driver opens on the first insert; the `commit` at the end makes the load one transaction.
- komira reads a SQLite table (`komira.read_sql_table`) but has no database write yet, so the write goes through the driver: komira-ai/komira#2335 tracks writing to a database table from komira itself.
- komira cannot yet load the file itself: `probe_native_attach.py` beside this page tries `ATTACH` through komira and must fail with the line in `probe_native_attach.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.

### Postgres

The same shape with `psycopg` (`pip install psycopg`) and a Postgres server, which streams each batch's rows through `COPY`; `reader` is the Arrow reader of `example.py`.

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
- How do I append rows to an existing database table? (rank 88, gap; no page yet)
- How do I write a DataFrame to a database table? (rank 21, gap; no page yet)
