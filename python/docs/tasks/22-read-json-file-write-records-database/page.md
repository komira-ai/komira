# How do I read a JSON file and write the records to a database?

Read the JSON Lines file into a frame with `komira.read_json(path, lines=True)` and write it with `df.to_sql("table", "sqlite:///<file>")`: komira inserts the records in one transaction and returns the number of rows written.

<!-- include example.py -->
```python
import json
import sqlite3
from pathlib import Path

import komira

# A JSON Lines file: one object per line. A key a record lacks reads as NULL.
events = [
    {"id": 1, "name": "ana", "kind": "click", "ms": 120},
    {"id": 2, "name": "bo", "kind": "view", "ms": 40},
    {"id": 3, "name": "ana", "kind": "view", "ms": 75},
    {"id": 4, "name": "cy", "kind": "click"},
]
Path("events.jsonl").write_text("".join(json.dumps(e) + "\n" for e in events))

df = komira.read_json("events.jsonl", lines=True).sort_values("id")
per_name = df.groupby("name").agg(events=("id", "count"), slowest=("ms", "max")).sort_values("name")

# to_sql writes each frame's rows to a table of the SQLite file and returns
# the number of rows written. Each write is one transaction.
print(df.to_sql("events", "sqlite:///events.db", index=False), per_name.to_sql("per_name", "sqlite:///events.db", index=False))

# Read the tables back with the standard library's sqlite3.
db = sqlite3.connect("events.db")
for row in db.execute("SELECT * FROM events ORDER BY id"):
    print(row)
for row in db.execute("SELECT * FROM per_name ORDER BY name"):
    print(row)
db.close()
```

Output:

<!-- include expected_output.txt -->
```text
4 3
(1, 'ana', 'click', 120)
(2, 'bo', 'view', 40)
(3, 'ana', 'view', 75)
(4, 'cy', 'click', None)
('ana', 2, 120)
('bo', 1, 40)
('cy', 1, None)
```

## Notes

- komira reads newline-delimited JSON (one object per line) with flat values today. A file that is one array of records, or records with nested objects, is not read yet: komira-ai/komira#2338.
- `to_sql` writes the frame's rows into a SQLite table, creating it with the SQLite type of each column's type (`BIGINT`, `DOUBLE`, `VARCHAR`, `BLOB`), and `if_exists="append"` adds to a table that exists. The default, `"fail"`, refuses a table that exists with `DatabaseError`. The rows are written in one transaction: all of them or none.
- Only SQLite is written today. `probe_postgres.py` beside this page calls `to_sql` with a `postgresql://` string and must fail with the line in `probe_postgres.error.txt`; komira-ai/komira#2335 tracks the Postgres and MySQL writes. The day the probe runs, this page's check goes red, and the page and the catalogue status change with it.
- The SQL form of the task is partial: komira's SQL reads the file and aggregates it, but writes the rows to no database yet. Its page is [the SQL page of this question](../../sql_tasks/22-read-json-file-write-records-database/page.md), and its probe `probe_native_insert.sql` tries `INSERT INTO ... SELECT`.

### Postgres

Until komira writes Postgres, the same shape works with `psycopg` (`pip install psycopg`) and a Postgres server; `rows` is the frame's rows as dicts.

<!-- not-tested: needs a Postgres server, which the check does not have -->
```python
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
- How do I flatten nested JSON into columns? (rank 45, gap; no page yet)
- [How do I append rows to an existing database table?](../88-append-rows-existing-database-table/page.md) (rank 88, partial)
