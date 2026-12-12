import sqlite3

import komira

# The source database.
src = sqlite3.connect("source.db")
src.execute("CREATE TABLE customers (id INTEGER, name TEXT, city TEXT, balance REAL)")
src.executemany(
    "INSERT INTO customers VALUES (?, ?, ?, ?)",
    [(1, "Ana", "Lima", 10.5), (2, "Bo", "Oslo", 0.0), (3, "Cy", None, 7.25)],
)
src.commit()
src.close()

# Read: komira returns the whole table as Arrow rows.
rows = komira.read_sql_table("customers", "sqlite:///source.db").sort_values("id").materialize().to_arrow().to_pylist()
print(len(rows), "rows read")

# Write: the target's own driver creates the table and inserts the rows. A list
# of dicts binds to named parameters.
dst = sqlite3.connect("target.db")
dst.execute("CREATE TABLE customers (id INTEGER, name TEXT, city TEXT, balance REAL)")
dst.executemany("INSERT INTO customers VALUES (:id, :name, :city, :balance)", rows)
dst.commit()
dst.close()

# Check: read the copy back with komira and compare it with the source.
copied = komira.read_sql_table("customers", "sqlite:///target.db").sort_values("id").materialize().to_arrow().to_pylist()
print(copied == rows)
for row in copied:
    print(row)
