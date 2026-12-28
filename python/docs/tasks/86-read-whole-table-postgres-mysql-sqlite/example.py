import sqlite3

import komira

db = sqlite3.connect("shop.db")
db.execute("CREATE TABLE products (id INTEGER PRIMARY KEY, name TEXT, price REAL, added DATE, note TEXT)")
db.executemany(
    "INSERT INTO products VALUES (?, ?, ?, ?, ?)",
    [
        (1, "pen", 1.5, "2026-09-01", None),
        (2, "ink", 12.25, "2026-09-15", "refill"),
        (3, "pad", 4.0, "2026-10-02", None),
    ],
)
db.commit()
db.close()

# A whole table: the connection string names the file, and the column types
# come from the types the table declares (INTEGER, TEXT, REAL, DATE).
products = komira.read_sql_table("products", "sqlite:///shop.db")
for row in products.sort_values("id").materialize().to_arrow().to_pylist():
    print(row)

# columns= reads only those columns, in the order given.
some = komira.read_sql_table("products", "sqlite:///shop.db", columns=["price", "name"])
print(some.sort_values("name").materialize().to_arrow().to_pylist())

# read_sql with a table name is the same read.
same = komira.read_sql("products", "sqlite:///shop.db")
print(same.sort_values("id").materialize().to_arrow().to_pylist() == products.sort_values("id").materialize().to_arrow().to_pylist())
