- **Read a SQLite file with `read_sql`, `read_sql_query` and `read_sql_table`.** The three readers take
  pandas' arguments and a connection string of `sqlite:///<path>` (relative to the working directory
  when the reader is called), `sqlite:////<absolute path>` or `sqlite://<path>`, and return a lazy
  frame over the file, read through komira's own SQLite reader (no `sqlite3` module is imported).
  `read_sql` reads a name that is a table as a table and any other text, or any text given with
  `params`, as a query; `read_sql_query` sends its text to SQLite as written and binds `params` (a list
  or tuple of `int`, `float`, `str`, `bool`, `bytes`, `datetime.date` and naive `datetime.datetime`) to
  its `?` placeholders; `read_sql_table` reads a table, and `columns` selects its columns in the order
  given. The columns are learned when the reader is called, without reading a row, so a missing file,
  table or column and a text SQLite cannot prepare raise there; the rows are read when the frame runs,
  from one snapshot, and a value that is not its column's type or a table that changed its columns
  raises then, with a `KomiraError` whose `code` is `DATABASE_VALUE_TYPE_MISMATCH` or
  `DATABASE_SCHEMA_CHANGED` and whose `step` is "execute". A connection object of another library, a
  string of another scheme (`postgresql://`, `mysql://`), a query parameter, a fragment, an in-memory
  database and a path starting `file:` raise `UnsupportedOperation` (`DATABASE_LOCATION_REFUSED`), as
  do `index_col`, `chunksize`, `parse_dates`, `dtype`, `dtype_backend` and `schema` other than their
  defaults, `columns` given with a query, and a `params` value SQLite cannot bind; no message holds the
  connection string.
