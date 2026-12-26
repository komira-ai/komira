- **Write a frame to a SQLite table with `to_sql`.** `DataFrame.to_sql(name, con, *, schema=None,
  if_exists="fail", index=True, index_label=None, chunksize=None, dtype=None, method=None)` runs the
  frame and writes its rows to the table `name` of the file `con` names (`sqlite:///<path>`,
  `sqlite:////<absolute path>` or `sqlite://<path>`) through komira's own SQLite driver, in one
  transaction, and returns the number of rows written. `if_exists` is "fail" (an existing table raises),
  "replace", "append" or "delete_rows"; the last two create a missing table. A failed write leaves the
  table as it was and removes a file it created. The new `DatabaseError` (also a `ValueError`) carries
  the code `DATABASE_TABLE_EXISTS`, `DATABASE_COLUMN_MISMATCH`, `DATABASE_CAST_FAILED`,
  `DATABASE_CONSTRAINT_VIOLATED`, `DATABASE_PRIVILEGE_DENIED` or `DATABASE_COMMIT_UNKNOWN`, and its
  message names the table and never a value. A connection object, a `postgresql://` or `mysql://`
  string, `schema`, `index_label`, `dtype` and a callable `method` raise `UnsupportedOperation` before
  the library is called; `index` and `chunksize` are accepted and change nothing.
