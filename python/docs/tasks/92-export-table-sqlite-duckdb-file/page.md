# How do I export a table to a SQLite or DuckDB file?

Write a SQLite file with `df.to_sql("table", "sqlite:///<file>")`. komira writes no DuckDB database file: write Parquet with `df.to_parquet("<file>.parquet")`, which DuckDB reads.

<!-- include example.py -->
```python
import sqlite3
from pathlib import Path

import komira

Path("orders.csv").write_text("order_id,customer,amount\n1,Ana,120\n2,Bo,40\n3,Ana,75\n4,Cy,200\n")
orders = komira.read_csv("orders.csv")

# SQLite: to_sql writes the frame's rows into a table of a SQLite file.
print(orders.to_sql("orders", "sqlite:///export.db", index=False), "rows written")

# The columns are created with the SQLite types of the frame's column types.
db = sqlite3.connect("export.db")
print([(r[1], r[2]) for r in db.execute("PRAGMA table_info(orders)")])
for row in db.execute("SELECT * FROM orders ORDER BY order_id"):
    print(row)
db.close()

# DuckDB: komira writes no DuckDB database file. A Parquet file is what
# DuckDB reads (SELECT * FROM 'orders.parquet'), and komira reads it too.
orders.to_parquet("orders.parquet")
print(komira.read_parquet("orders.parquet").sort_values("order_id").materialize().to_arrow().to_pylist())
```

Output:

<!-- include expected_output.txt -->
```text
4 rows written
[('order_id', 'BIGINT'), ('customer', 'VARCHAR'), ('amount', 'BIGINT')]
(1, 'Ana', 120)
(2, 'Bo', 40)
(3, 'Ana', 75)
(4, 'Cy', 200)
[{'order_id': 1, 'customer': 'Ana', 'amount': 120}, {'order_id': 2, 'customer': 'Bo', 'amount': 40}, {'order_id': 3, 'customer': 'Ana', 'amount': 75}, {'order_id': 4, 'customer': 'Cy', 'amount': 200}]
```

## Notes

- The connection string is `sqlite:///<path>` (a path relative to the directory the program runs in), `sqlite:////<absolute path>` or `sqlite://<path>`: the same string the readers take. komira writes the file through its own SQLite library, so the program needs no driver and no SQLAlchemy engine. A connection object of another library (a `sqlite3.Connection`) is refused by name: pass the string.
- One call is one transaction: `to_sql` returns the number of rows written only after the commit, and a failed write leaves the table as it was and removes a file it created.
- The SQLite columns carry the declared types the printed `PRAGMA table_info` shows: integers and booleans as `BIGINT`, floats as `DOUBLE`, text and dates and times as `VARCHAR`, bytes as `BLOB`. They are the types DuckDB's own `sqlite` extension writes for the same column types.
- A DuckDB database file (`.duckdb`) is neither written nor read: komira does not embed DuckDB. Parquet keeps every column type, and DuckDB opens it with `SELECT * FROM 'orders.parquet'` or `COPY ... FROM`. Rank 92 stays partial for that reason.
- Only SQLite is written today. A `postgresql://` or `mysql://` string is refused with `DATABASE_LOCATION_REFUSED` (komira-ai/komira#2335 tracks them): `probe_postgres.py` beside this page calls `to_sql` with one and must fail with the line in `probe_postgres.error.txt`. The day it runs, this page's check goes red, and the page and the catalogue status change with it.

## Related

- [How do I write a DataFrame to a database table?](../21-write-dataframe-database-table/page.md) (rank 21, partial)
- [How do I write a table to Parquet?](../27-write-table-parquet/page.md) (rank 27, works)
- [How do I query a SQLite file with SQL?](../91-query-sqlite-file-sql/page.md) (rank 91, works)
