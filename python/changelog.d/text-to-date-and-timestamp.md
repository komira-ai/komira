- **Parsing text into dates.** SQL gains `CAST(text AS DATE)`, `CAST(text AS TIMESTAMP)`,
  `TRY_CAST(text AS DATE | TIMESTAMP)` (NULL for text that does not parse), `strptime(text, format)`
  and `try_strptime(text, format)`, which return a `TIMESTAMP` in microseconds as DuckDB does. The
  format must be a constant string. Refused by name: the directives `%z`, `%Z`, `%n` and the
  week-based `%G %V %u %U %W %w`, and a list of formats.
- **`astype` of text to a date, as pandas does it.** `s.astype("date32[pyarrow]")`,
  `df.astype({"col": "date32[pyarrow]"})`, `"date32[day][pyarrow]"` and `pd.ArrowDtype(pa.date32())`
  read a string column as pandas does, which casts through pyarrow: exactly `YYYY-MM-DD`, a missing
  value stays missing, and any other text fails the query. A bare `"date32"` and `pa.date32()` are
  now pandas' `TypeError` (they were accepted names, and the cast from text was refused).
  `astype` of text to a timestamp dtype is still refused; `komira.to_datetime` reads text by a format.
