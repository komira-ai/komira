# How do I read a whole table from Postgres, MySQL or SQLite?

For SQLite, call `komira.read_sql_table(table, con)` with a connection string; Postgres and MySQL are not read by komira yet, and their own drivers read them.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The connection string is `sqlite:///<path>` (a path relative to the directory the program runs in), `sqlite:////<absolute path>` or `sqlite://<path>`. komira opens the file read-only through its own SQLite library, so the program needs no driver and no SQLAlchemy engine. A path with a query parameter, a fragment, `:memory:` or a `file:` prefix is refused with `DATABASE_LOCATION_REFUSED`, and a connection object of another library (a `sqlite3.Connection`) is refused by name: pass the string.
- The column types are those the table declares: `INTEGER` is int64, `TEXT` a string, `REAL` float64, `DATE` a date, `BLOB` bytes, `BOOLEAN` a bool (SQLite stores it as 0 or 1; any other value is refused, naming the column and the row); a NULL is `None`. A value that disagrees with its column's declared type (text in an `INTEGER` column) is refused with `DATABASE_VALUE_TYPE_MISMATCH`, naming the column and never the value.
- The read is one statement, so it sees the table at one moment even while another program writes it. A table name that is not in the file is `DATABASE_TABLE_NOT_FOUND`; a file that is not a database is `DATABASE_FILE_NOT_A_DATABASE`.
- `columns=` reads only the named columns, in the order given, and the projection is pushed into SQLite's `SELECT`. `schema=` is read on Postgres only, so on SQLite it is refused: name the table without a schema. `read_sql` with a table name is the same read as `read_sql_table`; any other string it reads as a query ([rank 20](../20-load-database-query-result-dataframe/page.md)).
- Rows come back in no promised order unless the frame sorts them: add `sort_values`.
- Postgres and MySQL are not read yet: a `postgresql://` or `mysql://` string is refused with `DATABASE_LOCATION_REFUSED`, saying it is not read yet (komira-ai/komira#2334). Until then the server's own driver reads the table. The two programs below are shown, not run, because the check has neither a Postgres nor a MySQL server.

### Postgres

```python ignore (needs a Postgres server and psycopg, which the check does not have)
import psycopg
import pyarrow as pa

with psycopg.connect("dbname=app") as conn:
    cur = conn.execute("SELECT * FROM products")
    names = [c.name for c in cur.description]
    table = pa.Table.from_pylist([dict(zip(names, r)) for r in cur.fetchall()])
```

### MySQL

```python ignore (needs a MySQL server and PyMySQL, which the check does not have)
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
