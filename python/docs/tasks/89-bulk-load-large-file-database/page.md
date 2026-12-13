# How do I bulk-load a large file into a database?

Read the file into a frame with `komira.read_csv`, filter it, and write it with `df.to_sql("table", "sqlite:///<file>", if_exists="append")`: komira inserts the rows in one transaction, on its one prepared `INSERT`, and returns the number of rows written.

<!-- include example.py -->
```python
import sqlite3
from pathlib import Path

import komira

# A CSV file of 12,000 sales, standing in for a file too big to hold as
# Python objects. A cents of 0 marks a test row that must not be loaded.
regions = ["north", "south", "east", "west"]
with Path("sales.csv").open("w") as f:
    f.write("id,region,cents\n")
    for i in range(1, 12001):
        f.write(f"{i},{regions[i % 4]},{(i * 37) % 1000}\n")

db = sqlite3.connect("sales.db")
db.execute("CREATE TABLE sales (id INTEGER PRIMARY KEY, region TEXT, cents INTEGER)")
db.commit()

# komira reads the file, drops the test rows and writes the rest into the
# table in one transaction: all 11,988 rows or none.
df = komira.read_csv("sales.csv")
loaded = df[df["cents"] > 0]
print(loaded.to_sql("sales", "sqlite:///sales.db", if_exists="append", index=False, chunksize=4000), "rows written")

print(db.execute("SELECT count(*), sum(cents) FROM sales").fetchone())
for row in db.execute("SELECT region, count(*), sum(cents) FROM sales GROUP BY region ORDER BY region"):
    print(row)
db.close()
```

Output:

<!-- include expected_output.txt -->
```text
11988 rows written
(11988, 5994000)
('east', 3000, 1500000)
('north', 2988, 1494000)
('south', 3000, 1497000)
('west', 3000, 1503000)
```

## Notes

- The whole load is one transaction: the 11,988 rows are in the table, or none are, and the table stays as it was after a failed load. `chunksize` is accepted and changes speed, not the result.
- komira runs the frame's plan and writes its rows from one result; it does not yet stream the result batch by batch into the database, so memory holds the result of the plan. The file here has 12,000 rows to stay small; the call is the same for a larger one.
- The table was made by the program with a primary key, and `if_exists="append"` writes into it by column name. Without the program's `CREATE TABLE`, `"append"` creates the table with the SQLite types of the frame's columns.
- Only SQLite is written today. `probe_postgres.py` beside this page calls `to_sql` with a `postgresql://` string and must fail with the line in `probe_postgres.error.txt`; komira-ai/komira#2335 tracks the Postgres and MySQL writes. The day the probe runs, this page's check goes red, and the page and the catalogue status change with it.
- The SQL form of the task is partial: komira's SQL reads and filters the file, but cannot write to a database yet. Its page is [the SQL page of this question](../../sql_tasks/89-bulk-load-large-file-database/page.md), and its probe `probe_native_attach.sql` tries `ATTACH`.

### Postgres

Until komira writes Postgres, the same shape works with `psycopg` (`pip install psycopg`) and a Postgres server, which streams each batch's rows through `COPY`; `reader` is the Arrow reader of a query's answer (`to_reader()` of a `Session.sql` result).

<!-- not-tested: needs a Postgres server, which the check does not have -->
```python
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
