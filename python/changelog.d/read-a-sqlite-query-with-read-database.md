- **Read a SQLite query into a polars-shaped frame with `komira.pl.read_database` and
  `komira.pl.read_database_uri`.** The two readers take polars' arguments and a connection string of
  `sqlite:///<path>`, `sqlite:////<absolute path>` or `sqlite://<path>`, and return a `LazyFrame` over
  the query's result, read through komira's own SQLite reader (no `sqlite3`, `connectorx` or ADBC
  module is imported). The query is sent to SQLite as written; its columns are learned when the reader
  is called and its rows are read when the frame runs. `read_database_uri`'s `partition_on` names an
  integer column of the result and `partition_num` the number of ranges to read it in, and
  `partition_range`, a `(low, high)` pair, places the cuts (without it, the column's minimum and
  maximum do): the ranges are read one after another inside one read transaction, the first also reads
  NULLs and the first and last are open-ended, so the frame holds exactly the rows of one read, range
  by range. A partition column that is not an integer column of the result, or a query that cannot be
  read as a subquery (one ending in `;`), raises `UnsupportedOperation` (`DATABASE_PARTITION_UNSUPPORTED`)
  when the reader is called. `schema_overrides` casts the named columns after the read. `iter_batches`,
  `batch_size`, `execute_options`, `protocol`, `engine`, `pre_execution_query`, an
  `infer_schema_length` other than 100 and a list of queries raise `UnsupportedOperation`.
- **A SQLite column declared `BOOLEAN` (any declared type containing `BOOL`) reads as int64**, as
  DuckDB's sqlite extension reads it, where it read as a string before. Text such as `'true'` in such a
  column raises `KomiraError` with code `DATABASE_VALUE_TYPE_MISMATCH`, as DuckDB refuses it.
