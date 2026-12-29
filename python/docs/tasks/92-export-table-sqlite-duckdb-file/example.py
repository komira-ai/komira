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
