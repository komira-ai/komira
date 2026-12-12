# How do I load a database query result into a DataFrame?

Call `komira.read_sql_query(sql, con, params=...)` with a SQLite connection string: the database runs its own SQL and komira returns the rows as a frame.

<!-- include example.py -->
```python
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
```

Output:

<!-- include expected_output.txt -->
```text
[{'id': 1, 'customer': 'Ana', 'cents': 1250}, {'id': 3, 'customer': 'Ana', 'cents': 4500}, {'id': 4, 'customer': 'Cy', 'cents': 2000}, {'id': 5, 'customer': 'Bo', 'cents': 1500}]
[{'id': 3, 'customer': 'Ana', 'cents': 4500}]
[{'id': 1, 'cents': 1250}, {'id': 3, 'cents': 4500}]
```

## Notes

- The connection string is `sqlite:///<path>` (a path relative to the directory the program runs in), `sqlite:////<absolute path>` or `sqlite://<path>`. komira opens the file read-only through its own SQLite library, so the program needs no driver and no SQLAlchemy engine. A path with a query parameter, a fragment, `:memory:` or a `file:` prefix is refused with `DATABASE_LOCATION_REFUSED`, and a connection object of another library (a `sqlite3.Connection`) is refused by name: pass the string.
- `read_sql_query` sends the query to SQLite as it is, so the SQL is SQLite's. Write values as `?` placeholders and pass them in `params`, a list or tuple of `int`, `float`, `str`, `bool`, `bytes`, `datetime.date` or `datetime.datetime`; SQLite binds them. A `dict`, a `None` inside the list and a timezone-aware `datetime` are refused.
- The result is a lazy frame with the pandas-shaped verbs (`df[...]`, `sort_values`, `groupby`) and is run by `materialize()`, which gives the `Result` of [rank 33](../33-turn-query-result-pandas-polars-arrow/page.md): `to_arrow()` for Arrow, `to_pandas()` for pandas.
- A column's type comes from the type the table declares: `INTEGER` reads as int64, `TEXT` as a string, `REAL` as float64, `DATE` as a date, `BLOB` as bytes. A column the query computes (`count(*)`, an expression, a `CAST`) has no declared type and reads as bytes, so select the table's own columns and compute in the frame.
- The arguments `index_col`, `chunksize`, `parse_dates`, `dtype` and `dtype_backend` are refused with `UnsupportedOperation` naming the spelling that works (`materialize().to_reader()` for `chunksize`, `astype` for `dtype`). `coerce_float` is accepted and has no effect on SQLite.
- SQLite and Postgres are read; MySQL is not. A `postgresql://<user>:<password>@<host>:<port>/<database>` string (also `postgres://`; the port is 5432 when left out, and `?sslmode=require` is the only query parameter, `verify-full` the default) is read through komira's own Postgres client over TLS, with no driver. The user and password are sealed in the session as a credential and never appear in the plan, a message or a repr; komira reads no `~/.pgpass` and no environment variable. A Postgres query is sent as written, and `params` is refused because a Postgres `COPY` takes none: write the values into the text. The columns are learned when the reader is called, so a refused login (`DATABASE_AUTH_FAILED`) or a column type komira does not read (`DATABASE_TYPE_UNSUPPORTED`) raises there. The read is one `COPY` inside one read-only snapshot transaction, on one connection. A `mysql://` string is refused with `DATABASE_LOCATION_REFUSED`, saying it is not read yet; komira-ai/komira#2334 tracks the MySQL reader, and until then the server's own driver loads MySQL rows. The Postgres call below is shown, not run, because the check has no Postgres server.

### Postgres

<!-- not-tested: needs a Postgres server, which the check does not have -->
```python
import komira

df = komira.read_sql_query(
    "SELECT id, customer, cents FROM orders WHERE cents > 1000 ORDER BY id",
    "postgresql://app:secret@db.example.com:5432/shop",
)
print(df.materialize().to_arrow().to_pylist())
```

## Related

- [How do I turn a query result into pandas, polars or Arrow?](../33-turn-query-result-pandas-polars-arrow/page.md) (rank 33, works)
- [How do I read a whole table from Postgres, MySQL or SQLite?](../86-read-whole-table-postgres-mysql-sqlite/page.md) (rank 86, partial)
- [How do I query a SQLite file with SQL?](../91-query-sqlite-file-sql/page.md) (rank 91, works)
