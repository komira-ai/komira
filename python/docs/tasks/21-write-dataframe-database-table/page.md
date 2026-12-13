# How do I write a DataFrame to a database table?

Call `df.to_sql("table", "sqlite:///<file>")` on a frame: komira runs the frame's plan and writes its rows into the table in one transaction, and returns the number of rows written.

<!-- include example.py -->
```python
import sqlite3
from pathlib import Path

import komira

Path("sales.csv").write_text("id,region,qty\n1,north,2\n2,south,5\n3,north,3\n4,east,1\n")

# A frame: the quantity sold in each region.
totals = komira.read_csv("sales.csv").groupby("region", as_index=False)["qty"].sum().sort_values("region")

# to_sql runs the frame's plan and writes its rows to the table in one
# transaction. It returns the number of rows written.
written = totals.to_sql("totals", "sqlite:///sales.db", index=False)
print(written, "rows written")

# Read the table back with the standard library's sqlite3.
db = sqlite3.connect("sales.db")
for row in db.execute("SELECT region, qty FROM totals ORDER BY region"):
    print(row)

# The default if_exists is "fail": the table exists, so the write is refused.
try:
    totals.to_sql("totals", "sqlite:///sales.db", index=False)
except komira.DatabaseError as e:
    print("refused:", e.code)

# "replace" drops the table and writes it again.
print(totals.to_sql("totals", "sqlite:///sales.db", if_exists="replace", index=False), "rows written")
print(db.execute("SELECT count(*) FROM totals").fetchone())
db.close()
```

Output:

<!-- include expected_output.txt -->
```text
3 rows written
('east', 1)
('north', 5)
('south', 5)
refused: DATABASE_TABLE_EXISTS
3 rows written
(3,)
```

## Notes

- The connection string is `sqlite:///<path>` (a path relative to the directory the program runs in), `sqlite:////<absolute path>` or `sqlite://<path>`: the same string the readers take. komira writes the file through its own SQLite library, so the program needs no driver and no SQLAlchemy engine. A connection object of another library (a `sqlite3.Connection`) is refused by name: pass the string.
- One call is one transaction: `to_sql` returns the number of rows written only after the commit, and a failed write leaves the table as it was and removes a file it created.
- `if_exists` is pandas': `"fail"` (the default) refuses a table that exists with `DatabaseError` and the code `DATABASE_TABLE_EXISTS`, `"replace"` drops the table and creates it again, `"append"` adds the rows, and `"delete_rows"` deletes the table's rows first. `"append"` and `"delete_rows"` create a missing table.
- komira creates the columns with the SQLite type of each column's type: integers and booleans as `BIGINT`, floats as `DOUBLE`, strings, decimals, dates, times and timestamps as `VARCHAR` text, bytes as `BLOB`. A type SQLite cannot hold here (a 64-bit unsigned integer, a 128-bit integer, an interval, a list or struct) is refused by name with `DATABASE_TYPE_UNSUPPORTED` before the file is touched.
- A frame has no index, so `index` is accepted and writes no column. `schema`, `index_label`, `dtype` and a callable `method` are refused with `UnsupportedOperation` before any file exists.
- Only SQLite is written today. A `postgresql://` or `mysql://` string is refused with `DATABASE_LOCATION_REFUSED` (komira-ai/komira#2335 tracks them): `probe_postgres.py` beside this page calls `to_sql` with one and must fail with the line in `probe_postgres.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.

## Related

- [How do I append rows to an existing database table?](../88-append-rows-existing-database-table/page.md) (rank 88, partial)
- [How do I copy a table from one database to another?](../87-copy-table-database-another/page.md) (rank 87, partial)
- [How do I export a table to a SQLite or DuckDB file?](../92-export-table-sqlite-duckdb-file/page.md) (rank 92, partial)
- [How do I load a database query result into a DataFrame?](../20-load-database-query-result-dataframe/page.md) (rank 20, partial)
- [How do I write a table to a CSV file?](../11-write-table-csv-file/page.md) (rank 11)
