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
