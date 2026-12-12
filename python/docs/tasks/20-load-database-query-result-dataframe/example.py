import sqlite3

import komira

# A SQLite file, made with the sqlite3 module that ships with Python.
db = sqlite3.connect("shop.db")
db.execute("CREATE TABLE orders (id INTEGER, customer TEXT, cents INTEGER)")
db.executemany(
    "INSERT INTO orders VALUES (?, ?, ?)",
    [(1, "Ana", 1250), (2, "Bo", 800), (3, "Ana", 4500), (4, "Cy", 2000), (5, "Bo", 1500)],
)
db.commit()
db.close()

# The database runs its own SQL; komira returns the result as a frame. The ?
# is SQLite's placeholder, and params binds its value.
df = komira.read_sql_query(
    "SELECT id, customer, cents FROM orders WHERE cents > ? ORDER BY id",
    "sqlite:///shop.db",
    params=[1000],
)
print(df.materialize().to_arrow().to_pylist())

# A frame is lazy: more work on the result is planned, then run.
big = df[df["cents"] > 2000]
print(big.materialize().to_arrow().to_pylist())

# read_sql takes a query or a table name and picks the reader.
by_ana = komira.read_sql(
    "SELECT id, cents FROM orders WHERE customer = ? ORDER BY id",
    "sqlite:///shop.db",
    params=["Ana"],
)
print(by_ana.materialize().to_arrow().to_pylist())
