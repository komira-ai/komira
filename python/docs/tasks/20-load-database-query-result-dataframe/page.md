# How do I load a database query result into a DataFrame?

Call `komira.read_sql_query(sql, con, params=...)`, or polars' `komira.pl.read_database_uri(query, uri)`, with a SQLite connection string: the database runs its own SQL and komira returns the rows as a frame.

<!-- include example.py -->
```python
import sqlite3

import komira
import komira.pl as kpl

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

# The polars-shaped reader returns a LazyFrame. partition_on reads the query in
# ranges of an integer column, all in one read of the file: the rows are the same.
lf = kpl.read_database_uri(
    "SELECT id, customer, cents FROM orders",
    "sqlite:///shop.db",
    partition_on="id",
    partition_num=2,
)
print(lf.filter(kpl.col("cents") > 1000).sort("id").collect().to_arrow().to_pylist())
```

Output:

<!-- include expected_output.txt -->
```text
[{'id': 1, 'customer': 'Ana', 'cents': 1250}, {'id': 3, 'customer': 'Ana', 'cents': 4500}, {'id': 4, 'customer': 'Cy', 'cents': 2000}, {'id': 5, 'customer': 'Bo', 'cents': 1500}]
[{'id': 3, 'customer': 'Ana', 'cents': 4500}]
[{'id': 1, 'cents': 1250}, {'id': 3, 'cents': 4500}]
[{'id': 1, 'customer': 'Ana', 'cents': 1250}, {'id': 3, 'customer': 'Ana', 'cents': 4500}, {'id': 4, 'customer': 'Cy', 'cents': 2000}, {'id': 5, 'customer': 'Bo', 'cents': 1500}]
```

## Notes

- The connection string is `sqlite:///<path>` (a path relative to the directory the program runs in), `sqlite:////<absolute path>` or `sqlite://<path>`. komira opens the file read-only through its own SQLite library, so the program needs no driver and no SQLAlchemy engine. A path with a query parameter, a fragment, `:memory:` or a `file:` prefix is refused with `DATABASE_LOCATION_REFUSED`, and a connection object of another library (a `sqlite3.Connection`) is refused by name: pass the string.
- `read_sql_query` sends the query to SQLite as it is, so the SQL is SQLite's. Write values as `?` placeholders and pass them in `params`, a list or tuple of `int`, `float`, `str`, `bool`, `bytes`, `datetime.date` or `datetime.datetime`; SQLite binds them. A `dict`, a `None` inside the list and a timezone-aware `datetime` are refused.
- The result is a lazy frame with the pandas-shaped verbs (`df[...]`, `sort_values`, `groupby`) and is run by `materialize()`, which gives the `Result` of [rank 33](../33-turn-query-result-pandas-polars-arrow/page.md): `to_arrow()` for Arrow, `to_pandas()` for pandas.
- A column's type comes from the type the table declares: `INTEGER` reads as int64, `TEXT` as a string, `REAL` as float64, `DATE` as a date, `BLOB` as bytes. A column the query computes (`count(*)`, an expression, a `CAST`) has no declared type and reads as bytes, so select the table's own columns and compute in the frame.
- `komira.pl.read_database(query, connection)` and `komira.pl.read_database_uri(query, uri)` take polars' arguments and return a `LazyFrame`, run by `collect()`. `partition_on` (an integer column of the result) with `partition_num`, and `partition_range` to place the cuts, reads the query in ranges, one after another in one read transaction of the file; the first range also reads NULLs and the first and last are open-ended, so the rows are exactly those of one read, range by range (sort the frame for an order). The query must be one `SELECT` with no `;` at its end for that. `schema_overrides` casts columns after the read. `iter_batches`, `batch_size`, `execute_options`, `protocol`, `engine`, `pre_execution_query`, an `infer_schema_length` other than 100 and a list of queries are refused with `UnsupportedOperation`.
- The arguments `index_col`, `chunksize`, `parse_dates`, `dtype` and `dtype_backend` are refused with `UnsupportedOperation` naming the spelling that works (`materialize().to_reader()` for `chunksize`, `astype` for `dtype`). `coerce_float` is accepted and has no effect on SQLite.
- Only SQLite is read today. A `postgresql://` or `mysql://` string is refused with `DATABASE_LOCATION_REFUSED`, saying it is not read yet; komira-ai/komira#2334 tracks the Postgres and MySQL readers. Until then the server's own driver loads the rows; the program below is shown, not run, because the check has no Postgres server and no driver.

### Postgres

<!-- not-tested: needs a Postgres server and psycopg, which the check does not have -->
```python
import psycopg
import pyarrow as pa

with psycopg.connect("dbname=app") as conn:
    cur = conn.execute("SELECT id, customer, cents FROM orders WHERE cents > %s ORDER BY id", [1000])
    names = [c.name for c in cur.description]
    table = pa.Table.from_pylist([dict(zip(names, r)) for r in cur.fetchall()])
```

## Related

- [How do I turn a query result into pandas, polars or Arrow?](../33-turn-query-result-pandas-polars-arrow/page.md) (rank 33, works)
- [How do I read a whole table from Postgres, MySQL or SQLite?](../86-read-whole-table-postgres-mysql-sqlite/page.md) (rank 86, partial)
- [How do I query a SQLite file with SQL?](../91-query-sqlite-file-sql/page.md) (rank 91, works)
