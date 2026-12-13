# How do I append rows to an existing database table?

Call `df.to_sql("table", "sqlite:///<file>", if_exists="append")`: komira adds the frame's rows to the table in one transaction, and returns the number of rows added.

<!-- include example.py -->
```python
import sqlite3
from pathlib import Path

import komira

# The table already holds two events; id is its primary key.
db = sqlite3.connect("events.db")
db.execute("CREATE TABLE events (id INTEGER PRIMARY KEY, name TEXT, ms INTEGER)")
db.executemany("INSERT INTO events VALUES (?, ?, ?)", [(1, "ana", 120), (2, "bo", 40)])
db.commit()

# The new rows arrive as a CSV file and become a frame.
Path("new_events.csv").write_text("id,name,ms\n3,cy,75\n4,di,30\n")
new = komira.read_csv("new_events.csv")

# if_exists="append" adds the frame's rows to the existing table.
print(new.to_sql("events", "sqlite:///events.db", if_exists="append", index=False), "rows appended")
for row in db.execute("SELECT * FROM events ORDER BY id"):
    print(row)

# A row the table refuses fails the whole write: id 4 is taken, so id 5,
# which comes after it in the frame, is not added either.
Path("late_events.csv").write_text("id,name,ms\n4,eve,10\n5,fay,20\n")
late = komira.read_csv("late_events.csv")
try:
    late.to_sql("events", "sqlite:///events.db", if_exists="append", index=False)
except komira.DatabaseError as e:
    print("refused:", e.code)
print(db.execute("SELECT count(*) FROM events").fetchone(), "rows after the refused write")
db.close()
```

Output:

<!-- include expected_output.txt -->
```text
2 rows appended
(1, 'ana', 120)
(2, 'bo', 40)
(3, 'cy', 75)
(4, 'di', 30)
refused: DATABASE_CONSTRAINT_VIOLATED
(4,) rows after the refused write
```

## Notes

- The connection string is `sqlite:///<path>` (a path relative to the directory the program runs in), `sqlite:////<absolute path>` or `sqlite://<path>`: the same string the readers take. komira writes the file through its own SQLite library, so the program needs no driver and no SQLAlchemy engine. A connection object of another library (a `sqlite3.Connection`) is refused by name: pass the string.
- One call is one transaction: `to_sql` returns the number of rows written only after the commit, and a failed write leaves the table as it was and removes a file it created. Here the second write holds a row the table refuses (id 4 is taken), so the row after it is not added either: the table keeps its four rows and the error is `DatabaseError` with `DATABASE_CONSTRAINT_VIOLATED`. The message names the table, the kind of constraint and the row's number in the write, never a value.
- The frame's columns are matched to the table's by name, so their order does not matter. A frame column the table lacks, or a `NOT NULL` column without a default that the frame does not give, is `DATABASE_COLUMN_MISMATCH`, named in the message, and nothing is written. A table that does not exist is created, as `"append"` does in pandas.
- On a `STRICT` table, a value that does not fit its column fails the write with `DATABASE_CAST_FAILED`, naming the column.
- Only SQLite is written today. A `postgresql://` or `mysql://` string is refused with `DATABASE_LOCATION_REFUSED` (komira-ai/komira#2335 tracks them): `probe_postgres.py` beside this page calls `to_sql` with one and must fail with the line in `probe_postgres.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.

## Related

- [How do I write a DataFrame to a database table?](../21-write-dataframe-database-table/page.md) (rank 21, partial)
- [How do I bulk-load a large file into a database?](../89-bulk-load-large-file-database/page.md) (rank 89, partial)
- [How do I copy a table from one database to another?](../87-copy-table-database-another/page.md) (rank 87, partial)
- [How do I keep history of changing rows (slowly changing dimension)?](../90-keep-history-changing-rows/page.md) (rank 90, partial)
