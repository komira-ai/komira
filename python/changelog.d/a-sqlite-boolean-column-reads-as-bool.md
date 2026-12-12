- **A SQLite `BOOLEAN` column reads as bool.** `read_sql`, `read_sql_query` and `read_sql_table` read a
  column whose declared type contains `BOOL` as a bool column (it read as text), as Spark and polars
  read it: SQLite stores a boolean as the integer 0 or 1, so 0 is `False`, 1 is `True` and NULL is
  `None`. Any other value in such a column (another integer, or a text such as `'true'`) raises when
  the frame runs, with a `KomiraError` whose `code` is `DATABASE_VALUE_UNREPRESENTABLE` or
  `DATABASE_VALUE_TYPE_MISMATCH` and whose message names the column and the row, never the value.
