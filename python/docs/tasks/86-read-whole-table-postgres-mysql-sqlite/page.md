# How do I read a whole table from Postgres, MySQL or SQLite?

Call `komira.read_sql_table(table, con)` with a connection string: SQLite and Postgres are read by komira; MySQL is not yet, and its own driver reads it.

<!-- include example.py -->
```python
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
```

Output:

<!-- include expected_output.txt -->
```text
{'id': 1, 'name': 'pen', 'price': 1.5, 'added': datetime.date(2026, 9, 1), 'note': None}
{'id': 2, 'name': 'ink', 'price': 12.25, 'added': datetime.date(2026, 9, 15), 'note': 'refill'}
{'id': 3, 'name': 'pad', 'price': 4.0, 'added': datetime.date(2026, 10, 2), 'note': None}
[{'price': 12.25, 'name': 'ink'}, {'price': 4.0, 'name': 'pad'}, {'price': 1.5, 'name': 'pen'}]
True
```

## Notes

- The connection string is `sqlite:///<path>` (a path relative to the directory the program runs in), `sqlite:////<absolute path>` or `sqlite://<path>`. komira opens the file read-only through its own SQLite library, so the program needs no driver and no SQLAlchemy engine. A path with a query parameter, a fragment, `:memory:` or a `file:` prefix is refused with `DATABASE_LOCATION_REFUSED`, and a connection object of another library (a `sqlite3.Connection`) is refused by name: pass the string.
- The column types are those the table declares: `INTEGER` is int64, `TEXT` a string, `REAL` float64, `DATE` a date, `BLOB` bytes, `BOOLEAN` a bool (SQLite stores it as 0 or 1; any other value is refused, naming the column and the row); a NULL is `None`. A value that disagrees with its column's declared type (text in an `INTEGER` column) is refused with `DATABASE_VALUE_TYPE_MISMATCH`, naming the column and never the value.
- The read is one statement, so it sees the table at one moment even while another program writes it. A table name that is not in the file is `DATABASE_TABLE_NOT_FOUND`; a file that is not a database is `DATABASE_FILE_NOT_A_DATABASE`.
- `columns=` reads only the named columns, in the order given, and the projection is pushed into SQLite's `SELECT`. `schema=` is read on Postgres only, so on SQLite it is refused: name the table without a schema. `read_sql` with a table name is the same read as `read_sql_table`; any other string it reads as a query ([rank 20](../20-load-database-query-result-dataframe/page.md)).
- Rows come back in no promised order unless the frame sorts them: add `sort_values`.
- Postgres is read; MySQL is not. A `postgresql://<user>:<password>@<host>:<port>/<database>` string (also `postgres://`; the port is 5432 when left out, and `?sslmode=require` is the only query parameter, `verify-full` the default) is read through komira's own Postgres client over TLS, with no driver. The user and password are sealed in the session as a credential and never appear in the plan, a message or a repr; komira reads no `~/.pgpass` and no environment variable. `read_sql_table` reads the schema `public`, or the one `schema=` names, with the table name matched as written; `columns=` reads only those columns. A table that is not there is `DATABASE_TABLE_NOT_FOUND`. The read is one binary `COPY` inside one read-only snapshot transaction, so it sees the table at one moment. A column type komira does not read is refused with `DATABASE_TYPE_UNSUPPORTED`, naming the column. A `mysql://` string is refused with `DATABASE_LOCATION_REFUSED`, saying it is not read yet (komira-ai/komira#2334); until then the server's own driver reads the table. The Postgres call below and the MySQL program are shown, not run, because the check has neither server.

### Postgres

<!-- not-tested: needs a Postgres server, which the check does not have -->
```python
import komira

products = komira.read_sql_table(
    "products", "postgresql://app:secret@db.example.com:5432/shop", schema="public"
)
print(products.materialize().to_arrow().to_pylist())
```

### MySQL

<!-- not-tested: needs a MySQL server and PyMySQL, which the check does not have -->
```python
import pymysql
import pyarrow as pa

conn = pymysql.connect(host="localhost", user="app", database="shop", cursorclass=pymysql.cursors.DictCursor)
with conn.cursor() as cur:
    cur.execute("SELECT * FROM products")
    table = pa.Table.from_pylist(cur.fetchall())
conn.close()
```

## Related

- [How do I load a database query result into a DataFrame?](../20-load-database-query-result-dataframe/page.md) (rank 20, partial)
- [How do I copy a table from one database to another?](../87-copy-table-database-another/page.md) (rank 87, partial)
- [How do I query a SQLite file with SQL?](../91-query-sqlite-file-sql/page.md) (rank 91, works)
