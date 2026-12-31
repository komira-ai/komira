# How do I read a whole table from Postgres, MySQL or SQLite?

Call `komira.read_sql_table(table, con)` with a connection string: SQLite, Postgres and MySQL are read by komira, with no driver.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The connection string is `sqlite:///<path>` (a path relative to the directory the program runs in), `sqlite:////<absolute path>` or `sqlite://<path>`. komira opens the file read-only through its own SQLite library, so the program needs no driver and no SQLAlchemy engine. A path with a query parameter, a fragment, `:memory:` or a `file:` prefix is refused with `DATABASE_LOCATION_REFUSED`, and a connection object of another library (a `sqlite3.Connection`) is refused by name: pass the string.
- The column types are those the table declares: `INTEGER` is int64, `TEXT` a string, `REAL` float64, `DATE` a date, `BLOB` bytes, `BOOLEAN` a bool (SQLite stores it as 0 or 1; any other value is refused, naming the column and the row); a NULL is `None`. A value that disagrees with its column's declared type (text in an `INTEGER` column) is refused with `DATABASE_VALUE_TYPE_MISMATCH`, naming the column and never the value.
- The read is one statement, so it sees the table at one moment even while another program writes it. A table name that is not in the file is `DATABASE_TABLE_NOT_FOUND`; a file that is not a database is `DATABASE_FILE_NOT_A_DATABASE`.
- `columns=` reads only the named columns, in the order given, and the projection is pushed into SQLite's `SELECT`. `schema=` is read on Postgres only, so on SQLite it is refused: name the table without a schema. `read_sql` with a table name is the same read as `read_sql_table`; any other string it reads as a query ([rank 20](../20-load-database-query-result-dataframe/page.md)).
- Rows come back in no promised order unless the frame sorts them: add `sort_values`.
- Postgres is read. A `postgresql://<user>:<password>@<host>:<port>/<database>` string (also `postgres://`; the port is 5432 when left out, and `?sslmode=require` is the only query parameter, `verify-full` the default) is read through komira's own Postgres client over TLS, with no driver. The user and password are sealed in the session as a credential and never appear in the plan, a message or a repr; komira reads no `~/.pgpass` and no environment variable. `read_sql_table` reads the schema `public`, or the one `schema=` names, with the table name matched as written; `columns=` reads only those columns. A table that is not there is `DATABASE_TABLE_NOT_FOUND`. The read is one binary `COPY` inside one read-only snapshot transaction, so it sees the table at one moment. A column type komira does not read is refused with `DATABASE_TYPE_UNSUPPORTED`, naming the column.
- MySQL is read too. A `mysql://<user>:<password>@<host>:<port>/<database>` string (also `mysql+<driver>://`; the port is 3306 when left out, and no query parameter is taken) is read through komira's own MySQL client over verified TLS, with no driver; plaintext and `mysql_native_password` are refused by name. The user and password are sealed in the session as a credential, as for Postgres. `read_sql_table` reads the table of the database the string names, matched as written (`schema=` is refused). The read is one `SELECT` inside one `START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY`, so it sees the table at one moment; a table whose storage engine gives no such snapshot (MyISAM, MEMORY) is refused with `DATABASE_SNAPSHOT_UNAVAILABLE`, naming the table and its engine. A DECIMAL column reads as float64 unless `coerce_float=False`; a TIMESTAMP column is a timestamp with no zone holding the UTC time, and a DATETIME one the time as stored, as DuckDB reads them; a zero date is refused with `DATABASE_VALUE_UNREPRESENTABLE`, and a column type komira does not read (`json`, `time`, `enum`) with `DATABASE_TYPE_UNSUPPORTED`, naming the column. The Postgres and MySQL calls below are shown, not run, because the check has neither server.

### Postgres

```python ignore (needs a Postgres server, which the check does not have)
import komira

products = komira.read_sql_table(
    "products", "postgresql://app:secret@db.example.com:5432/shop", schema="public"
)
print(products.materialize().to_arrow().to_pylist())
```

### MySQL

```python ignore (needs a MySQL server, which the check does not have)
import komira

products = komira.read_sql_table("products", "mysql://app:secret@db.example.com:3306/shop")
print(products.materialize().to_arrow().to_pylist())
```

## Related

- [How do I load a database query result into a DataFrame?](../20-load-database-query-result-dataframe/page.md) (rank 20, works)
- [How do I copy a table from one database to another?](../87-copy-table-database-another/page.md) (rank 87, partial)
- [How do I query a SQLite file with SQL?](../91-query-sqlite-file-sql/page.md) (rank 91, works)
