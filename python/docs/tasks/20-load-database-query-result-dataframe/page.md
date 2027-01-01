# How do I load a database query result into a DataFrame?

Call `komira.read_sql_query(sql, con, params=...)`, or polars' `komira.pl.read_database_uri(query, uri)`, with a SQLite connection string: the database runs its own SQL and komira returns the rows as a frame.

The program is [example.py](example.py). komira's tests run it against the built wheel and hold what it prints to [expected_output.txt](expected_output.txt), byte for byte.

## Notes

- The connection string is `sqlite:///<path>` (a path relative to the directory the program runs in), `sqlite:////<absolute path>` or `sqlite://<path>`. komira opens the file read-only through its own SQLite library, so the program needs no driver and no SQLAlchemy engine. A path with a query parameter, a fragment, `:memory:` or a `file:` prefix is refused with `DATABASE_LOCATION_REFUSED`, and a connection object of another library (a `sqlite3.Connection`) is refused by name: pass the string.
- `read_sql_query` sends the query to SQLite as it is, so the SQL is SQLite's. Write values as `?` placeholders and pass them in `params`, a list or tuple of `int`, `float`, `str`, `bool`, `bytes`, `datetime.date` or `datetime.datetime`; SQLite binds them. A `dict`, a `None` inside the list and a timezone-aware `datetime` are refused.
- The result is a lazy frame with the pandas-shaped verbs (`df[...]`, `sort_values`, `groupby`) and is run by `materialize()`, which gives the `Result` of [rank 33](../33-turn-query-result-pandas-polars-arrow/page.md): `to_arrow()` for Arrow, `to_pandas()` for pandas.
- A column's type comes from the type the table declares: `INTEGER` reads as int64, `TEXT` as a string, `REAL` as float64, `DATE` as a date, `BLOB` as bytes. A column the query computes (`count(*)`, an expression, a `CAST`) has no declared type and reads as bytes, so select the table's own columns and compute in the frame.
- `komira.pl.read_database(query, connection)` and `komira.pl.read_database_uri(query, uri)` take polars' arguments and return a `LazyFrame`, run by `collect()`; they read a SQLite file by `sqlite:` string and a Postgres database by the `postgresql:` strings `read_sql_query` reads. `partition_on` (an integer column of the result) with `partition_num`, and `partition_range` to place the cuts, reads the query in ranges, one after another in one read transaction of the file (on Postgres, on several connections that share one exported snapshot); the first range also reads NULLs and the first and last are open-ended, so the rows are exactly those of one read, range by range (sort the frame for an order). The query must be one `SELECT` for that; on SQLite it may not end in a `;`, and on Postgres one final `;` is left out. `schema_overrides` casts columns after the read. `iter_batches`, `batch_size`, `execute_options`, `protocol`, `engine`, `pre_execution_query`, an `infer_schema_length` other than 100 and a list of queries are refused with `UnsupportedOperation`.
- The arguments `index_col`, `chunksize`, `parse_dates`, `dtype` and `dtype_backend` are refused with `UnsupportedOperation` naming the spelling that works (`materialize().to_reader()` for `chunksize`, `astype` for `dtype`). `coerce_float` is accepted and has no effect on SQLite.
- SQLite and Postgres are read. A `postgresql://<user>:<password>@<host>:<port>/<database>` string (also `postgres://`; the port is 5432 when left out, and `?sslmode=require` is the only query parameter, `verify-full` the default) is read through komira's own Postgres client over TLS, with no driver. The user and password are sealed in the session as a credential and never appear in the plan, a message or a repr; komira reads no `~/.pgpass` and no environment variable. A Postgres query is sent as written, and `params` is refused because a Postgres `COPY` takes none: write the values into the text. The columns are learned when the reader is called, so a refused login (`DATABASE_AUTH_FAILED`) or a column type komira does not read (`DATABASE_TYPE_UNSUPPORTED`) raises there. A table of more than 1000 pages, and a `partition_on` read, are read in several `COPY`s on up to 8 connections that share one read-only snapshot, so the rows are those of one moment; any other read is one `COPY` inside one read-only snapshot transaction, on one connection.
- MySQL is read too. A `mysql://<user>:<password>@<host>:<port>/<database>` string (also `mysql+<driver>://`; the port is 3306 when left out, and no query parameter is taken) is read through komira's own MySQL client over verified TLS, with no driver; plaintext and `mysql_native_password` are refused by name. The user and password are sealed in the session as a credential, as for Postgres. A MySQL query is sent as written, and `params` is refused: write the values into the text. Its columns are learned by preparing the statement, without running it. The read is the query inside one `START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY` on one connection, so `read_database_uri`'s `partition_on` is refused with `DATABASE_PARTITION_UNSUPPORTED`: MySQL cannot share one snapshot between connections. A DECIMAL column reads as float64 in the pandas readers unless `coerce_float=False`, and stays a decimal in `komira.pl`'s. A FLOAT column of the result is refused with `DATABASE_TYPE_UNSUPPORTED`, because MySQL sends it rounded to 6 significant digits: cast it to DOUBLE in the query (a table's FLOAT column, read with `read_sql_table`, is read whole). The Postgres and MySQL calls below are shown, not run, because the check has neither server.

### Postgres

```python ignore (needs a Postgres server, which the check does not have)
import komira

df = komira.read_sql_query(
    "SELECT id, customer, cents FROM orders WHERE cents > 1000 ORDER BY id",
    "postgresql://app:secret@db.example.com:5432/shop",
)
print(df.materialize().to_arrow().to_pylist())
```

### MySQL

```python ignore (needs a MySQL server, which the check does not have)
import komira.pl as kpl

lf = kpl.read_database_uri(
    "SELECT id, customer, cents FROM orders WHERE cents > 1000",
    "mysql://app:secret@db.example.com:3306/shop",
)
print(lf.collect().to_arrow().to_pylist())
```

## Related

- [How do I turn a query result into pandas, polars or Arrow?](../33-turn-query-result-pandas-polars-arrow/page.md) (rank 33, works)
- [How do I read a whole table from Postgres, MySQL or SQLite?](../86-read-whole-table-postgres-mysql-sqlite/page.md) (rank 86, works)
- [How do I query a SQLite file with SQL?](../91-query-sqlite-file-sql/page.md) (rank 91, works)
