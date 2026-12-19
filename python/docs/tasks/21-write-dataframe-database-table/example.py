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
